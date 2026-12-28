import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Actuali

struct TransactionRowTests {
    private let locale = Locale(identifier: "en_US")

    private func payee(_ name: String?) -> String {
        TransactionRow.payeeLabel(payeeName: name, locale: locale)
    }

    private func category(
        _ name: String?,
        isParent: Bool = false,
        offBudget: Bool = false,
        isTransfer: Bool = false,
        needsCategory: Bool = false
    ) -> String {
        TransactionRow.categoryLabel(
            categoryName: name,
            isParent: isParent,
            isInOffBudgetAccount: offBudget,
            isTransfer: isTransfer,
            needsCategory: needsCategory,
            locale: locale
        )
    }

    @Test func payeeLabelShowsResolvedPayee() {
        #expect(payee("Grocery Store") == "Grocery Store")
    }

    @Test func payeeLabelFallbacks() {
        // Mixed child payees resolve nil; the category line carries the
        // split label and icon, so the payee line must not repeat "Split".
        #expect(payee(nil) == "No payee")
        #expect(payee("") == "No payee")
        #expect(payee("   ") == "No payee")
    }

    @Test func splitParentShowsOnlySplit() {
        #expect(category(nil, isParent: true) == "Split")
    }

    @Test func categoryLabelPreservesCategoryTransferAndUncategorized() {
        #expect(category("Groceries", needsCategory: true) == "Groceries")
        #expect(category(nil, isTransfer: true) == "Transfer")
        #expect(category(nil, isTransfer: true, needsCategory: true) == "Uncategorized")
        #expect(category(nil) == "Uncategorized")
    }

    @Test func offBudgetTakesPrecedenceOverSplit() {
        #expect(category("Food", isParent: true, offBudget: true) == "Off budget")
    }

