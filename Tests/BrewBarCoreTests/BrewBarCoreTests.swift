import XCTest
@testable import BrewBarCore

private final class MockBrewExecutor: BrewCommandExecuting, @unchecked Sendable {
    struct RecordedCall: Equatable {
        let arguments: [String]
        let allowAdminPrompt: Bool

        init(arguments: [String], allowAdminPrompt: Bool = false) {
            self.arguments = arguments
            self.allowAdminPrompt = allowAdminPrompt
        }
    }

    var brewPath: String? = "/opt/homebrew/bin/brew"
    private let lock = NSLock()
    private var responses: [String: BrewCommandResult] = [:]
    private(set) var recordedCalls: [RecordedCall] = []

    func setResponse(forPrefix prefix: String, result: BrewCommandResult) {
        lock.lock()
        responses[prefix] = result
        lock.unlock()
    }

    func run(arguments: [String], onOutput: (@Sendable (String) -> Void)?) async throws -> BrewCommandResult {
        try await run(arguments: arguments, allowAdminPrompt: false, onOutput: onOutput)
    }

    func run(
        arguments: [String],
        allowAdminPrompt: Bool,
        onOutput: (@Sendable (String) -> Void)?
    ) async throws -> BrewCommandResult {
        guard brewPath != nil else {
            throw BrewExecutionError.brewNotFound
        }
        let joined = arguments.joined(separator: " ")
        let matched: BrewCommandResult = lock.withLock {
            recordedCalls.append(RecordedCall(arguments: arguments, allowAdminPrompt: allowAdminPrompt))
            return responses
                .sorted { $0.key.count > $1.key.count }
                .first { joined.hasPrefix($0.key) }?
                .value ?? BrewCommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        if !matched.stdout.isEmpty {
            onOutput?(matched.stdout)
        }
        if !matched.stderr.isEmpty {
            onOutput?(matched.stderr)
        }
        return matched
    }
}

final class BrewBarCoreTests: XCTestCase {
    func testParseOutdatedJsonV2() throws {
        let json = """
        {
          "formulae": [
            {
              "name": "wget",
              "installed_versions": ["1.24.5"],
              "current_version": "1.25.0",
              "pinned": false
            },
            {
              "name": "node",
              "installed_versions": ["20.0.0"],
              "current_version": "22.1.0",
              "pinned": true
            }
          ],
          "casks": [
            {
              "name": "firefox",
              "installed_versions": ["130.0"],
              "current_version": "131.0"
            }
          ]
        }
        """

        let all = try BrewOutdatedParser.parse(jsonString: json, includeCasks: true)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all[0].name, "node")
        XCTAssertTrue(all[0].pinned)
        XCTAssertEqual(all[0].kind, .formula)
        XCTAssertEqual(all[1].name, "wget")
        XCTAssertFalse(all[1].pinned)
        XCTAssertEqual(all[2].name, "firefox")
        XCTAssertEqual(all[2].kind, .cask)

        let formulaeOnly = try BrewOutdatedParser.parse(jsonString: json, includeCasks: false)
        XCTAssertEqual(formulaeOnly.count, 2)
        XCTAssertTrue(formulaeOnly.allSatisfy { $0.kind == .formula })
    }

    func testCommandBuilderArguments() {
        XCTAssertEqual(
            BrewCommandBuilder.outdatedArguments(includeCasks: true, greedyCasks: false),
            ["outdated", "--json=v2"]
        )
        XCTAssertEqual(
            BrewCommandBuilder.outdatedArguments(includeCasks: true, greedyCasks: true),
            ["outdated", "--json=v2", "--greedy"]
        )
        XCTAssertEqual(
            BrewCommandBuilder.outdatedArguments(includeCasks: false, greedyCasks: true),
            ["outdated", "--json=v2", "--formula"]
        )

        let cask = BrewOutdatedPackage(
            name: "vlc",
            installedVersions: ["3.0.20"],
            currentVersion: "3.0.21",
            kind: .cask
        )
        XCTAssertEqual(
            BrewCommandBuilder.upgradeArguments(for: cask, greedyCasks: true),
            ["upgrade", "--cask", "--greedy", "vlc"]
        )
    }

