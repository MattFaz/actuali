import Foundation
import PDFKit
import UIKit

enum StatementDateOrder: String, CaseIterable, Sendable {
    case dmy
    case mdy
    case ymd
}

enum StatementOrder: String, Sendable, Equatable {
    case ascending
    case descending
}

struct StatementValidation: Sendable, Equatable {
    enum Status: String, Sendable, Equatable {
        case passed
        case failed
        case skipped
    }

    var status: Status
    var order: StatementOrder?
    var checked: Int
    var matched: Int
    var issues: [String]
}

struct StatementFigure: Sendable, Equatable {
    var label: String
    var value: String
}

struct StatementLine: Identifiable, Sendable, Equatable, Hashable {
    let id: String
    /// `YYYYMMDD`
    var date: Int
    /// Signed integer cents (negative = outflow/charge, positive = inflow/payment/refund).
    var amountCents: Int
    /// Cleaned display payee for Actuali.
    var payee: String
    /// Original bank narration preserved for Notes and `imported_description`.
    var rawDescription: String
    /// Unique 12-digit UTR/RRN or bank ref, nil if missing or non-unique.
    var reference: String?
    /// Running balance in cents when present on the statement.
    var runningBalanceCents: Int?
}

struct StatementDocument: Sendable, Equatable {
    /// Earliest transaction or printed statement start date (`YYYYMMDD`).
    var periodStart: Int
    /// Latest transaction or printed statement end date (`YYYYMMDD`).
    var periodEnd: Int
    var openingBalanceCents: Int?
    var closingBalanceCents: Int?
    var isCreditCard: Bool
    var lines: [StatementLine]
    var validation: StatementValidation
}

enum StatementPDFError: LocalizedError, Equatable {
    case unreadable
    case passwordRequired
    case wrongPassword
    case noTextLayer
    case noTransactionsFound

    var errorDescription: String? {
        switch self {
        case .unreadable:
            String(localized: "statement.error.unreadable")
        case .passwordRequired:
            String(localized: "statement.error.passwordRequired")
        case .wrongPassword:
            String(localized: "statement.error.wrongPassword")
        case .noTextLayer:
            String(localized: "statement.error.noTextLayer")
        case .noTransactionsFound:
            String(localized: "statement.error.noTransactionsFound")
        }
    }
}

/// Offline geometric parser for bank and credit card statement PDFs.
///
/// Ports the core table-reconstruction, header-synonym, sign-convention,
/// UTR-dedup, and balance/totals self-check ideas from `emilgeo/india2actual`
/// into integer-cents Swift on top of native `PDFKit`.
enum StatementPDFParser {
    struct PositionedItem: Sendable, Equatable {
        var x: CGFloat
        var right: CGFloat
        var y: CGFloat
        var text: String
    }

    struct PositionedLine: Sendable, Equatable {
        var page: Int
        /// Higher y is closer to the top of the page (PDFKit coordinate space).
        var y: CGFloat
        var items: [PositionedItem]
    }

    struct Band: Sendable, Equatable {
        var left: CGFloat
        var right: CGFloat
    }

    enum ColumnRole: String, Sendable, Equatable {
        case valueDate
        case drcr
        case date
        case description
        case debit
        case credit
        case balance
        case amount
        case ref
    }

    // Geometry constants tuned for bank/card statement PDFs (matching india2actual).
    private static let lineTolerance: CGFloat = 2
    private static let minGutter: CGFloat = 4
    private static let attachAbove: CGFloat = 6
    private static let maxContinuationBelow: CGFloat = 40
    private static let maxLineGap: CGFloat = 16
    private static let tableLeftMargin: CGFloat = 40
    private static let maxHeaderGap: CGFloat = 24
    private static let dateAlignment: CGFloat = 50

    // MARK: - PDFKit Loading & Extraction

    enum OpenResult: Sendable {
        case opened(pageTexts: [String], lines: [PositionedLine])
        case passwordRequired
        case wrongPassword
    }

    /// Opens a PDF document from disk off the main actor, unlocking it in
    /// memory if `password` is provided. Never persists or logs `password`.
    @concurrent
    nonisolated static func open(url: URL, password: String?) async throws -> OpenResult {
        guard let document = PDFDocument(url: url) else {
            throw StatementPDFError.unreadable
        }
        return open(document: document, password: password)
    }

    static func open(data: Data, password: String?) throws -> OpenResult {
        guard let document = PDFDocument(data: data) else {
            throw StatementPDFError.unreadable
        }
        return open(document: document, password: password)
    }

