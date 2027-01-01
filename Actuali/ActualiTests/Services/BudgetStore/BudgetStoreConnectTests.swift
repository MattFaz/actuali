import Foundation
import Synchronization
import Testing
@testable import Actuali

/// The connect screen's state: when Connect is available, what it does, and
/// how the server's budget list is fetched.
@Suite(.serialized)
@MainActor
struct BudgetStoreConnectTests {
    private static let files = ListFilesResponse(
        status: "ok",
        data: [.init(fileId: "cloud-file-1", groupId: "group-1", name: "Test Budget", deleted: 0, encryptKeyId: nil)]
    )

    private final class RequestCounter: Sendable {
        private let count = Mutex(0)

        var value: Int {
            count.withLock { $0 }
        }

        func increment() {
            count.withLock { $0 += 1 }
        }
    }

    /// Store with a session on a stubbed server that signs any password in
    /// and lists one budget. `listRequests` counts how often the list was
    /// asked for.
    private func makeStore(listRequests: RequestCounter = RequestCounter()) async throws -> BudgetStore {
        let login = try JSONEncoder().encode(LoginResponse(status: "ok", data: .init(token: "test-token"), reason: nil))
        let files = try JSONEncoder().encode(Self.files)
        let session = StubTransport.session { request in
            let path = request.url?.path ?? ""
            if path.contains("account/login") {
                return StubTransport.Response(contentType: "application/json", body: login)
            }
            if path.contains("list-user-files") {
                listRequests.increment()
                return StubTransport.Response(contentType: "application/json", body: files)
            }
            throw URLError(.cannotConnectToHost)
        }
        let serverClient = ActualServerClient(session: session)
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("test-token")

        let store = BudgetStore.previewInstance()
        store.setServerClientForTesting(serverClient)
        return store
    }

    /// `serverURL` persists to UserDefaults and a sign-in writes the token to
    /// the Keychain; put both back so the host app is left as it was found.
    private func restoringSession(_ body: () async throws -> Void) async rethrows {
        let savedURL = UserDefaults.standard.string(forKey: "serverURL")
        let savedToken = Keychain.get(for: "authToken")
        defer {
            UserDefaults.standard.set(savedURL, forKey: "serverURL")
            if let savedToken {
                try? Keychain.set(savedToken, for: "authToken")
            } else {
                try? Keychain.remove(for: "authToken")
            }
        }
        try await body()
    }

    /// Connect with an empty password on a password server looked like a dead
    /// button: it probed the server and then did nothing.
    @Test func connectIsUnavailableWithoutAPasswordOnAPasswordServer() async throws {
        try await restoringSession {
            let store = BudgetStore.previewInstance()
            #expect(!store.canConnect(password: "hunter2"), "no server URL yet")

            store.serverURL = "https://budget.example.com"
            // Not probed yet: Connect is what finds out how the server signs in.
            #expect(store.canConnect(password: ""))

            store.availableLoginMethods = [LoginMethod(method: "password", displayName: "Password", active: 1)]
            #expect(!store.canConnect(password: ""))
            #expect(store.canConnect(password: "hunter2"))

            // OpenID is the active method: the password isn't what signs in.
            store.availableLoginMethods = [
                LoginMethod(method: "openid", displayName: "OpenID", active: 1),
                LoginMethod(method: "password", displayName: "Password", active: 0),
            ]
            #expect(store.canConnect(password: ""))
        }
    }

    /// Signing in and the budget section appearing both fetch the list at
    /// once; two requests meant the first to finish cleared the other's
    /// spinner and error.
    @Test func overlappingBudgetListFetchesShareOneRequest() async throws {
        let listRequests = RequestCounter()
        let store = try await makeStore(listRequests: listRequests)

        async let first: Void = store.fetchRemoteBudgets()
        async let second: Void = store.fetchRemoteBudgets()
        _ = await (first, second)

        #expect(listRequests.value == 1)
        #expect(store.remoteBudgets.map(\.name) == ["Test Budget"])
        #expect(store.isLoading == false)

        // A later fetch is a new request, not a replay of the finished one.
        await store.fetchRemoteBudgets()
        #expect(listRequests.value == 2)
    }

    /// Store for Connect on a stubbed server: `methods` is the login-methods
    /// answer, nil for a server that can't be reached. `logins` counts
    /// every password sign-in attempt, answered or not. `onProbe` runs as
    /// the login-methods request arrives.
    private func makeConnectStore(
        methods: [LoginMethod]?,
        logins: RequestCounter,
        onProbe: @escaping @Sendable () -> Void = {}
    ) throws -> BudgetStore {
        let login = try JSONEncoder().encode(LoginResponse(status: "ok", data: .init(token: "test-token"), reason: nil))
        let methodsBody = try JSONEncoder().encode(LoginMethodsResponse(status: "ok", methods: methods))
        let files = try JSONEncoder().encode(Self.files)
        let session = StubTransport.session { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("account/login-methods"), methods != nil {
                onProbe()
                return StubTransport.Response(contentType: "application/json", body: methodsBody)
            }
            if path.hasSuffix("account/login") {
                logins.increment()
                if methods != nil {
                    return StubTransport.Response(contentType: "application/json", body: login)
                }
            }
            if path.contains("list-user-files") {
                return StubTransport.Response(contentType: "application/json", body: files)
            }
            throw URLError(.cannotConnectToHost)
        }
        let store = BudgetStore.previewInstance()
        store.setServerClientForTesting(ActualServerClient(session: session))
        store.serverURL = "https://budget.example.com"
        return store
    }

