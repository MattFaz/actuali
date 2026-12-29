import CoreGraphics
import Foundation
import PDFKit
import Testing
import UIKit
@testable import Actuali

struct StatementPDFParserTests {
    private func line(page: Int = 1, y: CGFloat, _ cells: [(CGFloat, CGFloat, String)]) -> StatementPDFParser.PositionedLine {
        StatementPDFParser.PositionedLine(
            page: page,
            y: y,
            items: cells.map { StatementPDFParser.PositionedItem(x: $0.0, right: $0.1, y: y, text: $0.2) }
        )
    }

    @Test func parsesIndianAmountFormatsIntoExactCents() {
        #expect(StatementPDFParser.parseAmountCents("1,23,456.78") == 12_345_678)
        #expect(StatementPDFParser.parseAmountCents("Rs. 1,234.50") == 123_450)
        #expect(StatementPDFParser.parseAmountCents("₹450.05 Dr") == -45005)
        #expect(StatementPDFParser.parseAmountCents("INR 1,500.00 Cr") == 150_000)
        #expect(StatementPDFParser.parseAmountCents("(250.25)") == -25025)
        #expect(StatementPDFParser.parseAmountCents("−99.99") == -9999)
        #expect(StatementPDFParser.parseAmountCents("NIL") == nil)
        #expect(StatementPDFParser.parseAmountCents("-") == nil)
        #expect(StatementPDFParser.parseAmountCents("1.234,56") == 123_456)
        #expect(StatementPDFParser.parseAmountCents("1234,56") == 123_456)
        #expect(StatementPDFParser.parseAmountCents("1 234,56") == 123_456)
    }

    @Test func parsesDatesAndRejectsInvalidCalendarDays() {
        #expect(StatementPDFParser.parseDate("01/04/2026", order: .dmy) == 20_260_401)
        #expect(StatementPDFParser.parseDate("04/01/2026", order: .mdy) == 20_260_401)
        #expect(StatementPDFParser.parseDate("2026-04-01") == 20_260_401)
        #expect(StatementPDFParser.parseDate("5 Apr 26") == 20_260_405)
        #expect(StatementPDFParser.parseDate("31/02/2026") == nil)
        #expect(StatementPDFParser.parseDate("not a date") == nil)
    }

    @Test func cleansUPINarrationAndExtractsUTR() {
        let upi = StatementPDFParser.parseNarration("UPI/DR/412345678901/SWIGGY/YESB/swiggy@ybl/Payment")
        #expect(upi.payee == "Swiggy")
        #expect(upi.utr == "412345678901")

        let accountVpa = StatementPDFParser.parseNarration("UPI/412345678902/0000000000@BANK000/Payment")
        #expect(!accountVpa.payee.contains("@BANK000"))
        #expect(accountVpa.utr == "412345678902")
    }

    @Test func dropsRepeatedReferencesAcrossStatement() {
        var lines = [
            StatementLine(id: "1", date: 20_260_401, amountCents: -1000, payee: "A", rawDescription: "A", reference: "123456789012"),
            StatementLine(id: "2", date: 20_260_402, amountCents: -2000, payee: "B", rawDescription: "B", reference: "123456789012"),
            StatementLine(id: "3", date: 20_260_403, amountCents: -3000, payee: "C", rawDescription: "C", reference: "999999999999"),
        ]
        let dropped = StatementPDFParser.dropRepeatedReferences(&lines)
        #expect(dropped == 2)
        #expect(lines[0].reference == nil)
        #expect(lines[1].reference == nil)
        #expect(lines[2].reference == "999999999999")
    }

    @Test func reconstructsBankTableAndPassesBalanceCheck() {
        let lines = [
            line(y: 700, [(40, 80, "Date"), (120, 190, "Description"), (300, 360, "Withdrawal"), (390, 440, "Deposit"), (470, 520, "Balance")]),
            line(y: 675, [(40, 95, "01/04/2026"), (120, 260, "UPI/DR/412345678901/SWIGGY/ybl"), (300, 345, "450.50"), (470, 520, "9,549.50")]),
            line(y: 655, [(40, 95, "02/04/2026"), (120, 240, "NEFT ACME SALARY"), (390, 445, "50,000.00"), (470, 525, "59,549.50")]),
            line(y: 635, [(40, 95, "03/04/2026"), (120, 240, "ATM CASH WDL"), (300, 350, "2,000.00"), (470, 525, "57,549.50")]),
        ]
        let doc = StatementPDFParser.parse(lines: lines, pageTexts: ["mock"])
        #expect(doc != nil)
        #expect(doc?.isCreditCard == false)
        #expect(doc?.lines.count == 3)
        #expect(doc?.lines[0].amountCents == -45050)
        #expect(doc?.lines[0].payee == "Swiggy")
        #expect(doc?.lines[0].reference == "412345678901")
        #expect(doc?.lines[1].amountCents == 5_000_000)
        #expect(doc?.validation.status == .passed)
        #expect(doc?.validation.order == .ascending)
        #expect(doc?.closingBalanceCents == 5_754_950)
    }