    private static func open(document: PDFDocument, password: String?) -> OpenResult {
        if document.isLocked {
            guard let password, !password.isEmpty else {
                return .passwordRequired
            }
            guard document.unlock(withPassword: password) else {
                return .wrongPassword
            }
        }
        var pageTexts: [String] = []
        var allLines: [PositionedLine] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let rawText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            pageTexts.append(rawText)
            allLines.append(contentsOf: extractPositionedLines(from: page, pageNumber: pageIndex + 1))
        }
        return .opened(pageTexts: pageTexts, lines: allLines)
    }

    /// Renders PDF pages to JPEG images off the main actor for scanned
    /// statements without a text layer.
    @concurrent
    nonisolated static func renderPages(
        url: URL,
        password: String?,
        maxPages: Int = 6,
        maxDimension: CGFloat = 1800
    ) async throws -> (images: [AIImage], totalPages: Int) {
        guard let document = PDFDocument(url: url) else {
            throw StatementPDFError.unreadable
        }
        if document.isLocked {
            guard let password, !password.isEmpty, document.unlock(withPassword: password) else {
                throw StatementPDFError.passwordRequired
            }
        }
        var images: [AIImage] = []
        let count = min(document.pageCount, maxPages)
        for pageIndex in 0..<count {
            try Task.checkCancellation()
            guard let page = document.page(at: pageIndex) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let scale = min(2.0, maxDimension / max(bounds.width, bounds.height))
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let thumbnail = page.thumbnail(of: size, for: .mediaBox)
            guard let jpeg = thumbnail.jpegData(compressionQuality: 0.78) else { continue }
            images.append(AIImage(data: jpeg, mediaType: "image/jpeg"))
        }
        return (images, document.pageCount)
    }

    /// Formats y-clustered lines into row-aligned text per page so AI extraction
    /// receives intact rows instead of PDFKit's column-ordered `page.string`.
    static func formattedPageTexts(from lines: [PositionedLine], fallback: [String]) -> [String] {
        let grouped = Dictionary(grouping: lines, by: \.page)
        return fallback.indices.map { index in
            let pageLines = grouped[index + 1] ?? []
            guard !pageLines.isEmpty else { return fallback[index] }
            return pageLines
                .map { $0.items.map(\.text).joined(separator: "  ") }
                .joined(separator: "\n")
        }
    }

    /// Picks the date order from unambiguous dates on the page: a first part
    /// above 12 can only be a day, a second part above 12 can only be a month.
    /// Falls back to the user's locale when every date is ambiguous.
    static func inferDateOrder(from lines: [PositionedLine], locale: Locale = .current) -> StatementDateOrder {
        for line in lines {
            for item in line.items {
                let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard startsWithDate(text) else { continue }
                let parts = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                guard parts.count >= 3 else { continue }
                if parts[0] >= 1000 {
                    // Four-digit years match parseDate's ISO branch regardless of order;
                    // keep scanning for a date that actually distinguishes dmy vs mdy.
                    continue
                }
                if parts[0] > 12, parts[1] <= 12 {
                    return .dmy
                }
                if parts[1] > 12, parts[0] <= 12 {
                    return .mdy
                }
            }
        }
        let template = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "d/M/y"
        return template.hasPrefix("M") ? .mdy : .dmy
    }

    /// Convenience end-to-end entry point for an already-unlocked PDF payload.
    static func parse(
        lines: [PositionedLine],
        pageTexts: [String],
        dateOrder: StatementDateOrder? = nil,
        locale: Locale = .current
    ) -> StatementDocument? {
        let hasTextLayer = pageTexts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let order = dateOrder ?? inferDateOrder(from: lines, locale: locale)
        guard hasTextLayer,
              !lines.isEmpty,
              // A summary strip ("Debits", "Credits", "New Balance") reads like a header
              // but has no date column, so the table is further down.
              let headerIndex = lines.indices.first(where: { index in
                  isHeaderLine(lines[index], dateOrder: order)
                      && headerGroup(at: index, in: lines, dateOrder: order).contains { !dateLabels(in: $0).isEmpty }
              })
        else { return nil }

        let headerLines = headerGroup(at: headerIndex, in: lines, dateOrder: order)
        let lastHeaderIndex = headerIndex + headerLines.count - 1

        let allAnchors = lines[(lastHeaderIndex + 1)...].filter { isAnchorLine($0, dateOrder: order) }
        guard !allAnchors.isEmpty else { return nil }

        // Match india2actual's `isAligned`: keep anchors sitting under the header's
        // date label so dated prose on later T&C pages cannot bridge column gutters.
        let headerDateXs = headerLines.flatMap(dateLabels).map(\.x)
        let alignedAnchors = allAnchors.filter { line in
            line.items.contains { item in
                startsWithDate(item.text)
                    && parseDate(item.text, order: order) != nil
                    && headerDateXs.contains { abs(item.x - $0) <= dateAlignment }
            }
        }
        let tableAnchorLines = alignedAnchors.isEmpty ? allAnchors : alignedAnchors

        let bands = inferColumnBands(from: headerLines + tableAnchorLines)
        guard bands.count >= 3 else { return nil }

        let headerRow = assignCells(for: headerLines, into: bands)
        guard let columnMap = mapColumns(from: headerRow) else { return nil }

        let aboveLines = Array(lines[..<headerIndex])
        let preamble = aboveLines.map { $0.items.map(\.text).joined(separator: " ") }
        let figures = readFigures(from: aboveLines)
        let isCard = detectCreditCard(in: preamble)
        let dateBand = columnMap.date.map { bands[$0] } ?? columnMap.valueDate.map { bands[$0] }

        // Assemble multi-line rows anchored on lines that carry a date in the date column.
        let assembledRows = assembleRows(
            lines: Array(lines[(lastHeaderIndex + 1)...]),
            bands: bands,
            dateBand: dateBand,
            dateOrder: order
        )

        var parsedLines: [StatementLine] = []
        for (idx, row) in assembledRows.enumerated() {
            let dateCell = cell(row, index: columnMap.date).nonEmpty ?? cell(row, index: columnMap.valueDate)
            guard let date = parseDate(dateCell, order: order),
                  let amountCents = resolveAmountCents(
                      row: row,
                      map: columnMap,
                      isCreditCard: isCard
                  )
            else { continue }

            let rawDesc = cell(row, index: columnMap.description)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedNarration = parseNarration(rawDesc)
            let explicitRef = columnMap.ref.flatMap { usableColumnRef(cell(row, index: $0)) }
            let balanceCents = columnMap.balance.flatMap { parseBalanceCents(cell(row, index: $0), isCreditCard: isCard) }

            parsedLines.append(StatementLine(
                id: "stmt-\(idx)-\(date)-\(amountCents)",
                date: date,
                amountCents: amountCents,
                payee: parsedNarration.payee,
                rawDescription: rawDesc,
                reference: parsedNarration.utr ?? explicitRef,
                runningBalanceCents: balanceCents
            ))
        }

        guard !parsedLines.isEmpty else { return nil }

        dropRepeatedReferences(&parsedLines)
        let validation: StatementValidation = isCard
            ? validateCardTotals(parsedLines, figures: figures)
            : validateBalances(parsedLines)

        let openingCents = findOpeningBalance(in: figures, isCreditCard: isCard)
        let closingCents = findClosingBalance(in: figures, lines: parsedLines, order: validation.order, isCreditCard: isCard)
        let periodStart = parsedLines.map(\.date).min() ?? 0
        let periodEnd = parsedLines.map(\.date).max() ?? periodStart

        return StatementDocument(
            periodStart: periodStart,
            periodEnd: periodEnd,
            openingBalanceCents: openingCents,
            closingBalanceCents: closingCents,
            isCreditCard: isCard,
            lines: parsedLines,
            validation: validation
        )
    }

    // MARK: - Line Clustering & PDFKit Tokenization

    private static func extractPositionedLines(from page: PDFPage, pageNumber: Int) -> [PositionedLine] {
        let bounds = page.bounds(for: .mediaBox)
        guard let pageSelection = page.selection(for: bounds) else { return [] }
        let rawLines = pageSelection.selectionsByLine()
        let pageString = page.string as NSString?

        var items: [PositionedItem] = []
        for lineSelection in rawLines {
            guard let lineText = lineSelection.string,
                  !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }

            let rangeCount = lineSelection.numberOfTextRanges(on: page)
            var tokenized = false
            if rangeCount > 0, let pageString {
                for r in 0..<rangeCount {
                    let nsRange = lineSelection.range(at: r, on: page)
                    guard nsRange.location != NSNotFound,
                          NSMaxRange(nsRange) <= pageString.length
                    else { continue }

                    let segment = pageString.substring(with: nsRange)
                    // Split on whitespace runs and merge adjacent words closer than minGutter.
                    var wordRangeStart: Int?
                    let utf16 = Array(segment.utf16)
                    for i in 0...utf16.count {
                        let isSpace = i == utf16.count || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(utf16[i]) ?? " ")
                        if !isSpace, wordRangeStart == nil {
                            wordRangeStart = i
                        } else if isSpace, let start = wordRangeStart {
                            let localRange = NSRange(location: start, length: i - start)
                            let fullRange = NSRange(location: nsRange.location + localRange.location, length: localRange.length)
                            if let wordSel = page.selection(for: fullRange),
                               let wordText = wordSel.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !wordText.isEmpty {
                                let rect = wordSel.bounds(for: page)
                                if !rect.isNull, !rect.isEmpty {
                                    items.append(PositionedItem(x: rect.minX, right: rect.maxX, y: rect.midY, text: wordText))
                                    tokenized = true
                                }
                            }
                            wordRangeStart = nil
                        }
                    }
                }
            }

            if !tokenized {
                let rect = lineSelection.bounds(for: page)
                if !rect.isNull, !rect.isEmpty {
                    items.append(PositionedItem(x: rect.minX, right: rect.maxX, y: rect.midY, text: lineText.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }

        let clustered = clusterLines(items, page: pageNumber)
        // Re-merge words separated by less than minGutter so multi-word cells stay intact.
        return clustered.map { line in
            var merged: [PositionedItem] = []
            for item in line.items {
                if let last = merged.last, item.x - last.right < minGutter {
                    merged[merged.count - 1] = PositionedItem(
                        x: last.x,
                        right: max(last.right, item.right),
                        y: last.y,
                        text: "\(last.text) \(item.text)"
                    )
                } else {
                    merged.append(item)
                }
            }
            return PositionedLine(page: line.page, y: line.y, items: merged)
        }
    }

    static func clusterLines(_ items: [PositionedItem], page: Int) -> [PositionedLine] {
        let sorted = items.sorted { $0.y > $1.y }
        var lines: [PositionedLine] = []
        for item in sorted {
            if let last = lines.last, abs(last.y - item.y) <= lineTolerance {
                lines[lines.count - 1].items.append(item)
            } else {
                lines.append(PositionedLine(page: page, y: item.y, items: [item]))
            }
        }
        return lines.map { line in
            var sortedLine = line
            sortedLine.items.sort { $0.x < $1.x }
            return sortedLine
        }
    }

    // MARK: - Column Band Inference

    private static let leadingDateRegex = try! NSRegularExpression(
        pattern: #"^\s*(\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[\s\-/.]+(\d{1,2}|[a-z]{3,9})[\s\-/.,]+\d{2,4})(?!\d)"#,
        options: [.caseInsensitive]
    )

    private static let summaryLineRegex = try! NSRegularExpression(
        pattern: #"^(grand\s*total|sub\s*total|total|opening\s*balance|closing\s*balance|balance\s*(carried|brought)\s*forward|[bc]\/f)\b"#,
        options: [.caseInsensitive]
    )

    private static func startsWithDate(_ text: String) -> Bool {
        leadingDateRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isAnchorLine(_ line: PositionedLine, dateOrder: StatementDateOrder = .dmy) -> Bool {
        line.items.contains { startsWithDate($0.text) && parseDate($0.text, order: dateOrder) != nil }
    }

    static func isSummaryLine(_ line: PositionedLine) -> Bool {
        let joined = line.items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(joined.startIndex..., in: joined)
        return summaryLineRegex.firstMatch(in: joined, range: range) != nil
    }

    static func isHeaderLine(_ line: PositionedLine, dateOrder: StatementDateOrder = .dmy) -> Bool {
        guard !isAnchorLine(line, dateOrder: dateOrder), !isSummaryLine(line) else { return false }
        return Set(line.items.compactMap { roleForHeader($0.text) }).count >= 2
    }

    /// The header line at `index` and the lines it wraps onto (some banks use two).
    private static func headerGroup(at index: Int, in lines: [PositionedLine], dateOrder: StatementDateOrder) -> [PositionedLine] {
        var group = [lines[index]]
        for candidate in lines[(index + 1)...] {
            guard candidate.page == group[0].page,
                  !isAnchorLine(candidate, dateOrder: dateOrder),
                  !isSummaryLine(candidate),
                  group[group.count - 1].y - candidate.y <= maxHeaderGap,
                  candidate.items.contains(where: { roleForHeader($0.text) != nil })
            else { break }
            group.append(candidate)
        }
        return group
    }

    private static func dateLabels(in line: PositionedLine) -> [PositionedItem] {
        line.items.filter { [.date, .valueDate].contains(roleForHeader($0.text)) }
    }

    static func inferColumnBands(from lines: [PositionedLine]) -> [Band] {
        let spans = lines.flatMap(\.items)
            .filter { $0.right > $0.x }
            .sorted { $0.x < $1.x }
        guard let first = spans.first else { return [] }

        var bands: [Band] = [Band(left: first.x, right: first.right)]
        for item in spans.dropFirst() {
            let last = bands[bands.count - 1]
            if item.x - last.right >= minGutter {
                bands.append(Band(left: item.x, right: item.right))
            } else {
                bands[bands.count - 1].right = max(last.right, item.right)
            }
        }
        return bands
    }

    private static func bandIndex(for item: PositionedItem, in bands: [Band]) -> Int? {
        var bestIndex: Int?
        var bestOverlap: CGFloat = 0
        for (index, band) in bands.enumerated() {
            let overlap = min(item.right, band.right) - max(item.x, band.left)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestIndex = index
            }
        }
        if let bestIndex {
            return bestIndex
        }
        // Cell text begins at the column's left edge, often left of the header label.
        return bands.firstIndex { $0.left >= item.x } ?? bands.indices.last
    }

    private static func assignCells(for group: [PositionedLine], into bands: [Band]) -> [String] {
        var cells = Array(repeating: "", count: bands.count)
        for line in group {
            for item in line.items {
                guard let idx = bandIndex(for: item, in: bands) else { continue }
                if cells[idx].isEmpty {
                    cells[idx] = item.text
                } else {
                    cells[idx] += " \(item.text)"
                }
            }
        }
        return cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func assembleRows(
        lines: [PositionedLine],
        bands: [Band],
        dateBand: Band?,
        dateOrder: StatementDateOrder
    ) -> [[String]] {
        let minX = (bands.first?.left ?? 0) - tableLeftMargin
        var groups: [[PositionedLine]] = []
        var activeAnchorY: CGFloat?
        var activePage: Int?

        for line in lines {
            if isSummaryLine(line) || isHeaderLine(line, dateOrder: dateOrder) {
                activeAnchorY = nil
                continue
            }

            let matchesAnchor = line.items.contains { item in
                guard startsWithDate(item.text),
                      parseDate(item.text, order: dateOrder) != nil else { return false }
                if let dateBand {
                    return item.x >= dateBand.left - dateAlignment && item.x <= dateBand.right + dateAlignment
                }
                return true
            }

            if matchesAnchor {
                // Attach wrapped lines slightly above the new anchor if they belong to it.
                if let prevIdx = groups.indices.last,
                   let prevLast = groups[prevIdx].last,
                   prevLast.page == line.page,
                   groups[prevIdx].count > 1,
                   prevLast.y - line.y <= attachAbove {
                    groups.append([groups[prevIdx].removeLast(), line])
                } else {
                    groups.append([line])
                }
                activeAnchorY = line.y
                activePage = line.page
                continue
            }

            guard let anchorY = activeAnchorY,
                  activePage == line.page,
                  let lastLine = groups.last?.last,
                  lastLine.y - line.y <= maxLineGap,
                  anchorY - line.y <= maxContinuationBelow,
                  line.items.allSatisfy({ $0.x >= minX })
            else {
                continue
            }

            groups[groups.count - 1].append(line)
        }

        return groups.map { assignCells(for: $0, into: bands) }
    }

    // MARK: - Header Synonyms

    private static let columnPatterns: [(ColumnRole, String)] = [
        (.valueDate, #"^value(date|dt)$"#),
        (.drcr, #"^(drcr|crdr|crdb|debitcredit|creditdebit|drcrindicator)$"#),
        (.drcr, #"^(transaction)?type$"#),
        (.date, #"^(txn|tran|transaction|posting|post|entry|booking|trade)?d(ate|t)$"#),
        (.date, #"^dateoftransaction$"#),
        (.date, #"^date(and)?time$"#),
        (.description, #"(narration|particular|description|remark|detail|narrative)"#),
        // "Credit Card Number" and "Credit Limit" label a card summary, not a column.
        (.debit, #"^(withdrawal|debit|dr)(?!.*(card|limit))"#),
        (.credit, #"^(deposit|credit|cr)(?!.*(card|limit))"#),
        (.balance, #"(balance|^bal$)"#),
        (.amount, #"^(txn|transaction)?(amount|amt)(?!due|payable|outstanding)"#),
        (.ref, #"(chq|cheque|refno|reference|utr|rrn|transactionid)"#),
    ]

    static func roleForHeader(_ text: String) -> ColumnRole? {
        let normalized = text.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !normalized.isEmpty else { return nil }
        for (role, pattern) in columnPatterns {
            if normalized.range(of: pattern, options: .regularExpression) != nil {
                return role
            }
        }
        return nil
    }

    private struct ColumnMap {
        var date: Int?
        var valueDate: Int?
        var description: Int?
        var debit: Int?
        var credit: Int?
        var amount: Int?
        var drcr: Int?
        var balance: Int?
        var ref: Int?
    }

    private static func mapColumns(from headerRow: [String]) -> ColumnMap? {
        var map = ColumnMap()
        for (idx, cell) in headerRow.enumerated() {
            guard let role = roleForHeader(cell) else { continue }
            switch role {
            case .date: if map.date == nil {
                    map.date = idx
                }
            case .valueDate: if map.valueDate == nil {
                    map.valueDate = idx
                }
            case .description: if map.description == nil {
                    map.description = idx
                }
            case .debit: if map.debit == nil {
                    map.debit = idx
                }
            case .credit: if map.credit == nil {
                    map.credit = idx
                }
            case .amount: if map.amount == nil {
                    map.amount = idx
                }
            case .drcr: if map.drcr == nil {
                    map.drcr = idx
                }
            case .balance: if map.balance == nil {
                    map.balance = idx
                }
            case .ref: if map.ref == nil {
                    map.ref = idx
                }
            }
        }
        guard map.date != nil || map.valueDate != nil,
              map.amount != nil || map.debit != nil || map.credit != nil
        else { return nil }
        return map
    }

    // MARK: - Figures & Credit Card Detection

    private static let cardStatementRegex = try! NSRegularExpression(
        pattern: #"credit\s*card|(?<!debit\s)card\s*(account\s*)?(no\b|number)"#,
        options: [.caseInsensitive]
    )

    private static func detectCreditCard(in preamble: [String]) -> Bool {
        preamble.contains { text in
            let range = NSRange(text.startIndex..., in: text)
            return cardStatementRegex.firstMatch(in: text, range: range) != nil
        }
    }

    private static let figureRegex = try! NSRegularExpression(
        pattern: #"^([A-Za-z][A-Za-z\s&/().-]{2,40}?)\s*[:=-]?\s*((?:(?:INR|Rs\.?)\s*)?[₹$€£]?\s*\(?-?\d[\d.,]*[.,]\d{2}\)?(?:\s*(?:Dr|Cr)\.?)?)$"#,
        options: [.caseInsensitive]
    )

    private static let standaloneFigureRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:INR|Rs\.?)\s*)?[₹$€£]?\s*\(?-?\d[\d.,]*[.,]\d{2}\)?(?:\s*(?:Dr|Cr)\.?)?$"#,
        options: [.caseInsensitive]
    )

    private static let limitLabelRegex = try! NSRegularExpression(
        pattern: #"\b(limit|available)\b"#,
        options: [.caseInsensitive]
    )

    private static let maxFigureBelow: CGFloat = 30

    private static func readFigures(from lines: [PositionedLine]) -> [StatementFigure] {
        var figures: [StatementFigure] = []
        for (index, line) in lines.enumerated() {
            let joined = line.items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(joined.startIndex..., in: joined)
            if let match = figureRegex.firstMatch(in: joined, range: range),
               let labelRange = Range(match.range(at: 1), in: joined),
               let valueRange = Range(match.range(at: 2), in: joined) {
                figures.append(StatementFigure(
                    label: joined[labelRange].trimmingCharacters(in: .whitespacesAndNewlines),
                    value: String(joined[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                ))
                continue
            }

            // Stacked summary boxes put the label on one line and the amount directly beneath it.
            var valueItems: [(item: PositionedItem, value: String)] = []
            for (itemIndex, item) in line.items.enumerated() {
                let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard standaloneFigureRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else {
                    continue
                }
                if itemIndex + 1 < line.items.count {
                    let next = line.items[itemIndex + 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if next.range(of: #"^(dr|cr)\.?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                        valueItems.append((item, "\(text) \(next)"))
                        continue
                    }
                }
                valueItems.append((item, text))
            }
            guard !valueItems.isEmpty else { continue }

            for (item, value) in valueItems {
                for aboveIndex in stride(from: index - 1, through: 0, by: -1) {
                    let candidate = lines[aboveIndex]
                    guard candidate.page == line.page,
                          candidate.y - line.y <= maxFigureBelow
                    else { break }

                    let label = candidate.items
                        .filter { min($0.right, item.right) - max($0.x, item.x) > 0 }
                        .max {
                            (min($0.right, item.right) - max($0.x, item.x))
                                < (min($1.right, item.right) - max($1.x, item.x))
                        }

                    if let label {
                        let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        // A second figure under the same label (a year to date) is not its value.
                        guard text.contains(where: \.isLetter), !text.contains(where: \.isNumber) else { break }
                        // A limits box is not a statement total; it must not reach validateCardTotals.
                        let isLimit = limitLabelRegex.firstMatch(
                            in: text,
                            range: NSRange(text.startIndex..., in: text)
                        ) != nil
                        // Skip wide merged formula rows that span multiple figure columns.
                        let overlappedValues = valueItems.count {
                            min(label.right, $0.item.right) - max(label.x, $0.item.x) > 0
                        }
                        if overlappedValues == 1, !isLimit {
                            figures.append(StatementFigure(
                                label: text,
                                value: value
                            ))
                        }
                        break
                    }
                }
            }
        }
        return figures
    }

    // MARK: - Date & Integer-Cents Amount Parsing

    private static let monthLookup: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    static func parseDate(_ raw: String, order: StatementDateOrder = .dmy) -> Int? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        // ISO: YYYY-MM-DD / YYYY/MM/DD
        if let match = cleaned.firstMatch(of: /^(\d{4})[-\/.](\d{1,2})[-\/.](\d{1,2})/),
           let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) {
            return validatedDay(year: year, month: month, day: day)
        }

        // Named month: 01-Apr-2024, 1 April 24
        if let match = cleaned.firstMatch(of: /^(\d{1,2})[\s\-\/.]+([A-Za-z]{3,})[\s\-\/.,]+(\d{2,4})/),
           let day = Int(match.1),
           let month = monthLookup[String(match.2.prefix(3)).lowercased()],
           let rawYear = Int(match.3) {
            return validatedDay(year: rawYear < 100 ? 2000 + rawYear : rawYear, month: month, day: day)
        }

        // All-numeric with optional trailing time component.
        let parts = cleaned.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        let (year, month, day): (Int, Int, Int) = switch order {
        case .ymd: (parts[0] < 100 ? 2000 + parts[0] : parts[0], parts[1], parts[2])
        case .mdy: (parts[2] < 100 ? 2000 + parts[2] : parts[2], parts[0], parts[1])
        case .dmy: (parts[2] < 100 ? 2000 + parts[2] : parts[2], parts[1], parts[0])
        }
        return validatedDay(year: year, month: month, day: day)
    }

    private static func validatedDay(year: Int, month: Int, day: Int) -> Int? {
        guard (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        let maxDay = DayDate.lastDay(year: year, month: month)
        guard day <= maxDay else { return nil }
        return year * 10000 + month * 100 + day
    }

    /// A `Dr`/`Cr` marker, also when printed against the number ("500.00CR").
    private static func drCrMarker(in text: String) -> Range<String.Index>? {
        text.range(of: #"(?<![A-Za-z])(dr|cr)\b\.?"#, options: [.regularExpression, .caseInsensitive])
    }

    /// Parses a printed amount into signed cents. Reads `Dr`/`Cr`, `(123.45)` and
    /// a minus on either side. The separators are the bank's, not the budget's,
    /// so `AmountParser` works them out from the amount itself.
    static func parseAmountCents(_ raw: String) -> Int? {
        var text = raw.replacingOccurrences(of: "−", with: "-")
        var negative = text.contains("-") || text.contains("(")
        if let marker = drCrMarker(in: text) {
            negative = negative || text[marker].lowercased().hasPrefix("d")
            text.removeSubrange(marker)
        }
        text.removeAll { $0.isWhitespace || $0 == "-" }
        guard let amount = AmountParser.parse(text),
              let cents = Transaction.cents(fromDollars: amount)
        else { return nil }
        return negative ? -cents : cents
    }

    /// A card statement prints what is owed as a plain figure. In Actuali that
    /// is a negative balance.
    private static func parseBalanceCents(_ raw: String, isCreditCard: Bool) -> Int? {
        guard let cents = parseAmountCents(raw) else { return nil }
        return isCreditCard && drCrMarker(in: raw) == nil ? -cents : cents
    }

    private static func resolveAmountCents(
        row: [String],
        map: ColumnMap,
        isCreditCard: Bool
    ) -> Int? {
        let debit = parseAmountCents(cell(row, index: map.debit)).flatMap { $0 == 0 ? nil : $0 }
        let credit = parseAmountCents(cell(row, index: map.credit)).flatMap { $0 == 0 ? nil : $0 }

        if map.debit != nil || map.credit != nil {
            if let credit {
                return abs(credit)
            }
            if let debit {
                return -abs(debit)
            }
        }

        let amountText = cell(row, index: map.amount)
        guard let amount = parseAmountCents(amountText), amount != 0 else { return nil }

        let indicator = cell(row, index: map.drcr).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if indicator.hasPrefix("d") {
            return -abs(amount)
        }
        if indicator.hasPrefix("c") {
            return abs(amount)
        }

        if isCreditCard {
            if amountText.range(of: #"^\s*\+|\d\s*c\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return abs(amount)
            }
            if amountText.range(of: #"\d\s*d\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return -abs(amount)
            }
            if drCrMarker(in: amountText) == nil {
                return -amount
            }
        }

        return amount
    }

    // MARK: - Narration Cleanup & Unique UTR Extraction

    private static let noiseTokens: Set<String> = [
        "dr", "cr", "db", "p2a", "p2m", "p2p", "payment", "pymt", "pay", "na", "nil", "null",
        "upi", "neft", "imps", "rtgs", "pos", "ach", "atw", "nwd", "atm", "atd", "upiout", "upiin",
        "fto", "fti", "ft", "ifi", "impstxn", "nre", "nro", "mmt", "ecs", "nach", "si", "ecom",
        "vps", "inft", "txn", "trf", "transfer", "ref", "refno", "sent", "received", "paid",
        "collect", "inb", "ib", "mob", "mb", "self", "other", "others", "misc", "chq", "cheque",
        "cash", "wdl", "to", "from", "by", "via",
    ]

    private static let bankCodes: Set<String> = [
        "hdfc", "icic", "ici", "sbin", "sbi", "utib", "axis", "fdrl", "yesb", "yes", "ybl",
        "kkbk", "kotak", "punb", "pnb", "barb", "bob", "cnrb", "canara", "idib", "ioba",
        "ubin", "mahb", "indb", "idfb", "ratn", "aubl", "bkid", "cbin", "dbss", "hsbc",
        "scbl", "citi", "okhdfcbank", "okicici", "oksbi", "okaxis", "apl", "ptyes", "ptsbi",
        "ptaxis", "pytm", "ibl", "axl", "jupiteraxis", "waaxis", "airp", "jio",
    ]

    /// Lean payee/UTR extractor ported from `india2actual/src/narration/parse.ts`.
    /// ponytail: keeps the narration cleanup compact (UPI/VPA/UTR + noise filtering)
    /// without bundling a merchant dictionary; Actuali's own rules handle custom naming.
    static func parseNarration(_ raw: String) -> (payee: String, utr: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("Unknown", nil) }

        // Transfer rails join their fields with dashes ("UPI-NAME-VPA-IFSC-REF").
        // Anywhere else a dash belongs to the name.
        let isDashed = trimmed.range(
            of: #"^(upi|imps|neft|rtgs|ach|nach)(\s+(dr|cr))?\s*-"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let delimiters = isDashed ? "/|\\,;:-" : "/|\\,;:"

        var name: String?
        var vpaFallback: String?
        var utr: String?

        for field in trimmed.split(whereSeparator: { delimiters.contains($0) }) {
            var words: [String] = []
            for word in field.split(whereSeparator: \.isWhitespace).map(String.init) {
                let lower = word.lowercased()
                if lower.count == 12, lower.allSatisfy(\.isNumber) {
                    utr = utr ?? word
                } else if lower.range(of: #"^[a-z0-9][a-z0-9._-]*@[a-z][a-z0-9]+$"#, options: .regularExpression) != nil {
                    let local = lower.prefix { $0 != "@" }
                    if !local.allSatisfy(\.isNumber), vpaFallback == nil {
                        vpaFallback = local.replacingOccurrences(of: "[._]", with: " ", options: .regularExpression)
                    }
                } else if lower.range(of: #"^([a-z]{4}0[a-z0-9]{6}|[\dx*]+)$"#, options: .regularExpression) == nil {
                    // Not an IFSC code or a masked card or account number.
                    words.append(word)
                }
            }
            // Bank jargon wraps a name. Inside one it is part of it ("Amazon Pay India").
            let isNoise = { (word: String) in
                noiseTokens.contains(word.lowercased()) || bankCodes.contains(word.lowercased())
            }
            let trimmedWords = words.drop(while: isNoise).reversed().drop(while: isNoise).reversed()
            let candidate = trimmedWords.joined(separator: " ")
            if name == nil, candidate.contains(where: \.isLetter) {
                name = candidate
            }
        }

        guard let chosen = name ?? vpaFallback else { return ("Unknown", utr) }
        return (MerchantNormalizer.normalize(chosen), utr)
    }

    private static func usableColumnRef(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return nil }
        if trimmed.allSatisfy({ $0 == "0" || $0 == "-" || $0 == "." || $0.isWhitespace }) {
            return nil
        }
        if trimmed.caseInsensitiveCompare("na") == .orderedSame {
            return nil
        }
        return trimmed
    }

    /// Drops references repeated within the same statement so Actuali never
    /// merges distinct transactions under a shared account/mandate ID.
    @discardableResult
    static func dropRepeatedReferences(_ lines: inout [StatementLine]) -> Int {
        var counts: [String: Int] = [:]
        for line in lines {
            if let ref = line.reference {
                counts[ref, default: 0] += 1
            }
        }
        var dropped = 0
        for index in lines.indices {
            if let ref = lines[index].reference, (counts[ref] ?? 0) > 1 {
                lines[index].reference = nil
                dropped += 1
            }
        }
        return dropped
    }

    // MARK: - Self-Checks (Balance & Card Totals)

    static func validateBalances(_ lines: [StatementLine]) -> StatementValidation {
        let withBalance = lines.filter { $0.runningBalanceCents != nil }
        guard withBalance.count >= 2 else {
            return StatementValidation(
                status: .skipped,
                order: nil,
                checked: 0,
                matched: 0,
                issues: [
                    withBalance.isEmpty
                        ? String(localized: "statement.issue.noBalanceColumn")
                        : String(localized: "statement.issue.oneBalanceRow"),
                ]
            )
        }

        var ascMatches = 0
        var descMatches = 0
        var ascIssues: [String] = []
        var descIssues: [String] = []

        for index in 1..<withBalance.count {
            let current = withBalance[index]
            let previous = withBalance[index - 1]
            let curBal = current.runningBalanceCents ?? 0
            let prevBal = previous.runningBalanceCents ?? 0

            let ascDelta = curBal - prevBal
            if ascDelta == current.amountCents {
                ascMatches += 1
            } else {
                ascIssues.append(formatDeltaIssue(current, expectedCents: ascDelta))
            }

            let descDelta = prevBal - curBal
            if descDelta == previous.amountCents {
                descMatches += 1
            } else {
                descIssues.append(formatDeltaIssue(previous, expectedCents: descDelta))
            }
        }

        let checked = withBalance.count - 1
        let isDescending = descMatches > ascMatches
        let matched = isDescending ? descMatches : ascMatches
        let order: StatementOrder = isDescending ? .descending : .ascending

        if matched == checked {
            return StatementValidation(status: .passed, order: order, checked: checked, matched: matched, issues: [])
        }
        let failures = isDescending ? descIssues : ascIssues
        return StatementValidation(
            status: .failed,
            order: order,
            checked: checked,
            matched: matched,
            issues: [String(
                format: String(localized: "statement.issue.rowsDisagree"),
                Int64(checked - matched),
                Int64(checked)
            )] + Array(failures.prefix(5))
        )
    }

    static func validateCardTotals(
        _ lines: [StatementLine],
        figures: [StatementFigure]
    ) -> StatementValidation {
        let spentPatterns = [#"^purchases?"#, #"^cash\s*advances?"#, #"^finance\s*charges?"#, #"^fees?"#]
        let paidPatterns = [#"^payments?(?!\s*due)"#]

        var checks: [(name: String, statedCents: Int, parsedCents: Int)] = []
        var parseIssues: [String] = []

        func sumFigures(matching patterns: [String]) -> Int? {
            let matched = figures.filter { figure in
                patterns.contains { figure.label.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
            }
            guard !matched.isEmpty else { return nil }
            var total = 0
            for figure in matched {
                // Unlike india2actual's `?? 0`, surface unparseable totals explicitly.
                guard let cents = parseAmountCents(figure.value) else {
                    parseIssues.append(String(
                        format: String(localized: "statement.issue.unparseableTotal"),
                        figure.label,
                        figure.value
                    ))
                    return nil
                }
                total += abs(cents)
            }
            return total
        }

        if let spent = sumFigures(matching: spentPatterns) {
            let parsedSpent = -lines.reduce(0) { $0 + min($1.amountCents, 0) }
            checks.append((String(localized: "statement.total.purchasesAndFees"), spent, parsedSpent))
        }
        if let paid = sumFigures(matching: paidPatterns) {
            let parsedPaid = lines.reduce(0) { $0 + max($1.amountCents, 0) }
            checks.append((String(localized: "statement.total.paymentsAndCredits"), paid, parsedPaid))
        }

        guard !checks.isEmpty else {
            return StatementValidation(
                status: .skipped,
                order: nil,
                checked: 0,
                matched: 0,
                issues: parseIssues.isEmpty ? [String(localized: "statement.issue.noSummaryTotals")] : parseIssues
            )
        }

        var failures = checks.compactMap { check -> String? in
            guard check.statedCents != check.parsedCents else { return nil }
            return String(
                format: String(localized: "statement.issue.totalMismatch"),
                check.name,
                formatCents(check.statedCents),
                formatCents(check.parsedCents)
            )
        }
        failures.append(contentsOf: parseIssues)

        return StatementValidation(
            status: failures.isEmpty ? .passed : .failed,
            order: nil,
            checked: checks.count,
            matched: checks.count - (failures.count - parseIssues.count),
            issues: failures
        )
    }

    static func validateOpeningAndClosing(
        lines: [StatementLine],
        openingCents: Int?,
        closingCents: Int?,
        order: StatementOrder?
    ) -> StatementValidation? {
        guard let openingCents, let closingCents else { return nil }
        let sum = lines.reduce(0) { $0 + $1.amountCents }
        let expectedClosing = openingCents + sum
        var issues: [String] = []
        var checked = 1
        var matched = 0

        if expectedClosing == closingCents {
            matched += 1
        } else {
            issues.append(String(
                format: String(localized: "statement.issue.openingClosingMismatch"),
                formatCents(expectedClosing),
                formatCents(closingCents)
            ))
        }

        if let order, let endBal = order == .descending ? lines.first?.runningBalanceCents : lines.last?.runningBalanceCents {
            checked += 1
            if endBal == closingCents {
                matched += 1
            } else {
                issues.append(String(
                    format: String(localized: "statement.issue.finalRowMismatch"),
                    formatCents(endBal),
                    formatCents(closingCents)
                ))
            }
        }

        return StatementValidation(
            status: issues.isEmpty ? .passed : .failed,
            order: order,
            checked: checked,
            matched: matched,
            issues: issues
        )
    }

    private static func findOpeningBalance(in figures: [StatementFigure], isCreditCard: Bool) -> Int? {
        figures.first {
            $0.label.range(of: #"^(opening\s*balance|previous\s*balance|b\/f)"#, options: [.regularExpression, .caseInsensitive]) != nil
        }.flatMap { parseBalanceCents($0.value, isCreditCard: isCreditCard) }
    }

    private static func findClosingBalance(
        in figures: [StatementFigure],
        lines: [StatementLine],
        order: StatementOrder?,
        isCreditCard: Bool
    ) -> Int? {
        if let printed = figures.first(where: {
            $0.label.range(of: #"^(closing\s*balance|total\s*(amount|payment)\s*due|new\s*balance|statement\s*balance)"#, options: [.regularExpression, .caseInsensitive]) != nil
        }).flatMap({ parseBalanceCents($0.value, isCreditCard: isCreditCard) }) {
            return printed
        }
        if order == .descending {
            return lines.first?.runningBalanceCents
        }
        return lines.last?.runningBalanceCents
    }

    private static func formatDeltaIssue(_ line: StatementLine, expectedCents: Int) -> String {
        let snippet = String(line.rawDescription.prefix(40))
        return String(
            format: String(localized: "statement.issue.balanceDelta"),
            Transaction.formattedDate(from: line.date, style: .abbreviated),
            snippet,
            formatCents(expectedCents),
            formatCents(line.amountCents)
        )
    }

    private static func formatCents(_ cents: Int) -> String {
        (Decimal(cents) / 100).formatted(.number.precision(.fractionLength(2)))
    }

    private static func cell(_ row: [String], index: Int?) -> String {
        guard let index, index >= 0, index < row.count else { return "" }
        return row[index]
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
