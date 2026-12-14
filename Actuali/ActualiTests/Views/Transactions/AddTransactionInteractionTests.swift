import GRDB
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import Actuali

@MainActor
@Suite(.serialized)
struct AddTransactionInteractionTests {
    @MainActor
    final class HostedForm {
        let controller: UIHostingController<AnyView>
        let window: UIWindow
        let previousWindow: UIWindow?

        init(
            store: BudgetStore,
            editing: Actuali.Transaction? = nil,
            notes: String = "",
            saveOverride: ((BudgetStore.TransactionForm) async throws -> PendingImportApprover.SaveResult)? = nil
        ) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            previousWindow = scene.windows.first { $0.isKeyWindow }
            controller = UIHostingController(rootView: AnyView(
                (editing.map { AddTransactionView(editing: $0) } ?? AddTransactionView(
                    accountId: "acct-1",
                    payee: "Cafe",
                    amountCents: 1000,
                    notes: notes,
                    saveOverride: saveOverride
                ))
                .environmentObject(store)
            ))
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 430, height: 1500)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }

        func notesField() throws -> UITextView {
            func find(in view: UIView) -> UITextView? {
                if let field = view as? UITextView {
                    return field
                }
                for child in view.subviews {
                    if let field = find(in: child) {
                        return field
                    }
                }
                return nil
            }
            let field = find(in: controller.view)
            return try #require(field)
        }

        func saveLocationSwitch() -> UISwitch? {
            func switches(in view: UIView) -> [UISwitch] {
                (view as? UISwitch).map { [$0] } ?? view.subviews.flatMap(switches)
            }
            // SwiftUI keeps the identifier off the UISwitch, so go by
            // position: Save Location is the row after Cleared.
            let all = switches(in: controller.view)
            return all.count == 2 ? all[1] : nil
        }

        /// Fire the form's ⌘Return shortcut, which runs the same save as the button.
        func tapSave() throws {
            let command = try #require(controller.keyCommands?.first {
                $0.input == "\r" && $0.modifierFlags == .command
            })
            let action = try #require(command.action)
            // Nil target walks the responder chain from the focused notes field.
            #expect(try notesField().becomeFirstResponder())
            #expect(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
        }

        func enterNotes(_ text: String) throws {
            let field = try notesField()
            field.text = text
            field.delegate?.textViewDidChange?(field)
        }
    }

    static func fixture() async throws -> (BudgetStore, BudgetDatabase, URL) {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('acct-1', 'Checking');
            INSERT INTO payees (id, name) VALUES ('cafe', 'Cafe');
            INSERT INTO category_groups (id, name) VALUES ('group-1', 'Spending');
            INSERT INTO categories (id, name, cat_group) VALUES
                ('food', 'Food', 'group-1'), ('business', 'Business', 'group-1');
            INSERT INTO transactions (id, acct, description, category, amount, date)
                VALUES ('history', 'acct-1', 'cafe', 'food', -1000, 20261001);
            INSERT INTO rules (id, conditions, actions) VALUES ('business-notes',
                '[{"op":"contains","field":"notes","value":"business"}]',
                '[{"op":"set","field":"category","value":"business"}]');
            """)
        }
        let store = try await makeTestStore(database: database)
        store.accounts = try await database.fetchAccounts()
        store.payees = [Payee(id: "cafe", name: "Cafe", transferAccountId: nil, tombstone: false)]
        store.categoryGroups = try await database.fetchCategoryGroups()
        return (store, database, path)
    }

    /// The deadline is only a backstop for a lookup that never happens; a
    /// loaded CI runner has needed well over 5s to host the form and fire it.
    static func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(predicate())
    }

    @Test func editingHidesTheReceiptFromNotes() async throws {
        let (store, database, path) = try await Self.fixture()
        defer { cleanup(path) }
        var transaction = try #require(await database.fetchTransaction(id: "history"))
        transaction.notes = "Gift\n" + PurchaseDetailsTests.taggedBlock
        let form = try HostedForm(store: store, editing: transaction)
        defer { form.close() }
        try await Self.waitUntil { (try? form.notesField().text) == "Gift" }

        try form.enterNotes("New")
        try form.tapSave()
        try await Self.waitUntil {
            let stored = try? database.dbQueueForTesting.read { db in
                try String.fetchOne(db, sql: "SELECT notes FROM transactions WHERE id = 'history'")
            }
            return stored == "New\n" + PurchaseDetailsTests.taggedBlock
        }
    }

    @Test func prefilledNotesHideTheReceiptAndKeepItOnSave() async throws {
        let (store, database, path) = try await Self.fixture()
        defer { cleanup(path) }
        let form = try HostedForm(store: store, notes: "Gift\n" + PurchaseDetailsTests.taggedBlock)
        defer { form.close() }
        try await Self.waitUntil { (try? form.notesField().text) == "Gift" }

        try form.tapSave()
        try await Self.waitUntil {
            let stored = try? database.dbQueueForTesting.read { db in
                try String.fetchOne(db, sql: "SELECT notes FROM transactions WHERE notes LIKE 'Gift%'")
            }
            return stored == "Gift\n" + PurchaseDetailsTests.taggedBlock
        }
    }

    @Test func rapidNotesEditsOnlyLookUpTheLatestInput() async throws {
        let (store, database, path) = try await Self.fixture()
        defer { cleanup(path) }
        let reads = Mutex(0)
        try await database.dbQueueForTesting.write { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT category FROM transactions") {
                    reads.withLock { $0 += 1 }
                }
            }
        }
        let form = try HostedForm(store: store)
        defer { form.close() }
        try await Self.waitUntil { reads.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(100))
        reads.withLock { $0 = 0 }

        try form.enterNotes("business")
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.withLock { $0 } == 0)
        try form.enterNotes("personal")
        try await Self.waitUntil { reads.withLock { $0 } > 0 }
        try await Task.sleep(for: .milliseconds(350))
        #expect(reads.withLock { $0 } == 1)
    }

    @Test func savingDuringPendingPreviewAppliesTheCurrentNotesRule() async throws {
        let (store, database, path) = try await Self.fixture()
        defer { cleanup(path) }
        let reads = Mutex(0)
        try await database.dbQueueForTesting.write { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.hasPrefix("SELECT category FROM transactions") {
                    reads.withLock { $0 += 1 }
                }
            }
        }
        let hosted = try HostedForm(store: store)
        defer { hosted.close() }
        try await Self.waitUntil { reads.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(100))
        reads.withLock { $0 = 0 }
        try hosted.enterNotes("business lunch")
        await Task.yield()
        #expect(reads.withLock { $0 } == 0)

        // Save must re-evaluate the current notes even while the form still
        // carries its earlier history-based preview.
        let id = try #require(try await store.saveTransaction(.init(
            accountId: "acct-1", type: .expense, amount: "10.00", payeeName: "Cafe",
            transferToAccountId: nil, categoryId: "food", notes: "business lunch",
            date: Date(), cleared: false,
            automaticCategoryPreview: .init(sourceCategoryId: "food", resultCategoryId: "food")
        )))
        let category = try await database.dbQueueForTesting.read { db in
            try String.fetchOne(db, sql: "SELECT category FROM transactions WHERE id = ?", arguments: [id])
        }
        #expect(category == "business")
    }

    @Test func pendingImportReviewPreviewsRuleCategory() async throws {
        let (store, database, path) = try await Self.fixture()
        defer { cleanup(path) }
        let ruleReads = Mutex(0)
        try await database.dbQueueForTesting.write { db in
            db.trace { event in
                if case .statement(let statement) = event,
                   statement.sql.localizedCaseInsensitiveContains("FROM rules") {
                    ruleReads.withLock { $0 += 1 }
                }
            }
        }
        let hosted = try HostedForm(store: store, saveOverride: { _ in .inserted("dummy") })
        defer { hosted.close() }

        try await Self.waitUntil { ruleReads.withLock { $0 } == 1 }
        try await Task.sleep(for: .milliseconds(100))
        ruleReads.withLock { $0 = 0 }

        try hosted.enterNotes("business lunch")
        try await Self.waitUntil { ruleReads.withLock { $0 } > 0 }
        try await Task.sleep(for: .milliseconds(350))
        #expect(ruleReads.withLock { $0 } == 1)
    }

    private struct FixedPosition: PositionSource {
        let position: Coordinates
        func requestPermission() async -> LocationAuthStatus {
            .granted
        }

        func authorizationStatus() -> LocationAuthStatus {
            .granted
        }

        func fetchPosition() async throws -> Coordinates {
            position
        }
    }

    /// GH #845: Save Location starts off near Home and on elsewhere.
    @Test(arguments: [(atHome: true, isOn: false), (atHome: false, isOn: true)])
    func saveLocationDefaultFollowsHome(atHome: Bool, isOn: Bool) async throws {
        let (store, _, path) = try await Self.fixture()
        defer {
            cleanup(path)
            UserDefaults.standard.removeObject(forKey: "homeLocation")
        }
        store.setPayeeLocationWritesEnabledForTesting(true)
        store.setLocationProviderForTesting(LocationProvider(
            source: FixedPosition(position: Coordinates(latitude: -33.85, longitude: 151.21))
        ))
        // ~1.1 km north when away.
        store.homeLocation = Coordinates(latitude: atHome ? -33.85 : -33.84, longitude: 151.21)

        let hosted = try HostedForm(store: store)
        defer { hosted.close() }
        try await Self.waitUntil { hosted.saveLocationSwitch() != nil }
        // Let the at-home check settle before reading the final state.
        try await Task.sleep(for: .milliseconds(300))
        #expect(hosted.saveLocationSwitch()?.isOn == isOn)
    }
}