    @Test func detectsDescendingOrderAndFailsOnBadDelta() {
        let validDesc = [
            StatementLine(id: "1", date: 20_260_403, amountCents: -2000, payee: "ATM", rawDescription: "ATM", runningBalanceCents: 8000),
            StatementLine(id: "2", date: 20_260_402, amountCents: 5000, payee: "Pay", rawDescription: "Pay", runningBalanceCents: 10000),
        ]
        let pass = StatementPDFParser.validateBalances(validDesc)
        #expect(pass.status == .passed)
        #expect(pass.order == .descending)

        let broken = [
            StatementLine(id: "1", date: 20_260_402, amountCents: -1000, payee: "A", rawDescription: "A", runningBalanceCents: 9000),
            StatementLine(id: "2", date: 20_260_403, amountCents: -9999, payee: "B", rawDescription: "B", runningBalanceCents: 7000),
        ]
        let fail = StatementPDFParser.validateBalances(broken)
        #expect(fail.status == .failed)
    }

    @Test func infersMonthFirstAndDayFirstDateOrder() {
        let mdyLines = [
            line(y: 700, [(40, 80, "Date"), (120, 190, "Description"), (300, 360, "Amount"), (420, 470, "Balance")]),
            line(y: 675, [(40, 95, "03/05/2026"), (120, 220, "Coffee"), (300, 345, "-4.50"), (420, 470, "95.50")]),
            line(y: 655, [(40, 95, "04/15/2026"), (120, 220, "Grocery"), (300, 345, "-20.00"), (420, 470, "75.50")]),
        ]
        let mdyDoc = StatementPDFParser.parse(lines: mdyLines, pageTexts: ["mock"])
        #expect(mdyDoc?.lines.count == 2)
        #expect(mdyDoc?.lines[0].date == 20_260_305)
        #expect(mdyDoc?.lines[1].date == 20_260_415)

        let dmyLines = [
            line(y: 700, [(40, 80, "Date"), (120, 190, "Description"), (300, 360, "Amount"), (420, 470, "Balance")]),
            line(y: 675, [(40, 95, "15/04/2026"), (120, 220, "Grocery"), (300, 345, "-20.00"), (420, 470, "75.50")]),
        ]
        #expect(StatementPDFParser.inferDateOrder(from: dmyLines) == .dmy)

        // An ISO date printed in a header/footer must not force .ymd onto DMY rows.
        let isoHeaderLines = [
            line(y: 740, [(40, 140, "Generated 2026-04-30")]),
            line(y: 700, [(40, 80, "Date"), (120, 190, "Description"), (300, 360, "Amount"), (420, 470, "Balance")]),
            line(y: 675, [(40, 95, "15/04/2026"), (120, 220, "Grocery"), (300, 345, "-20.00"), (420, 470, "75.50")]),
        ]
        #expect(StatementPDFParser.inferDateOrder(from: isoHeaderLines) == .dmy)
    }

    @Test func cardTotalsCheckSurfacesUnparseableFigures() {
        let lines = [
            StatementLine(id: "1", date: 20_260_401, amountCents: -5000, payee: "Shop", rawDescription: "Shop"),
        ]
        let unparseable = [StatementFigure(label: "Purchases", value: "N/A")]
        let result = StatementPDFParser.validateCardTotals(lines, figures: unparseable)
        #expect(result.status == .skipped)
        #expect(!result.issues.isEmpty)
        #expect(result.issues.first?.contains("Purchases") == true)
    }

    @Test func handlesPasswordProtectedPDFInMemory() throws {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: [CFString: Any] = [
            kCGPDFContextUserPassword: "secret",
            kCGPDFContextOwnerPassword: "owner",
        ]
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary)
        else {
            Issue.record("Failed to create encrypted PDF fixture")
            return
        }
        ctx.beginPDFPage(nil)
        ctx.endPDFPage()
        ctx.closePDF()