    @Test func metadataAccessibilityLabelIncludesCategoryAndFullNote() {
        #expect(TransactionRow.metadataAccessibilityLabel(
            category: "Food",
            notes: "Lunch with the team #work"
        ) == "Food, Lunch with the team #work")
    }

    @Test @MainActor func accountNamesWrapAtDefaultAndAccessibilitySizes() throws {
        for (size, name) in [
            (DynamicTypeSize.large, "Chase Checking Everyday Spending"),
            (.accessibility5, "Chase Checking"),
        ] {
            let short = try renderedRow(accountName: "A", size: size)
            let long = try renderedRow(accountName: name, size: size)
            #expect(long.height > short.height)
        }
    }

    @Test @MainActor func emptyNotesDoNotAddASeparatorOrAnotherLine() throws {
        let withoutNotes = try renderedRow()
        for notes in ["", " ", "\n\t"] {
            let empty = try renderedRow(notes: notes)
            #expect(UIImage(cgImage: empty).pngData() == UIImage(cgImage: withoutNotes).pngData())
        }
    }

    @Test @MainActor func shortNotesUseTheExistingCategoryLine() throws {
        let withoutNotes = try renderedRow(width: 600)
        let withNotes = try renderedRow(notes: "Memo", width: 600)
        #expect(withNotes.height == withoutNotes.height)
    }

    @Test @MainActor func separatorDoesNotAppearOnItsOwnWhenNotesWrap() throws {
        let category = String(repeating: "Household supplies and essentials ", count: 4)
        let automatic = try renderedRow(notes: "Memo", categoryName: category, width: 320)
        let explicit = try renderedRow(notes: "\nMemo", categoryName: category, width: 320)
        #expect(UIImage(cgImage: automatic).pngData() == UIImage(cgImage: explicit).pngData())
    }

    @Test @MainActor func notesShareTheCategoryLineAndWrapWhenTheRowRunsOutOfSpace() throws {
        let shortNote = try renderedRow(notes: "Memo", width: 320)
        let longNote = try renderedRow(
            notes: "Paid for groceries and household supplies at the neighborhood market.",
            width: 320
        )
        #expect(longNote.height > shortNote.height)

        let oneTag = try renderedRow(notes: "#reimbursable", width: 220)
        let multipleTags = try renderedRow(
            notes: "#reimbursable #household #travel #business #receipts",
            width: 220
        )
        #expect(multipleTags.height > oneTag.height)
    }

    @Test @MainActor func longCategoryNamesWrapInsteadOfTruncating() throws {
        let short = try renderedRow(categoryName: "Food", width: 320)
        let long = try renderedRow(
            categoryName: String(repeating: "Household supplies and recurring essentials ", count: 3),
            width: 320
        )
        let longer = try renderedRow(
            categoryName: String(repeating: "Household supplies and recurring essentials ", count: 6),
            width: 320
        )
        #expect(long.height > short.height)
        #expect(longer.height > long.height)
    }

    @Test @MainActor func tagChipColorsRenderAtNarrowAndWideWidths() throws {
        for width: CGFloat in [220, 600] {
            let red = try renderedRow(notes: "#reimbursable", width: width, tagColor: "#ff0000")
            let blue = try renderedRow(notes: "#reimbursable", width: width, tagColor: "#0000ff")
            let redPixels = try #require(red.dataProvider?.data as Data?)
            let bluePixels = try #require(blue.dataProvider?.data as Data?)
            #expect(redPixels != bluePixels)
            let changedRows = Set((0..<red.height).filter { row in
                let start = row * red.bytesPerRow
                let end = start + red.bytesPerRow
                return redPixels[start..<end] != bluePixels[start..<end]
            })
            // The configured tag color is rendered as a capsule.
            #expect(changedRows.filter { !changedRows.contains($0 - 1) }.count == 1)
        }
    }

    @Test @MainActor func longUnbrokenNotesWrapToAnotherLine() throws {
        let short = try renderedRow(notes: "Memo", width: 320)
        for note in [
            "https://example.com/receipts/" + String(repeating: "abcdef", count: 20),
            String(repeating: "食料品の領収書", count: 12),
        ] {
            let long = try renderedRow(notes: note, width: 320)
            let longer = try renderedRow(notes: note + note, width: 320)
            #expect(long.height > short.height)
            #expect(longer.height > long.height)
        }
    }

    @Test @MainActor func notesPreserveExplicitAndBlankLines() throws {
        let oneLine = try renderedRow(notes: "First Second", width: 320)
        let twoLines = try renderedRow(notes: "First\nSecond", width: 320)
        let blankLine = try renderedRow(notes: "First\n\nSecond", width: 320)
        #expect(twoLines.height > oneLine.height)
        #expect(blankLine.height > twoLines.height)

        let spacedBlankLine = try renderedRow(notes: "First\n \nSecond", width: 320)
        #expect(spacedBlankLine.height == blankLine.height)

        for newline in ["\r\n", "\u{2028}"] {
            let alternate = try renderedRow(notes: "First" + newline + "Second", width: 320)
            #expect(alternate.height == twoLines.height)
        }

        let taggedLines = try renderedRow(notes: "#reimbursable\nSecond", width: 600)
        let taggedSingleLine = try renderedRow(notes: "#reimbursable Second", width: 600)
        #expect(taggedLines.height > taggedSingleLine.height)
    }

    @Test @MainActor func overlongTagDoesNotShiftTheAmount() throws {
        // Compare an explicitly wrapped short tag to an automatically wrapped
        // long tag: both have the category on its own metadata line.
        let short = try renderedRow(notes: "\n#item", width: 220)
        let long = try renderedRow(notes: "#" + String(repeating: "item", count: 100), width: 220)
        #expect(long.height == short.height)

        let amountBounds = CGRect(x: 172, y: 0, width: 48, height: short.height)
        let shortAmount = try #require(short.cropping(to: amountBounds))
        let longAmount = try #require(long.cropping(to: amountBounds))
        #expect(UIImage(cgImage: longAmount).pngData() == UIImage(cgImage: shortAmount).pngData())
    }

    @Test @MainActor func wrappedAccountNameKeepsPayeeOnTheAmountLine() throws {
        let short = try renderedRow(accountName: "A", width: 320)
        let tall = try renderedRow(accountName: "Everyday Rewards Credit Card (Joint)", width: 320)
        #expect(tall.height > short.height)

        // Right of the status dot, the payee's line at the top of the row.
        let payeeBounds = CGRect(x: 38, y: 0, width: 60, height: 20)
        let shortPayee = try #require(short.cropping(to: payeeBounds))
        let tallPayee = try #require(tall.cropping(to: payeeBounds))
        #expect(UIImage(cgImage: tallPayee).pngData() == UIImage(cgImage: shortPayee).pngData())
    }

    /// Selection takes the status dot's slot with the status on its corner:
    /// the lock that says Mark Cleared will skip a reconciled row stays in
    /// view, and the row gives the payee and amount the same width it did
    /// before selection began.
    @Test @MainActor func selectionKeepsTheStatusAndTheRowsWidth() throws {
        let reconciled = try renderedRow(reconciled: true, isSelectionMode: true)
        let open = try renderedRow(isSelectionMode: true)
        let slot = CGRect(x: 0, y: 0, width: 28, height: reconciled.height)
        let reconciledSlot = try #require(reconciled.cropping(to: slot))
        let openSlot = try #require(open.cropping(to: slot))
        #expect(UIImage(cgImage: reconciledSlot).pngData() != UIImage(cgImage: openSlot).pngData())

        let browsing = try renderedRow(notes: "Team lunch after the offsite #work")
        let selecting = try renderedRow(notes: "Team lunch after the offsite #work", isSelectionMode: true, isSelected: true)
        #expect(selecting.height == browsing.height)
        let content = CGRect(x: 38, y: 0, width: CGFloat(browsing.width) - 38, height: CGFloat(browsing.height))
        let browsingContent = try #require(browsing.cropping(to: content))
        let selectingContent = try #require(selecting.cropping(to: content))
        #expect(UIImage(cgImage: selectingContent).pngData() == UIImage(cgImage: browsingContent).pngData())
    }

    @Test @MainActor func reconciledRowsRenderDimmed() throws {
        func maxAlpha(in image: CGImage, rect: CGRect) throws -> UInt8 {
            let cropped = try #require(image.cropping(to: rect))
            var pixels = [UInt8](repeating: 0, count: cropped.width * cropped.height * 4)
            let context = try #require(CGContext(
                data: &pixels,
                width: cropped.width,
                height: cropped.height,
                bitsPerComponent: 8,
                bytesPerRow: cropped.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
            return try #require(stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }.max())
        }

        let open = try renderedRow(reconciled: false)
        let reconciled = try renderedRow(reconciled: true)
        let slot = CGRect(x: 0, y: 0, width: 28, height: open.height)
        let content = CGRect(x: 38, y: 0, width: CGFloat(open.width) - 38, height: CGFloat(open.height))

        #expect(try maxAlpha(in: open, rect: content) == 255)
        #expect(try maxAlpha(in: reconciled, rect: content) < 140)
        #expect(try maxAlpha(in: reconciled, rect: slot) < 140)

        let reconciledSelecting = try renderedRow(reconciled: true, isSelectionMode: true, isSelected: true)
        #expect(try maxAlpha(in: reconciledSelecting, rect: content) < 140)
        #expect(try maxAlpha(in: reconciledSelecting, rect: slot) == 255)
    }

    @Test func rowOpacityRespectsIncreasedContrast() {
        #expect(TransactionRow.rowOpacity(reconciled: false, contrast: .standard) == 1)
        #expect(TransactionRow.rowOpacity(reconciled: false, contrast: .increased) == 1)
        #expect(TransactionRow.rowOpacity(reconciled: true, contrast: .standard) == TransactionRow.reconciledOpacity)
        #expect(TransactionRow.rowOpacity(reconciled: true, contrast: .increased) == 1)
    }

    @MainActor
    private func renderedRow(
        accountName: String = "A",
        notes: String? = nil,
        categoryName: String = "Food",
        width: CGFloat = 390,
        size: DynamicTypeSize = .large,
        tagColor: String = "#ff0000",
        reconciled: Bool = false,
        isSelectionMode: Bool = false,
        isSelected: Bool = false
    ) throws -> CGImage {
        let store = BudgetStore.previewInstance()
        store.accounts = [Account(
            id: "account", name: accountName, type: .checking,
            offBudget: false, closed: false, sortOrder: 0, balance: 0
        )]
        store.tags = [
            Tag(tag: "reimbursable", color: tagColor),
            Tag(tag: "work", color: "#0000ff"),
        ]
        let transaction = Transaction(
            id: "transaction", accountId: "account", date: 20_261_004, amount: -100,
            payeeId: nil, payeeName: "Cafe", categoryId: "category", categoryName: categoryName,
            notes: notes, cleared: reconciled, reconciled: reconciled, transferId: nil,
            isParent: false, parentId: nil, tombstone: false, sortOrder: nil, importedPayee: nil
        )
        let renderer = ImageRenderer(content: TransactionRow(
            transaction: transaction, showDate: false,
            isSelectionMode: isSelectionMode, isSelected: isSelected
        )
        .environmentObject(store)
        .environment(\.locale, locale)
        .environment(\.colorScheme, .light)
        .dynamicTypeSize(size)
        .frame(width: width))
        renderer.scale = 1
        return try #require(renderer.uiImage?.cgImage)
    }
}