    /// Onboarding and Connection & Data share one Connect: on a password
    /// server it signs in and lists the budgets to choose from.
    @Test func connectSignsInWithThePasswordAndListsTheBudgets() async throws {
        try await restoringSession {
            let logins = RequestCounter()
            let store = try makeConnectStore(
                methods: [LoginMethod(method: "password", displayName: "Password", active: 1)],
                logins: logins
            )

            await store.connectAndSignIn(password: "hunter2")

            #expect(store.error == nil)
            #expect(store.isConnected)
            #expect(logins.value == 1)
            #expect(store.remoteBudgets.map(\.name) == ["Test Budget"])
        }
    }

    /// On an OpenID server the password isn't what signs in; Connect finds
    /// that out and leaves sign-in to the OpenID button it reveals.
    @Test func connectLeavesAnOpenIDServerToItsOwnButton() async throws {
        try await restoringSession {
            let logins = RequestCounter()
            let store = try makeConnectStore(
                methods: [
                    LoginMethod(method: "openid", displayName: "OpenID", active: 1),
                    LoginMethod(method: "password", displayName: "Password", active: 0),
                ],
                logins: logins
            )

            await store.connectAndSignIn(password: "hunter2")

            #expect(logins.value == 0)
            #expect(!store.isConnected)
            #expect(store.supportsOpenIDLogin)
        }
    }

