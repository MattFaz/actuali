# AGENTS.md

Guidance for AI coding agents (and humans) working in this repository. `CLAUDE.md` is a symlink to this file. See also [CONTRIBUTING.md](CONTRIBUTING.md). Before changing how a screen looks, read [DESIGN.md](DESIGN.md).

## Project Overview

Actuali is a native iOS companion app for [Actual Budget](https://actualbudget.org/), a local-first personal finance tool. It implements Actual's CRDT sync engine natively in Swift for offline-first operation with automatic synchronization.

Repo layout:

- `Actuali/` — the Xcode project: app (`Actuali/`), unit tests (`ActualiTests/`), UI tests (`ActualiUITests/`)
- `website/` — Astro marketing/support site, including the changelog
- `dev/` — development scripts and fixtures
- `actual/` — (optional, gitignored) local clone of [actualbudget/actual](https://github.com/actualbudget/actual) used as the reference implementation

## Build and Test

```bash
# Build
xcodebuild -project Actuali/Actuali.xcodeproj -scheme Actuali -sdk iphonesimulator build

# Unit tests (what CI runs; UI tests are excluded from CI)
xcodebuild test \
  -project Actuali/Actuali.xcodeproj \
  -scheme Actuali \
  -destination 'platform=iOS Simulator,name=<any installed iPhone simulator>' \
  -skip-testing:ActualiUITests
# List what's available with: xcrun simctl list devices available | grep iPhone

# Regenerate protobuf (only if sync.proto changes — never hand-edit Generated/)
protoc --swift_out=Actuali/Actuali/Generated/ Actuali/Actuali/Resources/sync.proto
```

Requirements: Xcode 27 with the iOS 27 SDK (CI pins Xcode 27.2) — the widgets' Extra Large Portrait family, `systemExtraLargePortrait`, doesn't exist in Xcode 26. Xcode 26 can still make Debug builds. There, the `canImport(WidgetKit, _version: 749)` gates in `ActualiWidgets/` drop the Overview widget and Extra Large Portrait. A Release build without the iOS 27 SDK stops at an `#error`. Swift Package Manager resolves dependencies (GRDB, SwiftProtobuf, ZIPFoundation) on first build.

`IPHONEOS_DEPLOYMENT_TARGET` is 18.0, so the app ships to iOS 18 while still building against the iOS 27 SDK — the two are independent and both are needed. Code may use an API newer than iOS 18 behind `@available` / `#available` (iOS 26's `FoundationModels` in `TransactionTextParser`, iOS 27's `systemExtraLargePortrait` in `ActualiWidgets/WidgetSupport.swift`), which is why the newer SDK stays a hard requirement. Using any API newer than the deployment target without a gate is a compile error, so the build itself guards the floor for API availability.

What the compiler can't guard is anything the OS resolves at runtime, so the unit suite should run on both the newest runtime and iOS 18. CI currently runs only the iOS 27 leg — Xcode 27.2 can't download an iOS 18 simulator runtime — so check the floor locally with `dev/scripts/sim-test.sh ios18` where one is installed. Two known traps live in that gap — SF Symbols added after SF Symbols 6 render blank rather than failing, and SQLite in iOS 18 predates 3.46.0, so a numeric separator inside a SQL string (`500_000`) throws `unrecognized token` at runtime. Plain Swift numeric literals are fine; only digits inside a SQL string matter.

### Notes for agents

- **Always pass an explicit timeout** on `xcodebuild` (600000 ms is safe). A full `xcodebuild test` exceeds the default 2-minute shell limit and will be killed mid-run, which looks like a build failure but isn't.
- **Run simulator work through `dev/scripts/sim-test.sh`** when other agents may share the machine. It picks a free available iPhone simulator and holds it for the run, so parallel runs wait instead of cancelling each other. `dev/scripts/sim-test.sh <iosN|any|duo> [xcodebuild args]` runs the unit tests (`ios18` for the deployment floor, `duo` for an iPhone Duo, which no other target picks; UI tests only when named with `-only-testing:ActualiUITests/...`). `dev/scripts/sim-test.sh run <iosN|any|duo> [driver command]` launches the app with a fresh demo budget, then runs the driver with `$UDID` set. The header documents exit codes; its tests are in `dev/scripts/test_sim_test.py`.
- **Reuse the existing simulators; don't `simctl create`/`delete` per run.** Booting a fresh device costs more than the test run.
- **Narrow the test run.** `-only-testing:ActualiTests/SomeTests` for a single suite; `-skip-testing:ActualiUITests` is the CI-equivalent full run. Don't run UI tests to validate a unit-level change.
- **Pipe to a filter, don't read raw output.** `xcodebuild ... 2>&1 | grep -E 'error:|warning:|\*\* (TEST|BUILD) (SUCCEEDED|FAILED) \*\*'` — full xcodebuild output is tens of thousands of lines.
- **Format before committing.** SwiftFormat (`brew install swiftformat`, config in `.swiftformat`) is enforced by a required CI check. Run `swiftformat Actuali` on your changes before committing — or install the pre-commit hook once (`ln -s "$(pwd)/dev/scripts/pre-commit" "$(git rev-parse --git-path hooks)/pre-commit"`) and it happens automatically. `Actuali/Actuali/Generated/` is excluded: never reformat it.
- CI is GitHub Actions. `gh pr checks` exits **8** when checks are still pending — that is a state, not a failure, so don't retry on it. To wait, use `gh pr checks <pr> --watch` rather than polling in a loop.

### Concurrency (Swift 6)

`SWIFT_VERSION = 6.0` on every target, with `SWIFT_STRICT_CONCURRENCY = complete` on the app target and the `SWIFT_UPCOMING_FEATURE_*` flags set at project level. New code is checked for data races: keep UI state on `@MainActor` and I/O in actors rather than reaching for `@unchecked Sendable`. The three existing escape hatches each carry a comment justifying them — add a new one only with the same.

Three rules cover most of what the compiler will stop you on:

- **GRDB `Row` is not `Sendable`, so it can't leave a `read`/`write` closure.** Map rows into a `Sendable` type *inside* the closure and let only that cross the boundary — a domain type where one exists (`BudgetDatabase.nearbyPayees`), otherwise a small local projection or tuple (see `BudgetDatabaseSplitTests.SplitRow`). Don't widen the closure's return to `Any`.
- **`BudgetDatabase` keeps a strict async/sync split.** Async methods use `try await dbQueue.read`; the synchronous write path uses `try dbQueue.read` and must not suspend (`fetchNote` vs `notesTableExists`). Keep the two apart: under `NONISOLATED_NONSENDING_BY_DEFAULT` a `nonisolated async` body runs on the *caller's* actor, so a blocking DB call in an async method can now block the main thread.
- **Pure static helpers on `View` types need `nonisolated`.** They otherwise inherit `@MainActor` from the conformance, which forces `@MainActor` onto every test that calls them (`MonthPicker.title`, `ReportsTabView.resolvePageId`, `RuleIdMultiPicker.toggling`). Mark the helper, don't annotate the test. If a helper needs main-actor state it isn't pure — move it onto the model instead, as `BudgetTransferContext.rankedCategories` does.

## Architecture

```text
UI (SwiftUI Views)
    ↓
BudgetStore (@MainActor, ObservableObject)   — single source of truth for app state
    ↓
Services layer
    ├── BudgetDatabase (GRDB) → SQLite
    ├── SyncClient (actor) → CRDT sync engine
    └── ActualServerClient (actor) → network
```

Key files (under `Actuali/Actuali/`):

- `Services/BudgetStore.swift` — main app state
- `Services/Sync/SyncClient.swift` — sync orchestration (actor)
- `Services/Database/BudgetDatabase.swift` — GRDB SQLite wrapper
- `Services/Network/ActualServerClient.swift` — API client (actor)

### CRDT Sync Engine (`Services/Sync/`)

- `HybridLogicalClock.swift` / `HLCTimestamp.swift` — causality ordering (`2019-06-03T16:40:53.876Z-0000-9f66d38cba0ef956` format)
- `MerkleTree.swift` — sync diffing (ternary trie, minute-resolution buckets)
- `MessageGenerator.swift` — field-level CRDT message creation
- `SyncEncoder.swift` — protobuf encoding/decoding

Write flow: local SQLite → generate CRDT messages → store in `messages_crdt` → update Merkle tree → sync to server (1s debounce). Reads are plain SQLite queries with no CRDT overhead.

The sync engine must stay byte-for-byte compatible with upstream Actual. For any sync-engine change, check the corresponding behavior in the upstream repo (`packages/crdt`, `packages/loot-core`) and reference it in your PR so it can be verified.

### Data Format Quirks

- Dates: `YYYYMMDD` integers (e.g. `20251209`)
- Amounts: integer cents (e.g. `1050` = $10.50)
- Booleans: `0`/`1` integers
- Monthly budgets live in either `zero_budgets` or `reflect_budgets` depending on budget type — check both

## Coding Standards (Ponytail / Lazy Senior Dev)

Operate in "lazy senior dev" mode: lazy means efficient, not careless. The best code is the code never written.

Before writing code, stop at the first rung that holds:
1. Does this need to be built at all? (YAGNI)
2. Does the standard library already do this? Use it.
3. Does a native platform feature cover it? Use it.
4. Does an already-installed dependency solve it? Use it.
5. Can this be one line? Make it one line.
6. Only then: write the minimum code that works.

Rules:
- Match the style, naming, and idioms of the surrounding code. Read neighboring files before writing new ones.
- Keep it simple (KISS): prefer the smallest change that solves the problem. No abstractions that weren't explicitly requested, no speculative feature flags or configuration for needs that don't exist yet.
- No boilerplate nobody asked for. Deletion over addition. Boring over clever. Fewest files possible.
- Don't repeat yourself (DRY): before writing a helper, search for an existing one — this codebase already has utilities for amounts, dates, and database access. But don't force abstractions to unify code that is only coincidentally similar.
- Question complex requests: "Do you actually need X, or does Y cover it?"
- Pick the edge-case-correct option when two stdlib approaches are the same size (lazy means less code, not the flimsier algorithm).
- Mark intentional simplifications with a `ponytail:` comment. If the shortcut has a known ceiling (e.g. global lock, O(n²) scan, naive heuristic), name the ceiling and the upgrade path in the comment.
- Respect the concurrency model: UI state on `@MainActor` via `BudgetStore`; I/O and sync in `actor` services. Don't introduce ad-hoc `DispatchQueue`/`Task.detached` hops around it.
- No dead code: don't leave commented-out blocks, unused parameters, or "just in case" branches.
- Comments explain *why* (constraints, upstream parity, non-obvious invariants), not *what* the next line does.
- Keep changes scoped: don't reformat, rename, or refactor code unrelated to the task at hand.
- Tag new views for UI tests: `.accessibilityIdentifier()` on the elements a UI test attaches to (buttons, fields, rows), using the dotted, feature-scoped names already in the codebase (`categoryEditor.name`, `transactionRow.<id>`). Identifiers are not user-facing and stay out of the String Catalogs.

### Localization

- Every user-facing string must come from the appropriate String Catalog through `String(localized:)` or a localized SwiftUI initializer; this includes accessibility labels, errors, notifications, AppIntents, and service messages. Main app strings go in `Actuali/Actuali/Localizable.xcstrings`, App Shortcut phrases in `Actuali/Actuali/AppShortcuts.xcstrings`, and widget strings in `Actuali/ActualiWidgets/Localizable.xcstrings`.
- Add all seven supported locale values when introducing a catalog key, keep format placeholders identical, and run `python3 dev/scripts/validate-localization.py`.
- When adding a language, update both the catalog and the Xcode `knownRegions` metadata, then extend the validator's supported locale list.

### Search

There are already three search implementations; pick one, don't add another.

- **Pickers** (choose one item, then dismiss — payee, category, account): `PickerSearchBar` in a `.pinnedBar(edge: .top)` (a `safeAreaBar` on iOS 26, so the field floats as glass), always visible. The payee picker is the exception and stays in a `.safeAreaInset`: a `safeAreaBar` drops its select-all `TextSelection`, so typing appends to the pre-filled name (GH #486). It draws the same capsule and 16 pt side margins as the system search field; don't put a bare field against the screen edge.
- **On-demand search** (the Accounts list, an account's transactions, All Accounts): `.onDemandSearch`, so those screens keep the list's space until search is asked for (#766). It is the native minimized toolbar search on iOS 26 and 27.3+, and the `CapsuleSearchField` fallback on iOS 18 and 27.0–27.2, so every change has two paths to check. `ActualiUITests/SearchUITestHelpers.swift` drives both.
- **Plain `.searchable`** for the rest (the category, tag and uncategorized transaction lists, plus Rules, Schedules, Tags), always with `placement: .navigationBarDrawer(displayMode: .always)` so the field doesn't hide on scroll.

Rules that have already bitten:

- **The fallback field is a top `pinnedBar`, and top bars and insets stack inward.** Apply `.onDemandSearch` *after* any other top inset (a pinned summary card), or the field opens underneath it instead of at the top of the screen.
- **A UIKit text field in a search bar must behave like a SwiftUI `TextField`.** Give it `.preferredFont(forTextStyle: .body)` with `adjustsFontForContentSizeCategory`, and size it with `sizeThatFits` rather than a fixed `.frame(height:)` (`CategorySearchField`). Otherwise it ignores Dynamic Type and makes its bar taller than the others.
- **Prompts are "Search" plus a lowercase plural noun** ("Search accounts", "Search payees"), not title case.
- **A query with no matches shows `ContentUnavailableView.search(text:)`**, never an empty list or the screen's "nothing here yet" state. (`AccountDetailView` keeps its own "No matching transactions" because its status filter shares the message.)
- **Search fields we build ourselves don't capitalize or autocorrect** (`PickerSearchBar` fields, `CapsuleSearchField`); the payee picker is the exception, since its field also names a new payee. **Don't chain `.textInputAutocapitalization` / `.autocorrectionDisabled` onto `.searchable`**: they are environment values, so they leak into every sheet presented from inside that view (`UpcomingScheduleSections` opens the schedule editor from within a transaction list).
- **The clear button's accessibility label is "Clear text"**, the label iOS gives its own.

### AI features

Anything that sends the user's data to their AI provider is an `AIFeature` (`Services/LLM/AIDataAccess.swift`). Three layers carry data from a permission to a prompt, and each only gets what the one before let through:

1. **The declaration.** A feature's `Definition` is one block: its title, the data it sends (`required` for what it can't work without, `optional`, each with a note, for what the user may switch off), a model and reference cost per provider, and what it never sends. The AI Assistant settings pages are drawn from it, so it is also the privacy disclosure.
2. **The context.** An `AIContext` (`AIContext.swift`) is built from the user's choices (`AIDataAccess`) and is the only way data reaches a feature. A kind that is switched off isn't in it and isn't read from the budget at all. An `AIManifest`, built from the same choices, says what a request will carry, for showing the user before it is sent.
3. **The prompt.** The feature turns its context into an `AIPrompt` and sends it through an `LLMClient` (`ReceiptReader`). Its text is laid out with `PromptText`: lines and `PromptSection`s in a builder, with Swift's own `for`, `filter` and `if` deciding what goes in. The clients know nothing of the features.

- **Don't read budget data into a prompt any other way.** A new kind of data is a case in `AIData`, a property and a line in `AIContext`, and for budget data a method in `AIBudgetData`.
- **A new feature is a new case and its `Definition`**, plus its own prompt and reply. Settings, storage, the usage log and the connection check follow; no view code is needed for them.
- **Test that withheld data is in no request**, end to end against the captured request body (`AIContextTests`).
- **Kinds that refer to one another aren't handled yet.** The `ponytail:` note on `AIContext` says what adding transactions, accounts and the rest has to settle there: names the user didn't allow, dependencies and scopes.
- **A feature names its own model and reference cost for each provider**; models are not a setting. Before changing one, compare the candidate with `dev/scripts/ai-eval.sh` (`dev/fixtures/ai-eval/README.md`). A new feature gets its own eval there.

Not lazy about:
- Input validation at trust boundaries, error handling that prevents data loss, security, accessibility, or anything explicitly requested.
- Lazy code without its check is unfinished: every behavior change needs test coverage (Swift Testing `@Test` / `#expect`), as the Testing section states. Do not skip the test because the change is small.

## Testing

- Every behavior change needs test coverage. Unit tests use Swift Testing (`@Test` / `#expect`); UI tests (`ActualiUITests/`) use XCTest.
- `ActualiTests/` mirrors the app source tree: put a test in the folder matching where the primary type under test lives (e.g. tests for `Services/Sync/*` go in `ActualiTests/Services/Sync/`). Exceptions: `BudgetStore` tests get their own `Services/BudgetStore/`, and notification tests live in `Services/Notifications/` even though those sources sit loose in `Services/`.
- Run the unit test suite locally before opening a PR. CI runs it on every PR that touches `Actuali/**` and the check is required.
- The sync fixture tests (`SyncEngineFixtureTests.swift` and friends) verify CRDT behavior against fixtures derived from upstream Actual Budget. They must keep passing — never regenerate fixtures or loosen assertions to make a failure go away; a failure there usually means the change breaks sync compatibility.
- Never weaken, skip, or delete an existing test to get a green build. If a test genuinely no longer describes desired behavior, say so explicitly in the PR.
- Test behavior through the public surface (e.g. `BudgetStore` / `BudgetDatabase` APIs) rather than reaching into internals.

## Pull Requests

- One concern per PR; keep diffs focused and reviewable.
- Brief, casual PR titles and descriptions — say what changed and why, skip boilerplate sections.
- Build and tests must pass before opening the PR, and say in the PR what you ran.
- **Never bump version or build numbers** (`CURRENT_PROJECT_VERSION`, `MARKETING_VERSION`) — releases handle both.

## Local Overrides

Machine- or person-specific instructions belong in `CLAUDE.local.md` (gitignored), not in this file.
