import Foundation
import Synchronization
import Testing
@testable import Actuali

/// A server that resets a file's sync, which generating a new encryption key
/// does, refuses that copy's sync group for good (GH #1069).
struct SyncClientSyncResetTests {
    private final class Server: Sendable {
        let attempts = Mutex(0)
    }

    private func makeSyncClient(
        database: BudgetDatabase, refusal: String, server: Server
    ) async throws -> SyncClient {
        let session = StubTransport.session { _ in
            server.attempts.withLock { $0 += 1 }
            return StubTransport.Response(status: 400, body: Data(refusal.utf8))
        }
        let serverClient = ActualServerClient(session: session)
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("test-token")

        let syncClient = SyncClient(serverClient: serverClient, nodeId: "89e0e8e90b203f9e")
        try await syncClient.configure(database: database, fileId: "test-file", groupId: "test-group")
        return syncClient
    }

    @Test(arguments: ["file-has-reset", "file-has-new-key"])
    func aResetStopsSyncingAndKeepsUnsyncedChanges(refusal: String) async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.upstream, "CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT)")
        defer { cleanup(path) }
        let server = Server()
        let syncClient = try await makeSyncClient(database: database, refusal: refusal, server: server)

        try await syncClient.setNote(id: "note-1", note: "written offline")
        await syncClient.flushPendingSync()
        await syncClient.syncNow()
        await syncClient.automaticSync()

        #expect(server.attempts.withLock { $0 } == 1, "kept asking a server that can't accept this copy")
        #expect(await syncClient.hasPendingLocalWrites())
        await syncClient.cancelPendingSync()
    }

    @Test func anotherRefusalStillRetries() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.upstream, "CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT)")
        defer { cleanup(path) }
        let server = Server()
        let syncClient = try await makeSyncClient(
            database: database, refusal: "file-needs-upload", server: server
        )

        await syncClient.syncNow()
        await syncClient.syncNow()

        #expect(server.attempts.withLock { $0 } == 2)
        await syncClient.cancelPendingSync()
    }
}