    @Test(arguments: [true, false])
    func openIDOnlySendsThePasswordForFirstSignIn(ownerExists: Bool) async throws {
        try await restoringSession {
            let logins = RequestCounter()
            let session = StubTransport.session { request in
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData)
                #expect(request.url?.host == "budget.example.com")
                #expect(body["loginMethod"] == "openid")
                #expect(body["password"] == (ownerExists ? nil : "first-password"))
                logins.increment()
                // Stop before presenting the browser.
                return StubTransport.Response(status: 400)
            }
            let client = ActualServerClient(session: session)
            try await client.configure(serverURL: "https://previous.example.com")
            let store = BudgetStore.previewInstance()
            store.setServerClientForTesting(client)
            store.serverURL = "budget.example.com"
            store.availableLoginMethods = [
                LoginMethod(method: "openid", displayName: "OpenID", active: 1),
                LoginMethod(method: "password", displayName: "Password", active: 0),
            ]
            store.ownerExists = ownerExists

            await store.loginWithOpenID(firstTimePassword: "first-password")

            #expect(logins.value == 1)
            #expect(!store.isConnected)
        }
    }

    /// A server that can't be reached is reported once, by the probe, rather
    /// than again as a failed password sign-in.
    @Test func connectStopsAfterAnUnreachableServerIsReported() async throws {
        try await restoringSession {
            let logins = RequestCounter()
            let store = try makeConnectStore(methods: nil, logins: logins)

            await store.connectAndSignIn(password: "hunter2")

            #expect(store.error != nil)
            #expect(logins.value == 0)
            #expect(!store.isConnected)
        }
    }

    /// The probe can wait out a request timeout. Connect has to stay busy
    /// meanwhile, or a second tap starts a second sign-in.
    @Test func connectStaysBusyWhileTheServerIsChecked() async throws {
        try await restoringSession {
            let probeArrived = Gate()
            let answerProbe = DispatchSemaphore(value: 0)
            let store = try makeConnectStore(
                methods: [LoginMethod(method: "password", displayName: "Password", active: 1)],
                logins: RequestCounter(),
                onProbe: {
                    probeArrived.open()
                    answerProbe.wait()
                }
            )

            let connecting = Task { await store.connectAndSignIn(password: "hunter2") }
            await probeArrived.wait()
            let busy = store.isLoading
            let canTapAgain = store.canConnect(password: "hunter2")
            answerProbe.signal()
            await connecting.value

            #expect(busy)
            #expect(!canTapAgain)
            #expect(!store.isLoading)
        }
    }

    /// Onboarding and Connection & Data share these rules, so both forms
    /// follow the server's answer the same way.
    @Test func signInFormFollowsTheServersLoginMethods() {
        let store = BudgetStore.previewInstance()
        // Not probed yet: ask for a password, the usual one.
        #expect(store.asksForPassword)
        #expect(store.passwordFieldLabel == String(localized: "Password"))
        #expect(!store.signsInWithOpenID)

        store.availableLoginMethods = [
            LoginMethod(method: "openid", displayName: "OpenID", active: 1),
            LoginMethod(method: "password", displayName: "Password", active: 0),
        ]
        store.ownerExists = true
        #expect(store.signsInWithOpenID)
        #expect(!store.asksForPassword)

        // No owner yet: the first OpenID sign-in needs the server password.
        store.ownerExists = false
        #expect(store.asksForPassword)
        #expect(store.passwordFieldLabel == String(localized: "Server password (first sign-in)"))

        store.availableLoginMethods = [LoginMethod(method: "password", displayName: "Password", active: 1)]
        #expect(!store.signsInWithOpenID)
        #expect(store.passwordFieldLabel == String(localized: "Password"))
    }

    /// A header row without a name isn't sent, so it isn't counted.
    @Test func onlyNamedCustomHeadersCount() {
        let store = BudgetStore.previewInstance()
        let saved = store.customHeaders
        defer { store.customHeaders = saved }

        store.customHeaders = [
            CustomHeader(name: "CF-Access-Client-Id", value: "id"),
            CustomHeader(name: "  ", value: "orphan"),
        ]

        #expect(store.configuredCustomHeaderCount == 1)
    }

    /// A list request that failed used to read as "No budgets were found on
    /// your server", which sent people looking for budgets that were there.
    @Test func failedBudgetListFetchIsReportedAsAFailureNotAnEmptyServer() async throws {
        // One store throughout, so the second fetch has a failure to clear.
        let listRequests = RequestCounter()
        let files = try JSONEncoder().encode(Self.files)
        let serverClient = ActualServerClient(session: StubTransport.session { _ in
            listRequests.increment()
            guard listRequests.value > 1 else { throw URLError(.cannotConnectToHost) }
            return StubTransport.Response(contentType: "application/json", body: files)
        })
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("test-token")
        let store = BudgetStore.previewInstance()
        store.setServerClientForTesting(serverClient)

        await store.fetchRemoteBudgets()

        #expect(store.remoteBudgetsLoadFailed)
        #expect(store.remoteBudgets.isEmpty)

        await store.fetchRemoteBudgets()

        #expect(!store.remoteBudgetsLoadFailed)
        #expect(store.remoteBudgets.count == 1)
    }

    /// Store with a session on a server that can't be reached. Requests wait
    /// for `release` first, when there is one.
    private func makeUnreachableStore(
        listRequests: RequestCounter = RequestCounter(),
        release: DispatchSemaphore? = nil
    ) async throws -> BudgetStore {
        let serverClient = ActualServerClient(session: StubTransport.session { _ in
            listRequests.increment()
            release?.wait()
            throw URLError(.cannotConnectToHost)
        })
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("test-token")
        let store = BudgetStore.previewInstance()
        store.setServerClientForTesting(serverClient)
        return store
    }

    /// The Budget tab asks for the list each time it appears, so working
    /// offline raised the same alert on every visit (GH #1010).
    @Test func failedBackgroundBudgetListFetchRaisesNoAlert() async throws {
        let store = try await makeUnreachableStore()

        await store.fetchRemoteBudgets(inBackground: true)

        #expect(store.error == nil)
        #expect(store.remoteBudgetsLoadFailed)
        #expect(store.isLoading == false)

        // Refresh Budgets in the menu still says why there is no list.
        await store.fetchRemoteBudgets()
        let shown = try #require(store.error)

        // An alert that is already up stays until it is dismissed.
        await store.fetchRemoteBudgets(inBackground: true)
        #expect(store.error == shown)
    }

    /// A shortcut that names a budget missing from this device looks for it on
    /// the server, and reports the failure itself (GH #1010).
    @Test func failedShortcutBudgetLookupRaisesNoAlert() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let listRequests = RequestCounter()
        let store = try await makeUnreachableStore(listRequests: listRequests)
        store.setFileManagerForTesting(BudgetFileManager(rootDirectoryForTesting: root))
        store.isConnected = true

        await #expect(throws: TransactionLogger.LoggerError.noBudgetLoaded) {
            try await store.localBudgetIDForIntent("not-on-this-device")
        }

        #expect(listRequests.value == 1)
        #expect(store.error == nil)
    }

    @Test func refreshJoiningABackgroundBudgetListFetchShowsItsError() async throws {
        let listRequests = RequestCounter()
        let release = DispatchSemaphore(value: 0)
        let store = try await makeUnreachableStore(listRequests: listRequests, release: release)

        // Each gate opens as its call starts. From there the call reaches the
        // shared request without suspending, so the refresh always joins it.
        let backgroundStarted = Gate()
        store.savedSessionWaitStartedForTesting = { backgroundStarted.open() }
        let background = Task { await store.fetchRemoteBudgets(inBackground: true) }
        await backgroundStarted.wait()
        let refreshStarted = Gate()
        store.savedSessionWaitStartedForTesting = { refreshStarted.open() }
        let refresh = Task { await store.fetchRemoteBudgets() }
        await refreshStarted.wait()
        release.signal()
        // Spare one, so a second request fails the count below, not hangs.
        release.signal()
        await background.value
        await refresh.value

        #expect(listRequests.value == 1)
        #expect(store.error != nil)
    }
}
