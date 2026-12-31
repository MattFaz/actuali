import Combine
import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AccountIconCustomization: Codable, Equatable {
    var symbolName: String?
    var tintHex: String
    var photoFilename: String?
    var logoURL: String?

    static let defaultTint = "3478F6"
}

/// Uploaded photos stay local. Synced logos keep a device-local JPEG cache.
@MainActor
final class AccountIconCustomizationStore: ObservableObject {
    static let shared = AccountIconCustomizationStore()

    /// A change the user made, for syncing to the budget (see `SyncedIcon`). Changes applied
    /// from the budget don't report.
    enum Change: Equatable {
        case category(budgetID: String, id: String, icon: String?)
        case account(budgetID: String, id: String, icon: String?, color: String?, logoURL: String? = nil)
        case schedule(budgetID: String, id: String, icon: String?, tint: CatppuccinAccent? = nil)
    }

    private var changeHandlers: [String: (Change) -> Void] = [:]

    /// Each budget's store hears only its own budget's changes: several stores can share this
    /// instance, and one handler for all of them dropped whoever registered first. Registering
    /// again for a budget replaces that budget's handler only.
    func setChangeHandler(for budgetID: String, _ handler: @escaping (Change) -> Void) {
        changeHandlers[budgetID] = handler
    }

    private func notify(_ change: Change) {
        let budgetID = switch change {
        case .category(let budgetID, _, _), .account(let budgetID, _, _, _, _), .schedule(let budgetID, _, _, _): budgetID
        }
        changeHandlers[budgetID]?(change)
    }

    @Published private(set) var revision = 0
    @Published private(set) var photoRevision = 0
    private let defaults: UserDefaults
    private let fileManager = FileManager.default
    private let applicationSupportDirectory: URL
    private let imageCache = NSCache<NSString, UIImage>()
    private var imageCacheKeysByBudget: [String: Set<String>] = [:]
    private var cachedCustomizations: [String: AccountIconCustomization] = [:]
    private var loadedCustomizationKeys: Set<String> = []
    private var iconsEnabledByBudget: [String: Bool] = [:]
    private let imageEncoder = AccountIconImageEncoder.shared
    private let urlSession: URLSession

    init(
        defaults: UserDefaults = .standard,
        applicationSupportDirectory: URL? = nil,
        urlSession: URLSession = URLSession(configuration: .ephemeral)
    ) {
        self.defaults = defaults
        self.applicationSupportDirectory = applicationSupportDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.urlSession = urlSession
    }

    func iconsEnabled(for budgetID: String?) -> Bool {
        guard let budgetID else { return true }
        if let cached = iconsEnabledByBudget[budgetID] {
            return cached
        }
        if let saved = defaults.object(forKey: enabledKey(budgetID)) as? Bool {
            iconsEnabledByBudget[budgetID] = saved
            return saved
        }
        // One-time migration: the previous preference was global. Assign it
        // to the currently open budget, then remove the global key so it can
        // never affect another budget.
        if let legacy = defaults.object(forKey: "showAccountTypeIcons") as? Bool {
            defaults.set(legacy, forKey: enabledKey(budgetID))
            defaults.removeObject(forKey: "showAccountTypeIcons")
            iconsEnabledByBudget[budgetID] = legacy
            return legacy
        }
        iconsEnabledByBudget[budgetID] = true
        return true
    }

    func setIconsEnabled(_ enabled: Bool, for budgetID: String?) {
        guard let budgetID else { return }
        defaults.set(enabled, forKey: enabledKey(budgetID))
        iconsEnabledByBudget[budgetID] = enabled
        revision &+= 1
    }

    func customization(for budgetID: String?, accountID: String) -> AccountIconCustomization? {
        guard let budgetID else { return nil }
        let key = customizationKey(budgetID, accountID)
        if loadedCustomizationKeys.contains(key) {
            return cachedCustomizations[key]
        }
        loadedCustomizationKeys.insert(key)
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(AccountIconCustomization.self, from: data) else { return nil }
        cachedCustomizations[key] = value
        return value
    }

    func image(for budgetID: String?, accountID: String) -> UIImage? {
        guard let budgetID else { return nil }
        return imageCache.object(forKey: customizationKey(budgetID, accountID) as NSString)
    }

