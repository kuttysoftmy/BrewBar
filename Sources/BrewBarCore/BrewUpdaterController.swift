import Foundation

@MainActor
public final class BrewUpdaterController {
    public enum Status: Equatable, Sendable {
        case idle
        case checking
        case upgrading(String)
        case cleaning
        case checkingHealth

        public var label: String {
            switch self {
            case .idle:
                return "Idle"
            case .checking:
                return "Checking for updates…"
            case let .upgrading(target):
                return "Upgrading \(target)…"
            case .cleaning:
                return "Running brew cleanup…"
            case .checkingHealth:
                return "Running brew doctor…"
            }
        }
    }

    public private(set) var status: Status = .idle
    public private(set) var outdatedPackages: [BrewOutdatedPackage] = []
    public private(set) var lastCheckedAt: Date?
    public private(set) var lastUpgradedAt: Date?
    public private(set) var lastError: String?
    public private(set) var logEntries: [String] = []

    public var isBusy: Bool { status != .idle }

    public var actionablePackages: [BrewOutdatedPackage] {
        outdatedPackages.filter { !$0.pinned }
    }

    public var autoUpgrade: Bool {
        get { preferences.autoUpgrade }
        set {
            preferences.autoUpgrade = newValue
            onStateChanged?()
        }
    }

    public var includeCasks: Bool {
        get { preferences.includeCasks }
        set {
            preferences.includeCasks = newValue
            onStateChanged?()
        }
    }

    public var greedyCasks: Bool {
        get { preferences.greedyCasks }
        set {
            preferences.greedyCasks = newValue
            onStateChanged?()
        }
    }

    public var cleanupAfterUpgrade: Bool {
        get { preferences.cleanupAfterUpgrade }
        set {
            preferences.cleanupAfterUpgrade = newValue
            onStateChanged?()
        }
    }

    public var notificationsEnabled: Bool {
        get { preferences.notificationsEnabled }
        set {
            preferences.notificationsEnabled = newValue
            onStateChanged?()
        }
    }

    public var promptForAdmin: Bool {
        get { preferences.promptForAdmin }
        set {
            preferences.promptForAdmin = newValue
            onStateChanged?()
        }
    }

    public var checkInterval: CheckInterval {
        get { preferences.checkInterval }
        set {
            preferences.checkInterval = newValue
            rescheduleTimer()
            onStateChanged?()
        }
    }

    public var brewPath: String? { executor.brewPath }

    public var onStateChanged: (() -> Void)?
    public var onLogUpdated: (() -> Void)?
    public var onNotify: ((_ title: String, _ body: String) -> Void)?

    private let executor: BrewCommandExecuting
    private let preferences: BrewPreferences
    private var timer: Timer?
    private let timestampFormatter: DateFormatter

    public init(
        executor: BrewCommandExecuting = SystemBrewExecutor(),
        preferences: BrewPreferences = BrewPreferences()
    ) {
        self.executor = executor
        self.preferences = preferences
        self.lastCheckedAt = preferences.lastCheckedAt
        self.lastUpgradedAt = preferences.lastUpgradedAt

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        self.timestampFormatter = formatter
    }

