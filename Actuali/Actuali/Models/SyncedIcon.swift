import Foundation

/// Category, account and schedule icons stored in the budget's synced `preferences` table and
/// shared with Actua: one row `actuali:icon:category:<id>`, `actuali:icon:account:<id>` or
/// `actuali:icon:schedule:<id>` (the Bills Calendar tile: any icon and a `tint`, the lowercase
/// name of a Catppuccin accent), value `{"icon":"emoji:🏠","color":"3478F6"}`. Local icon names
/// are a bare emoji, `lucide:<name>` or a bare SF Symbol name; the synced form names the source.
enum SyncedIcon {
    static let categoryPrefix = "actuali:icon:category:"
    static let accountPrefix = "actuali:icon:account:"
    static let schedulePrefix = "actuali:icon:schedule:"
    static let logoPrefix = "logo:"

    struct Value: Equatable {
        var icon: String?
        var color: String?
        /// A schedule tile's chosen accent, by name; whether this app knows it is up to the reader.
        var tint: String?
    }

    static func syncedLogoKey(forURL url: String) -> String {
        logoPrefix + url
    }

    /// Extracts a logo URL from a synced `logo:<url>` key, or nil otherwise. Only the
    /// endpoint the picker writes is accepted, because synced rows are not trusted input.
    static func logoURL(forSynced key: String) -> String? {
        guard key.hasPrefix(logoPrefix) else { return nil }
        let urlString = String(key.dropFirst(logoPrefix.count))
        guard let url = URL(string: urlString), isLogoURL(url) else { return nil }
        return urlString
    }

    static func isLogoURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.lowercased() == "t1.gstatic.com"
            && url.port == nil && url.user == nil && url.password == nil && url.path == "/faviconV2"
    }

    static func syncedKey(forLocal name: String) -> String {
        if name.hasPrefix(IconChoice.lucidePrefix) {
            return name
        }
        return IconChoice.isEmoji(name) ? "emoji:\(name)" : "symbol:\(name)"
    }

    /// The local icon name for a synced key, or nil for a source this app doesn't know.
    static func localName(forSynced key: String) -> String? {
        for source in ["emoji:", "symbol:"] where key.hasPrefix(source) {
            let name = String(key.dropFirst(source.count))
            guard !name.isEmpty, syncedKey(forLocal: name) == key else { return nil }
            return name
        }
        if key.hasPrefix(IconChoice.lucidePrefix), key.count > IconChoice.lucidePrefix.count {
            return key
        }
        return nil
    }

    /// The icons in synced rows, by id. A null row is a cleared icon; one that doesn't parse is
    /// left out, so it never removes the local icon.
    static func values(in rows: [String: String?]) -> [String: Value] {
        rows.compactMapValues { json in
            guard let json else { return Value() }
            return decode(json)
        }
    }

    /// The icon and tint in a row's value; nil when it isn't a JSON object or its `icon` isn't
    /// `<source>:<value>`. A row without an `icon` is a cleared one.
    static func decode(_ json: String?) -> Value? {
        guard let json, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        else { return nil }
        let color = object["color"] as? String
        let tint = object["tint"] as? String
        if let rawColor = object["color"], !(rawColor is NSNull) {
            guard let color, color.utf8.count == 6, color.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        }
        guard let rawIcon = object["icon"], !(rawIcon is NSNull) else { return Value(icon: nil, color: color, tint: tint) }
        guard let icon = rawIcon as? String, icon.contains(":") else { return nil }
        return Value(icon: icon, color: color, tint: tint)
    }

    /// The row value after setting `icon`, `color` and `tint` on `existing`. Fields this app doesn't
    /// know are kept; a row left with no fields is nil, which clears it. A nil `tint` removes the key
    /// (Automatic) unless `keepingTint`, for rows whose owner never sets one (category, account).
    static func encode(
        existing: String?, icon: String?, color: String?, tint: String? = nil, keepingTint: Bool = false
    ) -> String? {
        var object = existing.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        object["icon"] = icon
        object["color"] = color
        if !keepingTint {
            object["tint"] = tint
        }
        object = object.filter { !($0.value is NSNull) }
        guard !object.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
