import Foundation

public enum CheckInterval: String, CaseIterable, Codable, Sendable {
    case manual
    case hours1
    case hours6
    case hours12
    case daily

    public var seconds: TimeInterval? {
        switch self {
        case .manual: return nil
        case .hours1: return 3600
        case .hours6: return 21600
        case .hours12: return 43200
        case .daily: return 86400
        }
    }

    public var title: String {
        switch self {
        case .manual: return "Manual Only"
        case .hours1: return "Every 1 Hour"
        case .hours6: return "Every 6 Hours"
        case .hours12: return "Every 12 Hours"
        case .daily: return "Every 24 Hours"
        }
    }
}

public struct BrewOutdatedPackage: Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case formula
        case cask

        public var label: String {
            switch self {
            case .formula: return "Formula"
            case .cask: return "Cask"
            }
        }
    }

    public let name: String
    public let installedVersions: [String]
    public let currentVersion: String
    public let pinned: Bool
    public let kind: Kind

    public var id: String { "\(kind.rawValue):\(name)" }

    public var installedDisplay: String {
        installedVersions.isEmpty ? "unknown" : installedVersions.joined(separator: ", ")
    }

    public init(
        name: String,
        installedVersions: [String],
        currentVersion: String,
        pinned: Bool = false,
        kind: Kind
    ) {
        self.name = name
        self.installedVersions = installedVersions
        self.currentVersion = currentVersion
        self.pinned = pinned
        self.kind = kind
    }
}

public enum BrewOutdatedParser {
    private struct Payload: Decodable {
        struct FormulaEntry: Decodable {
            let name: String
            let installed_versions: [String]?
            let current_version: String
            let pinned: Bool?
        }

        struct CaskEntry: Decodable {
            let name: String
            let installed_versions: [String]?
            let current_version: String
        }

        let formulae: [FormulaEntry]?
        let casks: [CaskEntry]?
    }

    public static func parse(jsonString: String, includeCasks: Bool = true) throws -> [BrewOutdatedPackage] {
        let trimmed = jsonString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let data = trimmed.data(using: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        var results: [BrewOutdatedPackage] = []

        for item in payload.formulae ?? [] {
            results.append(
                BrewOutdatedPackage(
                    name: item.name,
                    installedVersions: item.installed_versions ?? [],
                    currentVersion: item.current_version,
                    pinned: item.pinned ?? false,
                    kind: .formula
                )
            )
        }

        if includeCasks {
            for item in payload.casks ?? [] {
                results.append(
                    BrewOutdatedPackage(
                        name: item.name,
                        installedVersions: item.installed_versions ?? [],
                        currentVersion: item.current_version,
                        pinned: false,
                        kind: .cask
                    )
                )
            }
        }

        return results.sorted {
            if $0.kind != $1.kind {
                return $0.kind == .formula
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

public enum BrewCommandBuilder {
    public static let candidateBrewPaths = [
        "/opt/homebrew/bin/brew",
        "/usr/local/bin/brew"
    ]

    public static func detectBrewPath(fileManager: FileManager = .default) -> String? {
        for path in candidateBrewPaths where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static func outdatedArguments(includeCasks: Bool, greedyCasks: Bool) -> [String] {
        var args = ["outdated", "--json=v2"]
        if includeCasks && greedyCasks {
            args.append("--greedy")
        } else if !includeCasks {
            args.append("--formula")
        }
        return args
    }

    public static func upgradeArguments(for package: BrewOutdatedPackage, greedyCasks: Bool) -> [String] {
        switch package.kind {
        case .formula:
            return ["upgrade", "--formula", package.name]
        case .cask:
            var args = ["upgrade", "--cask"]
            if greedyCasks {
                args.append("--greedy")
            }
            args.append(package.name)
            return args
        }
    }
}

public final class BrewPreferences: @unchecked Sendable {
    private enum Keys {
        static let autoUpgrade = "BrewBar.autoUpgrade"
        static let includeCasks = "BrewBar.includeCasks"
        static let greedyCasks = "BrewBar.greedyCasks"
        static let cleanupAfterUpgrade = "BrewBar.cleanupAfterUpgrade"
        static let notificationsEnabled = "BrewBar.notificationsEnabled"
        static let promptForAdmin = "BrewBar.promptForAdmin"
        static let checkInterval = "BrewBar.checkInterval"
        static let lastCheckedAt = "BrewBar.lastCheckedAt"
        static let lastUpgradedAt = "BrewBar.lastUpgradedAt"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var autoUpgrade: Bool {
        get { defaults.object(forKey: Keys.autoUpgrade) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.autoUpgrade) }
    }

    public var includeCasks: Bool {
        get { defaults.object(forKey: Keys.includeCasks) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.includeCasks) }
    }

    public var greedyCasks: Bool {
        get { defaults.object(forKey: Keys.greedyCasks) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.greedyCasks) }
    }

    public var cleanupAfterUpgrade: Bool {
        get { defaults.object(forKey: Keys.cleanupAfterUpgrade) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.cleanupAfterUpgrade) }
    }

    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: Keys.notificationsEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.notificationsEnabled) }
    }

    public var promptForAdmin: Bool {
        get { defaults.object(forKey: Keys.promptForAdmin) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.promptForAdmin) }
    }

    public var checkInterval: CheckInterval {
        get {
            guard let raw = defaults.string(forKey: Keys.checkInterval),
                  let parsed = CheckInterval(rawValue: raw) else {
                return .hours6
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.checkInterval)
        }
    }

    public var lastCheckedAt: Date? {
        get { defaults.object(forKey: Keys.lastCheckedAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastCheckedAt) }
    }

    public var lastUpgradedAt: Date? {
        get { defaults.object(forKey: Keys.lastUpgradedAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastUpgradedAt) }
    }
}