    public func start(runInitialCheck: Bool = true) {
        rescheduleTimer()
        if runInitialCheck {
            Task { [weak self] in
                await self?.checkNow(triggeredAutomatically: false)
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func clearLogs() {
        logEntries.removeAll()
        onLogUpdated?()
    }

    public func checkNow(triggeredAutomatically: Bool = false) async {
        guard !isBusy else { return }

        status = .checking
        lastError = nil
        onStateChanged?()

        do {
            let updateResult = try await runBrew(["update"], streamOutput: true)
            let updateWarning: String? = updateResult.succeeded
                ? nil
                : BrewExecutionError.commandFailed(
                    arguments: ["update"],
                    exitCode: updateResult.exitCode,
                    stderr: updateResult.stderr
                ).localizedDescription

            if let updateWarning {
                appendLog("WARNING: \(updateWarning) (continuing outdated check)")
            }

            try await refreshOutdatedList()
            lastError = updateWarning

            let now = Date()
            lastCheckedAt = now
            preferences.lastCheckedAt = now

            let actionable = actionablePackages
            if actionable.isEmpty {
                appendLog("All Homebrew packages are up to date.")
                status = .idle
                onStateChanged?()
                return
            }

            appendLog("Found \(actionable.count) outdated package(s): \(actionable.map(\.name).joined(separator: ", "))")

            if triggeredAutomatically && preferences.autoUpgrade {
                await performUpgradeAll(packages: actionable, triggeredAutomatically: true)
                return
            }

            status = .idle
            onStateChanged?()

            if triggeredAutomatically && preferences.notificationsEnabled {
                let preview = actionable.prefix(4).map(\.name).joined(separator: ", ")
                let suffix = actionable.count > 4 ? " +\(actionable.count - 4) more" : ""
                onNotify?(
                    "Homebrew Updates Available",
                    "\(actionable.count) outdated package(s): \(preview)\(suffix)"
                )
            }
        } catch {
            handleError(error)
        }
    }

    public func upgradeAll(triggeredAutomatically: Bool = false) async {
        guard !isBusy else { return }
        let targets = actionablePackages
        guard !targets.isEmpty else { return }

        lastError = nil
        await performUpgradeAll(packages: targets, triggeredAutomatically: triggeredAutomatically)
    }

    public func upgradePackage(_ package: BrewOutdatedPackage) async {
        guard !isBusy, !package.pinned else { return }

        lastError = nil
        status = .upgrading(package.name)
        onStateChanged?()

        do {
            let args = BrewCommandBuilder.upgradeArguments(
                for: package,
                greedyCasks: preferences.greedyCasks
            )
            let allowPrompt = package.kind == .cask && preferences.promptForAdmin
            try await runBrewChecked(args, streamOutput: true, allowAdminPrompt: allowPrompt)

            if preferences.cleanupAfterUpgrade {
                status = .cleaning
                onStateChanged?()
                await runOptionalCleanup()
            }

            try await refreshOutdatedList()

            let now = Date()
            lastUpgradedAt = now
            preferences.lastUpgradedAt = now
            status = .idle
            onStateChanged?()

            if preferences.notificationsEnabled {
                onNotify?("Homebrew Updated", "Upgraded \(package.name) to \(package.currentVersion).")
            }
        } catch {
            handleError(error)
        }
    }

    public func runCleanup() async {
        guard !isBusy else { return }

        lastError = nil
        status = .cleaning
        onStateChanged?()

        do {
            try await runBrewChecked(["cleanup"], streamOutput: true)
            status = .idle
            onStateChanged?()
        } catch {
            handleError(error)
        }
    }

    public func runDoctor() async {
        guard !isBusy else { return }

        lastError = nil
        status = .checkingHealth
        onStateChanged?()

        do {
            let result = try await runBrew(["doctor"], streamOutput: true, allowAdminPrompt: false)
            if result.succeeded {
                appendLog("brew doctor: Your system is ready to brew.")
            } else {
                appendLog("brew doctor finished with warnings (exit code \(result.exitCode)).")
            }
            status = .idle
            onStateChanged?()
        } catch {
            handleError(error)
        }
    }

    private func performUpgradeAll(packages: [BrewOutdatedPackage], triggeredAutomatically: Bool) async {
        let formulae = packages.filter { $0.kind == .formula }.map(\.name)
        let casks = packages.filter { $0.kind == .cask }.map(\.name)
        let allowPrompt = !triggeredAutomatically && preferences.promptForAdmin
        var failedCasks: [(name: String, reason: String)] = []

        do {
            if !formulae.isEmpty {
                status = .upgrading(formulae.count == 1 ? formulae[0] : "\(formulae.count) formulae")
                onStateChanged?()
                try await runBrewChecked(["upgrade", "--formula"] + formulae, streamOutput: true)
            }

            if !casks.isEmpty {
                status = .upgrading(casks.count == 1 ? casks[0] : "\(casks.count) casks")
                onStateChanged?()
                var baseArgs = ["upgrade", "--cask"]
                if preferences.greedyCasks {
                    baseArgs.append("--greedy")
                }

                do {
                    try await runBrewChecked(baseArgs + casks, streamOutput: true, allowAdminPrompt: allowPrompt)
                } catch {
                    if casks.count == 1 {
                        failedCasks.append((casks[0], friendlyUpgradeFailure(for: casks[0], error: error, prompted: allowPrompt)))
                    } else {
                        appendLog("Batch cask upgrade encountered an issue; retrying casks individually…")
                        for cask in casks {
                            status = .upgrading(cask)
                            onStateChanged?()
                            do {
                                try await runBrewChecked(baseArgs + [cask], streamOutput: true, allowAdminPrompt: allowPrompt)
                            } catch let caskError {
                                let msg = friendlyUpgradeFailure(for: cask, error: caskError, prompted: allowPrompt)
                                failedCasks.append((cask, msg))
                                appendLog("SKIPPED \(cask): \(msg)")
                            }
                        }
                    }
                }
            }

            if preferences.cleanupAfterUpgrade {
                status = .cleaning
                onStateChanged?()
                await runOptionalCleanup()
            }

            try await refreshOutdatedList()

            let now = Date()
            lastUpgradedAt = now
            preferences.lastUpgradedAt = now
            status = .idle

            if !failedCasks.isEmpty {
                let summary = failedCasks.map { "\($0.name): \($0.reason)" }.joined(separator: "; ")
                lastError = summary
                onStateChanged?()
                if preferences.notificationsEnabled {
                    onNotify?("BrewBar Partial Upgrade", summary)
                }
                return
            }

            onStateChanged?()

            if preferences.notificationsEnabled {
                let prefix = triggeredAutomatically ? "Auto-updated" : "Upgraded"
                onNotify?("Homebrew Updated", "\(prefix) \(packages.count) package(s).")
            }
        } catch {
            handleError(error)
        }
    }

    private func friendlyUpgradeFailure(for name: String, error: Error, prompted: Bool) -> String {
        let desc = error.localizedDescription.lowercased()
        if desc.contains("terminal is required") || desc.contains("no askpass") || desc.contains("password") {
            return prompted
                ? "administrator authentication cancelled or failed"
                : "requires administrator password (click \(name) in BrewBar to authenticate)"
        }
        return error.localizedDescription
    }

    private func runOptionalCleanup() async {
        do {
            let result = try await runBrew(["cleanup"], streamOutput: true)
            if !result.succeeded {
                let err = BrewExecutionError.commandFailed(
                    arguments: ["cleanup"],
                    exitCode: result.exitCode,
                    stderr: result.stderr
                ).localizedDescription
                appendLog("WARNING: \(err) (upgrade itself succeeded)")
            }
        } catch {
            appendLog("WARNING: brew cleanup skipped: \(error.localizedDescription)")
        }
    }

    private func refreshOutdatedList() async throws {
        let args = BrewCommandBuilder.outdatedArguments(
            includeCasks: preferences.includeCasks,
            greedyCasks: preferences.greedyCasks
        )
        let result = try await runBrewChecked(args, streamOutput: false)
        outdatedPackages = try BrewOutdatedParser.parse(
            jsonString: result.stdout,
            includeCasks: preferences.includeCasks
        )
    }

    @discardableResult
    private func runBrew(
        _ arguments: [String],
        streamOutput: Bool,
        allowAdminPrompt: Bool = false
    ) async throws -> BrewCommandResult {
        appendLog("$ brew \(arguments.joined(separator: " "))")
        let handler: (@Sendable (String) -> Void)?
        if streamOutput {
            handler = { @Sendable [weak self] line in
                Task { @MainActor in
                    self?.appendLog(line)
                }
            }
        } else {
            handler = nil
        }

        return try await executor.run(arguments: arguments, allowAdminPrompt: allowAdminPrompt, onOutput: handler)
    }

    @discardableResult
    private func runBrewChecked(
        _ arguments: [String],
        streamOutput: Bool,
        allowAdminPrompt: Bool = false
    ) async throws -> BrewCommandResult {
        let result = try await runBrew(arguments, streamOutput: streamOutput, allowAdminPrompt: allowAdminPrompt)
        if !result.succeeded {
            if !streamOutput && !result.stderr.isEmpty {
                appendLog(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            throw BrewExecutionError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
        return result
    }

    private func rescheduleTimer() {
        timer?.invalidate()
        timer = nil

        guard let interval = preferences.checkInterval.seconds else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.checkNow(triggeredAutomatically: true)
            }
        }
    }

    private func handleError(_ error: Error) {
        let message = error.localizedDescription
        lastError = message
        appendLog("ERROR: \(message)")
        status = .idle
        onStateChanged?()

        if preferences.notificationsEnabled {
            onNotify?("BrewBar Error", message)
        }
    }

    private func appendLog(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        let stamp = timestampFormatter.string(from: Date())
        logEntries.append("[\(stamp)] \(trimmed)")
        if logEntries.count > 2000 {
            logEntries.removeFirst(logEntries.count - 2000)
        }
        onLogUpdated?()
    }
}
