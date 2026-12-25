import Foundation
import PDFKit
import UIKit

enum StatementParseSource: String, Sendable, Equatable {
    case localParser
    case ai
}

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
    /// Plain text per PDF page, retained in memory so AI fallback can reuse it.
    var pageTexts: [String] = []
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
    ) async throws -> [AIImage] {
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
        return images
    }

    /// Picks the date order from unambiguous dates on the page: a first part
    /// above 12 can only be a day, a second part above 12 can only be a month.
    /// Falls back to the user's locale when every date is ambiguous.
    static func inferDateOrder(from lines: [PositionedLine], locale: Locale = .current) -> StatementDateOrder {
        for line in lines {
            for item in line.items {
                let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let range = NSRange(text.startIndex..., in: text)
                guard leadingDateRegex.firstMatch(in: text, range: range) != nil else { continue }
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
        forceCreditCard: Bool? = nil,
        dateOrder: StatementDateOrder? = nil,
        numberFormat: ActualNumberFormat = .commaDot,
        locale: Locale = .current
    ) -> StatementDocument? {
        let hasTextLayer = pageTexts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let order = dateOrder ?? inferDateOrder(from: lines, locale: locale)
        guard hasTextLayer,
              !lines.isEmpty,
              let headerIndex = lines.firstIndex(where: { isHeaderLine($0, dateOrder: order) })
        else { return nil }

        // Gather consecutive header lines (some banks wrap headers onto 2 lines).
        var headerLines = [lines[headerIndex]]
        var lastHeaderIndex = headerIndex
        for idx in (headerIndex + 1)..<lines.count {
            let candidate = lines[idx]
            guard candidate.page == lines[headerIndex].page,
                  !isAnchorLine(candidate, dateOrder: order),
                  !isSummaryLine(candidate),
                  lines[lastHeaderIndex].y - candidate.y <= maxHeaderGap,
                  candidate.items.contains(where: { roleForHeader($0.text) != nil })
            else { break }
            headerLines.append(candidate)
            lastHeaderIndex = idx
        }

        let aboveLines = Array(lines[..<headerIndex])
        let preamble = aboveLines.map { $0.items.map(\.text).joined(separator: " ") }
        let figures = readFigures(from: aboveLines)
        let isCard = forceCreditCard ?? detectCreditCard(in: preamble)

        // Build column bands strictly from header + dated transaction anchor lines
        // so prose or footers cannot bridge column gutters.
        let tableAnchorLines = lines[(lastHeaderIndex + 1)...].filter { isAnchorLine($0, dateOrder: order) }
        guard !tableAnchorLines.isEmpty else { return nil }

        let bands = inferColumnBands(from: headerLines + tableAnchorLines)
        guard bands.count >= 3 else { return nil }

        let headerRow = assignCells(for: headerLines, into: bands)
        guard let columnMap = mapColumns(from: headerRow) else { return nil }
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
                      isCreditCard: isCard,
                      numberFormat: numberFormat
                  )
            else { continue }

            let rawDesc = cell(row, index: columnMap.description)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedNarration = parseNarration(rawDesc)
            let explicitRef = columnMap.ref.flatMap { usableColumnRef(cell(row, index: $0)) }
            let balanceCents = columnMap.balance.flatMap { parseAmountCents(cell(row, index: $0), numberFormat: numberFormat) }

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
            ? validateCardTotals(parsedLines, figures: figures, numberFormat: numberFormat)
            : validateBalances(parsedLines)

        let openingCents = findOpeningBalance(in: figures, numberFormat: numberFormat)
        let closingCents = findClosingBalance(in: figures, lines: parsedLines, order: validation.order, numberFormat: numberFormat)
        let periodStart = parsedLines.map(\.date).min() ?? 0
        let periodEnd = parsedLines.map(\.date).max() ?? periodStart

        return StatementDocument(
            periodStart: periodStart,
            periodEnd: periodEnd,
            openingBalanceCents: openingCents,
            closingBalanceCents: closingCents,
            isCreditCard: isCard,
            lines: parsedLines,
            validation: validation,
            pageTexts: pageTexts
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

    static func isAnchorLine(_ line: PositionedLine, dateOrder: StatementDateOrder = .dmy) -> Bool {
        line.items.contains { item in
            let range = NSRange(item.text.startIndex..., in: item.text)
            return leadingDateRegex.firstMatch(in: item.text, range: range) != nil
                && parseDate(item.text, order: dateOrder) != nil
        }
    }

    static func isSummaryLine(_ line: PositionedLine) -> Bool {
        let joined = line.items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(joined.startIndex..., in: joined)
        return summaryLineRegex.firstMatch(in: joined, range: range) != nil
    }

    static func isHeaderLine(_ line: PositionedLine, dateOrder: StatementDateOrder = .dmy) -> Bool {
        guard !isAnchorLine(line, dateOrder: dateOrder), !isSummaryLine(line) else { return false }
        let matched = line.items.count { roleForHeader($0.text) != nil }
        return matched >= 2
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
        let center = (item.x + item.right) / 2
        if let direct = bands.firstIndex(where: { center >= $0.left - 1 && center <= $0.right + 1 }) {
            return direct
        }
        return bands.indices.min {
            abs(((bands[$0].left + bands[$0].right) / 2) - center)
                < abs(((bands[$1].left + bands[$1].right) / 2) - center)
        }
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
                let range = NSRange(item.text.startIndex..., in: item.text)
                guard leadingDateRegex.firstMatch(in: item.text, range: range) != nil,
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
        (.drcr, #"^(drcr|crdr|debitcredit|drcrindicator)$"#),
        (.drcr, #"^(transaction)?type$"#),
        (.date, #"^(txn|tran|transaction|posting|post|entry|booking|trade)?d(ate|t)$"#),
        (.date, #"^dateoftransaction$"#),
        (.date, #"^date(and)?time$"#),
        (.description, #"(narration|particular|description|remark|detail|narrative)"#),
        (.debit, #"^(withdrawal|debit|dr)"#),
        (.credit, #"^(deposit|credit|cr)"#),
        (.balance, #"(balance|^bal$)"#),
        (.amount, #"^(amount|amt|txnamount|transactionamount)"#),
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
        pattern: #"credit\s*card|card\s*(account\s*)?(no\b|number)"#,
        options: [.caseInsensitive]
    )

    private static func detectCreditCard(in preamble: [String]) -> Bool {
        preamble.contains { text in
            let range = NSRange(text.startIndex..., in: text)
            return cardStatementRegex.firstMatch(in: text, range: range) != nil
        }
    }

    private static let figureRegex = try! NSRegularExpression(
        pattern: #"^([A-Za-z][A-Za-z\s&/().-]{2,40}?)\s*[:=-]?\s*((?:(?:INR|Rs\.?)\s*)?[₹$]?\s*\(?-?\d[\d,]*\.\d{2}\)?(?:\s*(?:Dr|Cr)\.?)?)$"#,
        options: [.caseInsensitive]
    )

    private static func readFigures(from lines: [PositionedLine]) -> [StatementFigure] {
        var figures: [StatementFigure] = []
        for line in lines {
            let joined = line.items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(joined.startIndex..., in: joined)
            if let match = figureRegex.firstMatch(in: joined, range: range),
               let labelRange = Range(match.range(at: 1), in: joined),
               let valueRange = Range(match.range(at: 2), in: joined) {
                figures.append(StatementFigure(
                    label: joined[labelRange].trimmingCharacters(in: .whitespacesAndNewlines),
                    value: String(joined[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                ))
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

    /// Parses an amount string directly into integer cents without floating-point rounding.
    /// Supports `Dr`/`Cr`, `(123.45)`, Unicode minus, `Rs.`/`INR`/`₹`/`$`, and the
    /// decimal/grouping convention defined by `numberFormat` (including Indian grouping).
    static func parseAmountCents(
        _ raw: String,
        numberFormat: ActualNumberFormat = .commaDot
    ) -> Int? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var negative = false
        if let marker = text.firstMatch(of: #/(?i)(^|\s)(dr|cr)\b\.?/#) {
            negative = marker.2.lowercased() == "dr"
            text.removeSubrange(marker.range)
        }

        text = text.replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("("), text.hasSuffix(")") {
            negative = true
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.hasPrefix("-") {
            negative = true
        }

        // Strip currency markers before filtering digits so `Rs.` doesn't leave a stray dot.
        text = text.replacingOccurrences(of: #"(?i)\b(inr|rs)\b\.?"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "₹", with: " ").replacingOccurrences(of: "$", with: " ")

        let decimal = Character(numberFormat.decimalSeparator)
        let digitsOnly = String(text.compactMap { character -> Character? in
            if character == decimal {
                return "."
            }
            return character.isNumber ? character : nil
        })
        guard digitsOnly.contains(where: \.isNumber) else { return nil }

        let parts = digitsOnly.split(separator: ".", omittingEmptySubsequences: false)
        let wholeText: String
        let fracText: String
        if parts.count == 1 {
            wholeText = String(parts[0])
            fracText = "00"
        } else {
            let last = String(parts[parts.count - 1])
            wholeText = parts.dropLast().joined()
            fracText = last
        }

        guard let whole = Int(wholeText.isEmpty ? "0" : wholeText) else { return nil }
        let paddedFrac = String((fracText + "00").prefix(2))
        guard let centsPart = Int(paddedFrac) else { return nil }

        // Check overflow defensively for garbage tokens (account numbers parsed as money).
        let (scaled, overflow1) = whole.multipliedReportingOverflow(by: 100)
        guard !overflow1 else { return nil }
        var (total, overflow2) = scaled.addingReportingOverflow(centsPart)
        guard !overflow2 else { return nil }

        // Round half-up if 3+ decimal digits appeared.
        if fracText.count > 2,
           let third = fracText.dropFirst(2).first?.wholeNumberValue,
           third >= 5 {
            total += 1
        }
        return negative ? -total : total
    }

    private static func resolveAmountCents(
        row: [String],
        map: ColumnMap,
        isCreditCard: Bool,
        numberFormat: ActualNumberFormat
    ) -> Int? {
        let debit = parseAmountCents(cell(row, index: map.debit), numberFormat: numberFormat).flatMap { $0 == 0 ? nil : $0 }
        let credit = parseAmountCents(cell(row, index: map.credit), numberFormat: numberFormat).flatMap { $0 == 0 ? nil : $0 }

        if map.debit != nil || map.credit != nil {
            if let credit {
                return abs(credit)
            }
            if let debit {
                return -abs(debit)
            }
        }

        let amountText = cell(row, index: map.amount)
        guard let amount = parseAmountCents(amountText, numberFormat: numberFormat), amount != 0 else { return nil }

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
            if amountText.range(of: #"\b(cr|dr)\b"#, options: [.regularExpression, .caseInsensitive]) == nil {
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

        let tokens = trimmed.split(whereSeparator: { "/|\\,;:".contains($0) || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let utr = tokens.first { $0.count == 12 && $0.allSatisfy(\.isNumber) }

        // Prefer a readable merchant token before falling back to VPA local part.
        var candidate: String?
        var vpaFallback: String?

        for token in tokens {
            let lower = token.lowercased()
            if lower.count == 12, lower.allSatisfy(\.isNumber) {
                continue
            }
            if lower.range(of: #"^[a-z]{4}0[a-z0-9]{6}$"#, options: .regularExpression) != nil {
                continue
            } // IFSC
            if lower.range(of: #"^[\dx*]+$"#, options: .regularExpression) != nil {
                continue
            } // masked card/acct
            if noiseTokens.contains(lower) || bankCodes.contains(lower) {
                continue
            }

            // Bare account number dressed as VPA (`000000000@BANK000`) is not a payee.
            if lower.range(of: #"^\d{6,}@[a-z]{2,}\d+$"#, options: .regularExpression) != nil {
                continue
            }

            if let atIndex = token.firstIndex(of: "@"),
               lower.range(of: #"^[a-z0-9][a-z0-9._-]*@[a-z][a-z0-9]+$"#, options: .regularExpression) != nil {
                let local = String(token[..<atIndex])
                if !local.allSatisfy(\.isNumber), vpaFallback == nil {
                    vpaFallback = local.replacingOccurrences(of: ".", with: " ")
                        .replacingOccurrences(of: "_", with: " ")
                }
                continue
            }

            if token.contains(where: \.isLetter), candidate == nil {
                candidate = token
            }
        }

        guard let chosen = (candidate ?? vpaFallback)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !chosen.isEmpty
        else { return ("Unknown", utr) }
        let display = chosen == chosen.uppercased() && chosen.count > 4
            ? chosen.capitalized
            : chosen
        return (display, utr)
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
        figures: [StatementFigure],
        numberFormat: ActualNumberFormat = .commaDot
    ) -> StatementValidation {
        let spentPatterns = [#"^purchases?"#, #"^cash\s*advances?"#, #"^finance\s*charges?"#, #"^fees?"#]
        let paidPatterns = [#"^payments?"#]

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
                guard let cents = parseAmountCents(figure.value, numberFormat: numberFormat) else {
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

    private static func findOpeningBalance(in figures: [StatementFigure], numberFormat: ActualNumberFormat) -> Int? {
        figures.first {
            $0.label.range(of: #"^(opening\s*balance|previous\s*balance|b\/f)"#, options: [.regularExpression, .caseInsensitive]) != nil
        }.flatMap { parseAmountCents($0.value, numberFormat: numberFormat) }
    }

    private static func findClosingBalance(
        in figures: [StatementFigure],
        lines: [StatementLine],
        order: StatementOrder?,
        numberFormat: ActualNumberFormat
    ) -> Int? {
        if let printed = figures.first(where: {
            $0.label.range(of: #"^(closing\s*balance|total\s*amount\s*due|new\s*balance|statement\s*balance)"#, options: [.regularExpression, .caseInsensitive]) != nil
        }).flatMap({ parseAmountCents($0.value, numberFormat: numberFormat) }) {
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