    func testPreferencesPersistence() {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        XCTAssertFalse(prefs.autoUpgrade)
        XCTAssertTrue(prefs.includeCasks)
        XCTAssertFalse(prefs.greedyCasks)
        XCTAssertTrue(prefs.cleanupAfterUpgrade)
        XCTAssertTrue(prefs.notificationsEnabled)
        XCTAssertEqual(prefs.checkInterval, .hours6)

        prefs.autoUpgrade = true
        prefs.greedyCasks = true
        prefs.cleanupAfterUpgrade = false
        prefs.checkInterval = .hours1

        let reloaded = BrewPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.autoUpgrade)
        XCTAssertTrue(reloaded.greedyCasks)
        XCTAssertFalse(reloaded.cleanupAfterUpgrade)
        XCTAssertEqual(reloaded.checkInterval, .hours1)
    }

    @MainActor
    func testCheckNowNotifyOnlyAndManualUpgradeAll() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        prefs.autoUpgrade = false
        prefs.cleanupAfterUpgrade = true

        let outdatedPayload = """
        {
          "formulae": [
            {"name": "ripgrep", "installed_versions": ["14.0.0"], "current_version": "14.1.0", "pinned": false}
          ],
          "casks": [
            {"name": "iterm2", "installed_versions": ["3.5.0"], "current_version": "3.5.1"}
          ]
        }
        """

        let executor = MockBrewExecutor()
        executor.setResponse(forPrefix: "outdated", result: BrewCommandResult(exitCode: 0, stdout: outdatedPayload, stderr: ""))

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        var notifications: [(String, String)] = []
        controller.onNotify = { title, body in
            notifications.append((title, body))
        }

        await controller.checkNow(triggeredAutomatically: true)
        XCTAssertEqual(controller.outdatedPackages.count, 2)
        XCTAssertEqual(controller.actionablePackages.count, 2)
        XCTAssertEqual(notifications.count, 1)
        XCTAssertEqual(notifications[0].0, "Homebrew Updates Available")
        XCTAssertFalse(executor.recordedCalls.contains { $0.arguments.first == "upgrade" })

        executor.setResponse(forPrefix: "outdated", result: BrewCommandResult(exitCode: 0, stdout: "{\"formulae\":[],\"casks\":[]}", stderr: ""))
        await controller.upgradeAll()

        XCTAssertTrue(executor.recordedCalls.contains { $0.arguments == ["upgrade", "--formula", "ripgrep"] })
        XCTAssertTrue(executor.recordedCalls.contains { $0.arguments == ["upgrade", "--cask", "iterm2"] })
        XCTAssertTrue(executor.recordedCalls.contains { $0.arguments == ["cleanup"] })
        XCTAssertTrue(controller.outdatedPackages.isEmpty)
        XCTAssertNotNil(controller.lastUpgradedAt)
    }

    @MainActor
    func testAutomaticCheckTriggersAutoUpgradeWhenEnabled() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        prefs.autoUpgrade = true
        prefs.cleanupAfterUpgrade = false

        let executor = MockBrewExecutor()
        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(
                exitCode: 0,
                stdout: "{\"formulae\":[{\"name\":\"jq\",\"installed_versions\":[\"1.7\"],\"current_version\":\"1.7.1\",\"pinned\":false}],\"casks\":[]}",
                stderr: ""
            )
        )

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        await controller.checkNow(triggeredAutomatically: true)

        XCTAssertTrue(executor.recordedCalls.contains { $0.arguments == ["upgrade", "--formula", "jq"] })
        XCTAssertFalse(executor.recordedCalls.contains { $0.arguments == ["cleanup"] })
    }

    @MainActor
    func testPartialUpdateWarningStillLoadsOutdatedAndHandlesFatalError() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        let executor = MockBrewExecutor()
        executor.setResponse(
            forPrefix: "update",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "Fetching tap failed")
        )
        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(
                exitCode: 0,
                stdout: "{\"formulae\":[{\"name\":\"jq\",\"installed_versions\":[\"1.7\"],\"current_version\":\"1.7.1\",\"pinned\":false}],\"casks\":[]}",
                stderr: ""
            )
        )

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        await controller.checkNow()

        XCTAssertFalse(controller.isBusy)
        XCTAssertNotNil(controller.lastError)
        XCTAssertEqual(controller.outdatedPackages.map(\.name), ["jq"])
        XCTAssertTrue(controller.logEntries.contains { $0.contains("WARNING:") })

        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "outdated check failed")
        )
        await controller.checkNow()

        XCTAssertFalse(controller.isBusy)
        XCTAssertNotNil(controller.lastError)
        XCTAssertTrue(controller.logEntries.contains { $0.contains("ERROR:") })
    }

    @MainActor
    func testManualCaskUpgradeAllowsAdminPromptAndBatchFallback() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        XCTAssertTrue(prefs.promptForAdmin)
        prefs.cleanupAfterUpgrade = false

        let outdatedPayload = """
        {
          "formulae": [],
          "casks": [
            {"name": "gstreamer-runtime", "installed_versions": ["1.28.8"], "current_version": "1.28.9"},
            {"name": "vlc", "installed_versions": ["3.0.23"], "current_version": "3.0.24"}
          ]
        }
        """

        let executor = MockBrewExecutor()
        executor.setResponse(forPrefix: "outdated", result: BrewCommandResult(exitCode: 0, stdout: outdatedPayload, stderr: ""))
        executor.setResponse(
            forPrefix: "upgrade --cask gstreamer-runtime vlc",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required to read the password")
        )
        executor.setResponse(
            forPrefix: "upgrade --cask gstreamer-runtime",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required to read the password")
        )
        executor.setResponse(
            forPrefix: "upgrade --cask vlc",
            result: BrewCommandResult(exitCode: 0, stdout: "Upgraded vlc", stderr: "")
        )

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        await controller.checkNow(triggeredAutomatically: false)
        await controller.upgradeAll(triggeredAutomatically: false)

        // Manual upgrade enables admin prompt for cask commands and retries individually
        XCTAssertTrue(executor.recordedCalls.contains {
            $0.arguments == ["upgrade", "--cask", "vlc"] && $0.allowAdminPrompt
        })
        XCTAssertTrue(executor.recordedCalls.contains {
            $0.arguments == ["upgrade", "--cask", "gstreamer-runtime"] && $0.allowAdminPrompt
        })
        XCTAssertNotNil(controller.lastError)
        XCTAssertTrue(controller.lastError?.contains("gstreamer-runtime") == true)
    }

    @MainActor
    func testAutoUpgradeDoesNotTriggerAdminPasswordPrompt() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        prefs.autoUpgrade = true
        prefs.promptForAdmin = true
        prefs.cleanupAfterUpgrade = false

        let executor = MockBrewExecutor()
        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(
                exitCode: 0,
                stdout: "{\"formulae\":[],\"casks\":[{\"name\":\"gstreamer-runtime\",\"installed_versions\":[\"1.28.8\"],\"current_version\":\"1.28.9\"}]}",
                stderr: ""
            )
        )
        executor.setResponse(
            forPrefix: "upgrade --cask gstreamer-runtime",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required to read the password")
        )

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        await controller.checkNow(triggeredAutomatically: true)

        XCTAssertTrue(executor.recordedCalls.contains {
            $0.arguments == ["upgrade", "--cask", "gstreamer-runtime"] && !$0.allowAdminPrompt
        })
        XCTAssertTrue(controller.lastError?.contains("requires administrator password") == true)
    }

    func testAskpassHelperCreatesExecutableScript() {
        let path = BrewAskpassHelper.ensureAskpassScript()
        XCTAssertNotNil(path)
        if let path {
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
        }
    }

    @MainActor
    func testCleanupPermissionWarningDoesNotFailSuccessfulUpgrade() async {
        let suiteName = "BrewBarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = BrewPreferences(defaults: defaults)
        prefs.cleanupAfterUpgrade = true

        let executor = MockBrewExecutor()
        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(
                exitCode: 0,
                stdout: "{\"formulae\":[{\"name\":\"jq\",\"installed_versions\":[\"1.7\"],\"current_version\":\"1.7.1\",\"pinned\":false}],\"casks\":[]}",
                stderr: ""
            )
        )
        executor.setResponse(
            forPrefix: "cleanup",
            result: BrewCommandResult(exitCode: 1, stdout: "", stderr: "Error: Could not cleanup old kegs!")
        )

        let controller = BrewUpdaterController(executor: executor, preferences: prefs)
        await controller.checkNow(triggeredAutomatically: false)

        executor.setResponse(
            forPrefix: "outdated",
            result: BrewCommandResult(exitCode: 0, stdout: "{\"formulae\":[],\"casks\":[]}", stderr: "")
        )
        await controller.upgradeAll(triggeredAutomatically: false)

        XCTAssertNil(controller.lastError)
        XCTAssertNotNil(controller.lastUpgradedAt)
        XCTAssertTrue(controller.outdatedPackages.isEmpty)
        XCTAssertTrue(controller.logEntries.contains { $0.contains("WARNING:") && $0.contains("cleanup") })
    }
}