    /// Reads and downsizes a photo away from the UI thread, or fetches and caches a synced logo URL
    /// on first display. Repeated redraws use cache.
    func loadImage(for budgetID: String?, accountID: String) async -> UIImage? {
        guard let budgetID, iconsEnabled(for: budgetID),
              let customization = customization(for: budgetID, accountID: accountID)
        else { return nil }
        let key = customizationKey(budgetID, accountID)
        if let cached = imageCache.object(forKey: key as NSString) {
            return cached
        }
        if let filename = customization.photoFilename {
            guard let data = await imageEncoder.jpegThumbnail(
                at: photoFileURL(for: budgetID, accountID: accountID), maxPixelSize: 512, quality: 0.82
            ),
                self.customization(for: budgetID, accountID: accountID)?.photoFilename == filename,
                self.customization(for: budgetID, accountID: accountID)?.logoURL == customization.logoURL,
                let image = UIImage(data: data) else { return nil }
            cache(image, key: key, budgetID: budgetID)
            return image
        }
        guard let logo = customization.logoURL, let url = URL(string: logo),
              let data = await downloadLogo(from: url) else { return nil }
        return await storeImage(data, logoURL: logo, budgetID: budgetID, accountID: accountID, fromSync: true)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func downloadLogo(from url: URL) async -> Data? {
        guard SyncedIcon.isLogoURL(url) else { return nil }
        do {
            let (bytes, response) = try await urlSession.bytes(from: url, delegate: NoRedirects())
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512 * 1024 else { return nil }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }

    func setSymbol(_ symbol: String, tintHex: String, budgetID: String?, accountID: String) {
        guard let budgetID else { return }
        var value = customization(for: budgetID, accountID: accountID)
            ?? AccountIconCustomization(symbolName: nil, tintHex: AccountIconCustomization.defaultTint, photoFilename: nil)
        removePhoto(value, budgetID: budgetID, accountID: accountID)
        value.symbolName = symbol
        value.tintHex = tintHex
        value.photoFilename = nil
        value.logoURL = nil
        save(value, budgetID: budgetID, accountID: accountID)
        notify(.account(budgetID: budgetID, id: accountID, icon: symbol, color: tintHex))
    }

    func setTint(_ tintHex: String, budgetID: String?, accountID: String) {
        guard let budgetID else { return }
        var value = customization(for: budgetID, accountID: accountID)
            ?? AccountIconCustomization(symbolName: nil, tintHex: AccountIconCustomization.defaultTint, photoFilename: nil)
        value.tintHex = tintHex
        save(value, budgetID: budgetID, accountID: accountID)
        if value.photoFilename == nil || value.logoURL != nil {
            notify(.account(budgetID: budgetID, id: accountID, icon: value.symbolName, color: tintHex, logoURL: value.logoURL))
        }
    }

    func setPhoto(_ imageData: Data, budgetID: String?, accountID: String) async -> Bool {
        guard let budgetID else { return false }
        return await storeImage(imageData, logoURL: nil, budgetID: budgetID, accountID: accountID) != nil
    }

    func setLogo(_ imageData: Data, logoURL: String, budgetID: String?, accountID: String) async -> Bool {
        guard let budgetID, let url = URL(string: logoURL), SyncedIcon.isLogoURL(url),
              await storeImage(imageData, logoURL: logoURL, budgetID: budgetID, accountID: accountID) != nil
        else { return false }
        let tintHex = customization(for: budgetID, accountID: accountID)?.tintHex
        notify(.account(budgetID: budgetID, id: accountID, icon: nil, color: tintHex, logoURL: logoURL))
        return true
    }

    private func storeImage(
        _ data: Data, logoURL: String?, budgetID: String, accountID: String, fromSync: Bool = false
    ) async -> UIImage? {
        guard let jpeg = await imageEncoder.jpegThumbnail(from: data, maxPixelSize: 512, quality: 0.82),
              let image = UIImage(data: jpeg) else { return nil }
        let fileURL = photoFileURL(for: budgetID, accountID: accountID)
        // Stage off the main actor. A sync download can lose to a local edit during either await.
        let staged = fileURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard await imageEncoder.write(jpeg, to: staged) else { return nil }
        let current = customization(for: budgetID, accountID: accountID)
        guard !fromSync || (!Task.isCancelled && current?.logoURL == logoURL && current?.photoFilename == nil),
              rename(staged.path, fileURL.path) == 0 else {
            try? fileManager.removeItem(at: staged)
            return nil
        }
        let value = AccountIconCustomization(
            symbolName: nil, tintHex: current?.tintHex ?? AccountIconCustomization.defaultTint,
            photoFilename: fileURL.lastPathComponent, logoURL: logoURL
        )
        cache(image, key: customizationKey(budgetID, accountID), budgetID: budgetID)
        save(value, budgetID: budgetID, accountID: accountID)
        // The URL-to-filename transition already changes the view task ID on first download.
        if !fromSync {
            photoRevision &+= 1
        }
        return image
    }

    /// Stable URL used for local files and storage tests.
    func photoFileURL(for budgetID: String, accountID: String) -> URL {
        folder(for: budgetID).appendingPathComponent(safeComponent(accountID) + ".jpg")
    }

    func clear(accountID: String, budgetID: String?) {
        guard let budgetID else { return }
        if let old = customization(for: budgetID, accountID: accountID) {
            removePhoto(old, budgetID: budgetID, accountID: accountID)
        } else {
            removeCachedImage(budgetID: budgetID, accountID: accountID)
        }
        let key = customizationKey(budgetID, accountID)
        defaults.removeObject(forKey: key)
        cachedCustomizations.removeValue(forKey: key)
        loadedCustomizationKeys.insert(key)
        revision &+= 1
        notify(.account(budgetID: budgetID, id: accountID, icon: nil, color: nil))
    }

    /// Category icons have their own namespace so pruning accounts never removes them.
    func categoryIcons(for budgetID: String?) -> [String: String] {
        guard let budgetID else { return [:] }
        return defaults.dictionary(forKey: "categoryIcons.\(budgetID)") as? [String: String] ?? [:]
    }

    func setCategoryIcon(_ name: String?, budgetID: String, categoryID: String) {
        var icons = categoryIcons(for: budgetID)
        icons[categoryID] = name
        defaults.set(icons.isEmpty ? nil : icons, forKey: "categoryIcons.\(budgetID)")
        revision &+= 1
        notify(.category(budgetID: budgetID, id: categoryID, icon: name))
    }

    /// Schedule tile icons (emoji, `lucide:<name>` or SF Symbol names), in their own namespace like
    /// category icons. Reads drop what this device can't draw, since synced rows are not trusted input.
    func scheduleIcons(for budgetID: String?) -> [String: String] {
        guard let budgetID else { return [:] }
        let stored = defaults.dictionary(forKey: scheduleKey(budgetID)) as? [String: String] ?? [:]
        return stored.filter { IconChoice.isAvailable($0.value) }
    }

    /// The tint a user chose for a schedule's tile; schedules without one are Automatic. A name this
    /// app doesn't know is dropped, since synced rows are not trusted input.
    func scheduleTints(for budgetID: String?) -> [String: CatppuccinAccent] {
        guard let budgetID else { return [:] }
        let stored = defaults.dictionary(forKey: scheduleTintKey(budgetID)) as? [String: String] ?? [:]
        return stored.compactMapValues(CatppuccinAccent.init(rawValue:))
    }

    /// Sets a schedule's icon and tint together, so they sync as one write to the one row. A nil
    /// icon clears the tile back to its monogram and a nil tint is Automatic. An unchanged value
    /// reports nothing, so clearing the tile of a deleted schedule that never had one writes no row.
    func setScheduleTile(icon: String?, tint: CatppuccinAccent?, budgetID: String?, scheduleID: String) {
        guard let budgetID, icon.map(IconChoice.isAvailable) ?? true else { return }
        var icons = scheduleIcons(for: budgetID)
        var tints = scheduleTints(for: budgetID)
        guard icons[scheduleID] != icon || tints[scheduleID] != tint else { return }
        icons[scheduleID] = icon
        tints[scheduleID] = tint
        defaults.set(icons.isEmpty ? nil : icons, forKey: scheduleKey(budgetID))
        defaults.set(tints.isEmpty ? nil : tints.mapValues(\.rawValue), forKey: scheduleTintKey(budgetID))
        revision &+= 1
        notify(.schedule(budgetID: budgetID, id: scheduleID, icon: icon, tint: tint))
    }

    /// Takes the icons synced with the budget over the local ones. A cleared row removes the icon but
    /// keeps a color it still has; an icon this device can't draw is skipped, and an account that has
    /// a photo keeps it. Doesn't report a change, so nothing is written back.
    func applySynced(
        categories: [String: SyncedIcon.Value], accounts: [String: SyncedIcon.Value],
        schedules: [String: SyncedIcon.Value] = [:], budgetID: String
    ) {
        var scheduleIcons = scheduleIcons(for: budgetID)
        var tints = scheduleTints(for: budgetID)
        for (id, value) in schedules {
            if let key = value.icon {
                if let name = SyncedIcon.localName(forSynced: key), IconChoice.isAvailable(name) {
                    scheduleIcons[id] = name
                }
            } else {
                scheduleIcons[id] = nil
            }
            // A row without a tint this app knows is Automatic, whichever device wrote it.
            tints[id] = value.tint.flatMap(CatppuccinAccent.init(rawValue:))
        }
        if scheduleIcons != self.scheduleIcons(for: budgetID) {
            defaults.set(scheduleIcons.isEmpty ? nil : scheduleIcons, forKey: scheduleKey(budgetID))
            revision &+= 1
        }
        if tints != scheduleTints(for: budgetID) {
            defaults.set(tints.isEmpty ? nil : tints.mapValues(\.rawValue), forKey: scheduleTintKey(budgetID))
            revision &+= 1
        }
        var icons = categoryIcons(for: budgetID)
        for (id, value) in categories {
            if let key = value.icon {
                if let name = SyncedIcon.localName(forSynced: key), IconChoice.isAvailable(name) {
                    icons[id] = name
                }
            } else {
                icons[id] = nil
            }
        }
        if icons != categoryIcons(for: budgetID) {
            defaults.set(icons.isEmpty ? nil : icons, forKey: "categoryIcons.\(budgetID)")
            revision &+= 1
        }
        for (id, value) in accounts {
            let current = customization(for: budgetID, accountID: id)
            guard current?.photoFilename == nil || current?.logoURL != nil else { continue }
            if value.icon == nil, value.color == nil {
                guard let current else { continue }
                removePhoto(current, budgetID: budgetID, accountID: id)
                let storeKey = customizationKey(budgetID, id)
                defaults.removeObject(forKey: storeKey)
                cachedCustomizations.removeValue(forKey: storeKey)
                loadedCustomizationKeys.insert(storeKey)
                revision &+= 1
                continue
            }
            let logo = value.icon.flatMap(SyncedIcon.logoURL(forSynced:))
            var symbol: String?
            if let key = value.icon, logo == nil {
                guard let name = SyncedIcon.localName(forSynced: key), IconChoice.isAvailable(name) else { continue }
                symbol = name
            }
            if let current, current.logoURL != logo {
                removePhoto(current, budgetID: budgetID, accountID: id)
            }
            let next = AccountIconCustomization(
                symbolName: symbol, tintHex: value.color ?? current?.tintHex ?? AccountIconCustomization.defaultTint,
                photoFilename: current?.logoURL == logo ? current?.photoFilename : nil, logoURL: logo
            )
            if next != current {
                save(next, budgetID: budgetID, accountID: id)
            }
        }
    }

    func clear(budgetID: String) {
        defaults.removeObject(forKey: "categoryIcons.\(budgetID)")
        defaults.removeObject(forKey: scheduleKey(budgetID))
        defaults.removeObject(forKey: scheduleTintKey(budgetID))
        defaults.removeObject(forKey: enabledKey(budgetID))
        try? fileManager.removeItem(at: folder(for: budgetID))
        clearCachedImages(budgetID: budgetID)
        let prefix = customizationPrefix(budgetID)
        cachedCustomizations = cachedCustomizations.filter { !$0.key.hasPrefix(prefix) }
        loadedCustomizationKeys = loadedCustomizationKeys.filter { !$0.hasPrefix(prefix) }
        iconsEnabledByBudget.removeValue(forKey: budgetID)
        // Metadata keys are intentionally local and only cleared for this budget.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        photoRevision &+= 1
        revision &+= 1
    }

    func prune(accounts: Set<String>, budgetID: String?) {
        guard let budgetID else { return }
        var didRemoveCustomization = false
        let prefix = customizationPrefix(budgetID)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let accountID = String(key.dropFirst(prefix.count))
            guard !accounts.contains(accountID) else { continue }
            if let data = defaults.data(forKey: key),
               let value = try? JSONDecoder().decode(AccountIconCustomization.self, from: data) {
                removePhoto(value, budgetID: budgetID, accountID: accountID)
            } else {
                removeCachedImage(budgetID: budgetID, accountID: accountID)
            }
            defaults.removeObject(forKey: key)
            cachedCustomizations.removeValue(forKey: key)
            loadedCustomizationKeys.insert(key)
            didRemoveCustomization = true
        }
        if didRemoveCustomization {
            photoRevision &+= 1
            revision &+= 1
        }
    }

    private func cache(_ image: UIImage, key: String, budgetID: String) {
        imageCache.setObject(image, forKey: key as NSString)
        imageCacheKeysByBudget[budgetID, default: []].insert(key)
    }

    private func removeCachedImage(budgetID: String, accountID: String) {
        let key = customizationKey(budgetID, accountID)
        imageCache.removeObject(forKey: key as NSString)
        imageCacheKeysByBudget[budgetID]?.remove(key)
        if imageCacheKeysByBudget[budgetID]?.isEmpty == true {
            imageCacheKeysByBudget.removeValue(forKey: budgetID)
        }
    }

    private func clearCachedImages(budgetID: String) {
        for key in imageCacheKeysByBudget.removeValue(forKey: budgetID) ?? [] {
            imageCache.removeObject(forKey: key as NSString)
        }
    }

    private func removePhoto(_ value: AccountIconCustomization, budgetID: String, accountID: String) {
        if let filename = value.photoFilename {
            try? fileManager.removeItem(at: folder(for: budgetID).appendingPathComponent(filename))
            photoRevision &+= 1
        }
        removeCachedImage(budgetID: budgetID, accountID: accountID)
    }

    private func folder(for budgetID: String) -> URL {
        applicationSupportDirectory.appendingPathComponent("AccountIcons", isDirectory: true)
            .appendingPathComponent(safeComponent(budgetID), isDirectory: true)
    }

    private func safeComponent(_ value: String) -> String {
        Data(value.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }

    private func scheduleKey(_ budgetID: String) -> String {
        // Named for the emoji-only tile this key first held; renaming it would orphan stored choices.
        "scheduleEmojis.\(budgetID)"
    }

    private func scheduleTintKey(_ budgetID: String) -> String {
        "scheduleTints.\(budgetID)"
    }

    private func enabledKey(_ budgetID: String) -> String {
        "showAccountTypeIcons.\(budgetID)"
    }

    private func customizationPrefix(_ budgetID: String) -> String {
        "accountIcon.\(budgetID)."
    }

    private func customizationKey(_ budgetID: String, _ accountID: String) -> String {
        customizationPrefix(budgetID) + accountID
    }

    private func save(_ value: AccountIconCustomization, budgetID: String, accountID: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let key = customizationKey(budgetID, accountID)
        defaults.set(data, forKey: key)
        cachedCustomizations[key] = value
        loadedCustomizationKeys.insert(key)
        revision &+= 1
    }
}

actor AccountIconImageEncoder {
    static let shared = AccountIconImageEncoder()

    func jpegThumbnail(from data: Data, maxPixelSize: Int, quality: Float) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jpegThumbnail(from: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    func jpegThumbnail(at url: URL, maxPixelSize: Int, quality: Float) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return jpegThumbnail(from: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    func cropPhoto(from data: Data, side: CGFloat, zoom: CGFloat, offset: CGSize) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let rect = AccountIconPhotoCropGeometry.cropRect(
                  imageSize: CGSize(width: image.width, height: image.height),
                  viewportSide: side,
                  zoom: zoom,
                  offset: offset
              ),
              let cropped = image.cropping(to: rect) else { return nil }
        return jpegData(cropped, quality: 0.92)
    }

    func write(_ jpeg: Data, to fileURL: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try jpeg.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func jpegThumbnail(from source: CGImageSource, maxPixelSize: Int, quality: Float) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpegData(image, quality: quality)
    }

    private func jpegData(_ image: CGImage, quality: Float) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        // ImageIO composites transparent favicon pixels onto white by default for JPEG.
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