        let locked = try StatementPDFParser.open(data: data as Data, password: nil)
        if case .passwordRequired = locked {
            // expected
        } else {
            Issue.record("Expected passwordRequired")
        }

        let wrong = try StatementPDFParser.open(data: data as Data, password: "wrong")
        if case .wrongPassword = wrong {
            // expected
        } else {
            Issue.record("Expected wrongPassword")
        }

        let ok = try StatementPDFParser.open(data: data as Data, password: "secret")
        if case .opened = ok {
            // expected
        } else {
            Issue.record("Expected opened")
        }
    }

    @Test func readsSignsHoweverTheBankPrintsThem() {
        #expect(StatementPDFParser.parseAmountCents("500.00CR") == 50000)
        #expect(StatementPDFParser.parseAmountCents("500.00Dr") == -50000)
        #expect(StatementPDFParser.parseAmountCents("45.00-") == -4500)
        #expect(StatementPDFParser.parseAmountCents("$-5.00") == -500)
    }

    /// The statement's separators are the bank's, not the budget's.
    @Test func readsEitherDecimalMarkWithoutBeingTold() {
        #expect(StatementPDFParser.parseAmountCents("1.234,56") == 123_456)
        #expect(StatementPDFParser.parseAmountCents("1 234,56") == 123_456)
        #expect(StatementPDFParser.parseAmountCents("1,234.56") == 123_456)
        #expect(StatementPDFParser.parseAmountCents("1'234.56") == 123_456)
    }

    @Test(arguments: [
        ("THE COFFEE CLUB SYDNEY", "The Coffee Club Sydney"),
        ("NEFT ACME SALARY", "Acme Salary"),
        ("AMAZON PAY INDIA", "Amazon Pay India"),
        ("POS 1234XXXX5678 STARBUCKS MUMBAI", "Starbucks Mumbai"),
        ("SQ *BLUE BOTTLE", "Blue Bottle"),
        ("ATM CASH WDL", "Unknown"),
    ])
    func keepsTheWholeMerchantName(raw: String, payee: String) {
        #expect(StatementPDFParser.parseNarration(raw).payee == payee)
    }

    @Test func splitsDashSeparatedTransferNarrations() {
        let upi = StatementPDFParser.parseNarration("UPI-SWIGGY INSTAMART-SWIGGY8@YBL-YESB0YBLUPI-412345678901-PAYMENT")
        #expect(upi.payee == "Swiggy Instamart")
        #expect(upi.utr == "412345678901")
        // Outside those formats a dash belongs to the name.
        #expect(StatementPDFParser.parseNarration("JB HI-FI MELBOURNE").payee == "Jb Hi-Fi Melbourne")
        #expect(StatementPDFParser.parseNarration("ACHILLES-BURGER").payee == "Achilles-Burger")
    }

    /// Draws a one-page PDF so the test goes through PDFKit's own text
    /// extraction, not hand-placed cells.
    private func pdf(_ rows: [[(CGFloat, String)]], halfSteps: Set<Int> = []) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            context.beginPage()
            for (index, row) in rows.enumerated() {
                // A wrapped cell sits half a row below its anchor, inside maxLineGap.
                let y = 40 + CGFloat(index) * 22 - (halfSteps.contains(index) ? 11 : 0)
                for (x, text) in row {
                    (text as NSString).draw(
                        at: CGPoint(x: x, y: y),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 9)]
                    )
                }
            }
        }
    }

    private func parse(_ data: Data) throws -> StatementDocument {
        guard case .opened(let pageTexts, let lines) = try StatementPDFParser.open(data: data, password: nil) else {
            throw StatementPDFError.unreadable
        }
        return try #require(StatementPDFParser.parse(lines: lines, pageTexts: pageTexts))
    }

    @Test func readsABankStatementPDF() throws {
        let doc = try parse(pdf([
            [(40, "Debit Card Number: XXXX 1234")],
            [(40, "Closing Balance: 59,549.50")],
            [(40, "Date"), (120, "Description"), (330, "Withdrawal"), (420, "Deposit"), (500, "Balance")],
            [(40, "15/04/2026"), (120, "THE COFFEE CLUB"), (330, "450.50"), (500, "9,549.50")],
            [(40, "16/04/2026"), (120, "NEFT ACME SALARY"), (420, "50,000.00"), (500, "59,549.50")],
        ]))
        #expect(doc.isCreditCard == false)
        #expect(doc.lines.map(\.date) == [20_260_415, 20_260_416])
        #expect(doc.lines.map(\.amountCents) == [-45050, 5_000_000])
        #expect(doc.lines.map(\.payee) == ["The Coffee Club", "Acme Salary"])
        #expect(doc.validation.status == .passed)
        #expect(doc.closingBalanceCents == 5_954_950)
    }

    @Test func readsACreditCardStatementPDF() throws {
        let doc = try parse(pdf([
            [(40, "Credit Card Statement")],
            [(40, "Previous Balance: 1,000.00")],
            [(40, "Purchases: 250.00")],
            [(40, "Payments: 1,000.00")],
            [(40, "Total Amount Due: 250.00")],
            [(40, "Date"), (140, "Description"), (420, "Amount")],
            [(40, "15/04/2026"), (140, "BOOK SHOP"), (420, "250.00")],
            [(40, "16/04/2026"), (140, "THANK YOU"), (420, "1,000.00CR")],
        ]))
        #expect(doc.isCreditCard)
        #expect(doc.lines.map(\.amountCents) == [-25000, 100_000])
        #expect(doc.validation.status == .passed)
        // What is owed is a negative balance in Actuali.
        #expect(doc.openingBalanceCents == -100_000)
        #expect(doc.closingBalanceCents == -25000)
    }

    @Test func ignoresMetadataLinesBeforeCreditCardTable() throws {
        #expect(StatementPDFParser.roleForHeader("Credit Card Number") == nil)
        #expect(StatementPDFParser.roleForHeader("Credit Limit") == nil)
        #expect(StatementPDFParser.roleForHeader("Debit Card Number") == nil)
        #expect(StatementPDFParser.roleForHeader("Withdrawal Amount (Dr)") == .debit)
        #expect(StatementPDFParser.roleForHeader("Deposit Amount (Cr)") == .credit)
        #expect(StatementPDFParser.roleForHeader("Debit Amt (Dr)") == .debit)

        let doc = try parse(pdf([
            [(260, "Sample Bank Credit Card Statement")],
            [(50, "Credit Card Number"), (170, "Credit Limit"), (265, "Available Credit Limit")],
            [(50, "400000******0000"), (170, "100,000.00"), (280, "99,500.00")],
            [(50, "Statement Date"), (280, "Closing Balance")],
            [(40, "DATE"), (110, "TRANSACTION DETAILS"), (310, "MERCHANT CATEGORY"), (430, "AMOUNT (Rs.)"), (510, "CASHBACK EARNED")],
            [(40, "01/04/2026"), (110, "ACME MART,MUMBAI"), (310, "MISC STORE"), (430, "125.00 Dr"), (510, "0.00 Cr")],
            [(40, "01/04/2026"), (110, "ACME MART,MUMBAI"), (310, "MISC STORE"), (430, "125.00 Cr"), (510, "0.00 Dr")],
            [(40, "02/04/2026"), (110, "BILL PAYMENT - REF000123"), (430, "500.00 Cr"), (510, "0.00 Dr")],
            [(180, "15/03/2026 Terms and conditions revised across categories")],
        ]))
        #expect(doc.isCreditCard)
        #expect(doc.lines.count == 3)
        #expect(doc.lines.map(\.amountCents) == [-12500, 12500, 50000])
        #expect(doc.lines.map(\.date) == [20_260_401, 20_260_401, 20_260_402])
    }

    @Test func readsStackedSummaryFiguresAndLeftAlignedWrappedNarration() throws {
        let doc = try parse(pdf([
            [(260, "Credit Card Statement")],
            [(40, "Previous Balance"), (150, "Purchases"), (230, "Payments"), (310, "Total Payment Due"), (440, "Cash Advance Limit")],
            [(50, "1,000.00"), (160, "250.00"), (240, "1,000.00"), (320, "250.00 Dr"), (450, "50,000.00")],
            [(40, "Date"), (130, "Cheque"), (247, "Description"), (420, "Amount")],
            [(40, "15/04/2026"), (130, "000123"), (192, "UPI/DR/412345678901/SWIGGY"), (420, "250.00")],
            [(192, "9f03689dd")],
            [(40, "16/04/2026"), (247, "PAYMENT THANK YOU"), (420, "1,000.00CR")],
        ], halfSteps: [5]))
        #expect(doc.isCreditCard)
        #expect(doc.validation.status == .passed)
        #expect(doc.openingBalanceCents == -100_000)
        #expect(doc.closingBalanceCents == -25000)
        #expect(doc.lines.first?.rawDescription.contains("9f03689dd") == true)
        #expect(doc.lines.first?.reference == "412345678901")
    }

    @Test(arguments: [
        ("Withdrawals/Subtractions", StatementPDFParser.ColumnRole.debit),
        ("Debits/Withdrawals", .debit),
        ("Deposits/Additions", .credit),
        ("Deposits and Other Credits", .credit),
    ])
    func readsCompoundDebitAndCreditHeaders(label: String, role: StatementPDFParser.ColumnRole) {
        #expect(StatementPDFParser.roleForHeader(label) == role)
    }

    @Test func skipsASummaryStripThatNamesDebitsAndCredits() throws {
        let doc = try parse(pdf([
            [(40, "Credit Card Statement")],
            [(40, "Previous Balance"), (160, "Debits"), (260, "Credits"), (360, "New Balance")],
            [(40, "1,000.00"), (160, "250.00"), (260, "1,000.00"), (360, "250.00")],
            [(40, "Date"), (140, "Description"), (420, "Amount")],
            [(40, "15/04/2026"), (140, "BOOK SHOP"), (420, "250.00")],
            [(40, "16/04/2026"), (140, "THANK YOU"), (420, "1,000.00CR")],
        ]))
        #expect(doc.lines.map(\.amountCents) == [-25000, 100_000])
        #expect(doc.openingBalanceCents == -100_000)
        #expect(doc.closingBalanceCents == -25000)
    }

    @Test func aPaymentDueBoxIsNotAPaymentMade() throws {
        let doc = try parse(pdf([
            [(40, "Credit Card Statement")],
            [(40, "Purchases"), (160, "Payment Due")],
            [(40, "250.00"), (160, "25.00")],
            [(40, "Date"), (140, "Description"), (420, "Amount")],
            [(40, "15/04/2026"), (140, "BOOK SHOP"), (420, "250.00")],
        ]))
        #expect(doc.validation.status == .passed)
    }

    @Test func aStackedLabelNamesOnlyTheFigureDirectlyBelowIt() {
        let lines = [
            line(y: 760, [(40, 140, "Credit Card Statement")]),
            line(y: 740, [(100, 150, "Purchases"), (200, 250, "Payments")]),
            line(y: 728, [(100, 150, "250.00"), (200, 250, "0.00")]),
            line(y: 716, [(100, 150, "900.00"), (200, 250, "700.00")]),
            line(y: 690, [(40, 80, "Date"), (120, 190, "Description"), (420, 460, "Amount")]),
            line(y: 670, [(40, 95, "15/04/2026"), (120, 190, "BOOK SHOP"), (420, 460, "250.00")]),
        ]
        #expect(StatementPDFParser.parse(lines: lines, pageTexts: ["mock"])?.validation.status == .passed)
    }

    /// The label is centered over its column, so a wrapped cell can start left of the
    /// whole band and touch nothing.
    @Test func aWrappedCellInTheGutterJoinsTheColumnOnItsRight() {
        let lines = [
            line(y: 700, [(40, 95, "Date"), (110, 230, "Reference No"), (300, 420, "Description"), (450, 500, "Amount"), (520, 570, "Balance")]),
            line(y: 680, [(40, 95, "15/04/2026"), (110, 230, "ABC123456"), (300, 420, "BOOK SHOP"), (450, 500, "-5.00"), (520, 570, "95.00")]),
            line(y: 670, [(240, 262, "CITY")]),
        ]
        let doc = StatementPDFParser.parse(lines: lines, pageTexts: ["mock"])
        #expect(doc?.lines.first?.rawDescription == "BOOK SHOP CITY")
        #expect(doc?.lines.first?.reference == "ABC123456")
    }

    @Test func formatsPositionedLinesByVisualRowForAIFallback() {
        let lines = [
            line(page: 1, y: 700, [(40, 75, "01/04/2026"), (120, 200, "ACME MART"), (420, 460, "50.00 Dr")]),
            line(page: 1, y: 680, [(40, 75, "02/04/2026"), (120, 200, "CAFE"), (420, 460, "12.00 Dr")]),
        ]
        let formatted = StatementPDFParser.formattedPageTexts(from: lines, fallback: ["scrambled", ""])
        #expect(formatted[0] == "01/04/2026  ACME MART  50.00 Dr\n02/04/2026  CAFE  12.00 Dr")
        #expect(formatted[1] == "")
    }
}
