import Foundation
@testable import Actuali

/// What the live evals of the AI features share: which provider and model to
/// run, where the cases are, and the report. A feature's eval adds its cases'
/// format and its scoring. See `dev/fixtures/ai-eval/README.md`.
enum AIEval {
    static let environment = ProcessInfo.processInfo.environment

    /// A provider and a model to put through a feature's cases.
    struct Config: Equatable {
        let provider: LLMProvider
        let model: String

        init(provider: LLMProvider, model: String) {
            self.provider = provider
            self.model = model
        }

        /// From `provider:model`, as in `anthropic:claude-opus-5-5`. The
        /// model may itself hold colons and slashes.
        init?(_ text: String) {
            let parts = text.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[1].isEmpty,
                  let provider = LLMProvider.allCases.first(where: { $0.rawValue.lowercased() == parts[0].lowercased() }), !provider.isOnDevice || ["system", "ocr"].contains(parts[1]) else { return nil }
            self.init(provider: provider, model: parts[1])
        }
    }

    /// One reading of one case, scored.
    struct Reading {
        let config: Config
        let caseName: String
        /// What was wrong, in words. Empty for a pass.
        let problems: [String]
        let seconds: Double
        /// Nil when the provider reports no cost and the model's price isn't known.
        let costUSD: Double?
    }

    static func key(for provider: LLMProvider, in environment: [String: String] = environment) -> String? {
        let key = environment["AI_EVAL_\(provider.rawValue.uppercased())_KEY"] ?? ""
        return key.isEmpty ? nil : key
    }

    /// The configs to run: those named in `AI_EVAL_CONFIGS`, separated by
    /// commas, or else the model the feature ships with for every provider
    /// that has a key. Empty when no key is given, which skips the eval.
    static func configs(for feature: AIFeature, in environment: [String: String] = environment) -> [Config] {
        let named = (environment["AI_EVAL_CONFIGS"] ?? "").split(separator: ",").compactMap { Config(String($0)) }
        if let raw = environment["AI_EVAL_CONFIGS"], !raw.isEmpty {
            return named.contains { $0.provider.isOnDevice || key(for: $0.provider, in: environment) != nil } ? named : []
        }
        return LLMProvider.allCases.filter { !$0.isOnDevice && key(for: $0, in: environment) != nil }
            .map { Config(provider: $0, model: feature.model(for: $0)) }
    }

    /// How many times each case is read: a model can be right once and wrong
    /// the next time.
    static var runs: Int {
        environment["AI_EVAL_RUNS"].flatMap(Int.init) ?? 3
    }

    /// `dev/fixtures/ai-eval`, found from this file: tests run in the
    /// simulator, which reads the Mac's disk.
    static var fixtures: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            root.deleteLastPathComponent()
        }
        return root.appending(path: "dev/fixtures/ai-eval")
    }

    /// A feature's cases: every folder under its own that holds a
    /// `case.json`, the private `local` ones included.
    static func caseFolders(for feature: AIFeature) -> [URL] {
        let files = FileManager.default.enumerator(
            at: fixtures.appending(path: feature.rawValue), includingPropertiesForKeys: nil
        )?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.lastPathComponent == "case.json" }
            .map { $0.deletingLastPathComponent() }
            .sorted { $0.path < $1.path }
    }

    /// The readings as a Markdown report: a row per model and case, a total
    /// per model, then what went wrong in each failed reading.
    static func report(for feature: AIFeature, readings: [Reading]) -> String {
        var lines = [
            "# AI eval: \(feature.rawValue)",
            "",
            "| Provider | Model | Case | Passed | Avg time | Avg cost |",
            "|---|---|---|---|---|---|",
        ]
        var configs: [Config] = []
        for reading in readings where !configs.contains(reading.config) {
            configs.append(reading.config)
        }
        func row(_ config: Config, _ name: String, _ rows: [Reading], total: Bool) -> String {
            let passed = rows.count { $0.problems.isEmpty }
            let share = rows.isEmpty ? 0 : Int((Double(passed) / Double(rows.count) * 100).rounded())
            let seconds = rows.map(\.seconds).reduce(0, +) / Double(max(rows.count, 1))
            let costs = rows.compactMap(\.costUSD)
            let cost = costs.count == rows.count && !rows.isEmpty
                ? String(format: "$%.4f", costs.reduce(0, +) / Double(costs.count)) : "n/a"
            let result = total ? "**\(passed)/\(rows.count) (\(share)%)**" : "\(passed)/\(rows.count)"
            return "| \(config.provider.displayName) | \(config.model) | \(name) | \(result) | \(String(format: "%.1f s", seconds)) | \(cost) |"
        }
        for config in configs {
            let own = readings.filter { $0.config == config }
            var names: [String] = []
            for reading in own where !names.contains(reading.caseName) {
                names.append(reading.caseName)
            }
            for name in names {
                lines.append(row(config, name, own.filter { $0.caseName == name }, total: false))
            }
            lines.append(row(config, "**All cases**", own, total: true))
        }
        let failures = readings.filter { !$0.problems.isEmpty }
        if !failures.isEmpty {
            lines += ["", "## Failures", ""]
            lines += failures.map {
                "- \($0.config.provider.displayName) \($0.config.model), \($0.caseName): \($0.problems.joined(separator: "; "))"
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Saves the report next to the cases, as `reports/<feature>.md`.
    static func write(_ report: String, for feature: AIFeature) throws {
        let folder = fixtures.appending(path: "reports")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(report.utf8).write(to: folder.appending(path: "\(feature.rawValue).md"))
    }
}
