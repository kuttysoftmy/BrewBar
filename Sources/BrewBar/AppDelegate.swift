import AppKit
import BrewBarCore
import ServiceManagement
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller = BrewUpdaterController()
    private lazy var logWindowController = LogWindowController { [weak self] in
        self?.controller.clearLogs()
    }

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let relativeFormatter = RelativeDateTimeFormatter()

    private let statusHeaderItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let lastCheckItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let errorItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    private let checkNowItem = NSMenuItem(title: "Check for Updates Now", action: #selector(checkNow), keyEquivalent: "r")
    private let upgradeAllItem = NSMenuItem(title: "Upgrade All", action: #selector(upgradeAll), keyEquivalent: "u")

    private let packagesHeaderItem = NSMenuItem(title: "Outdated Packages", action: nil, keyEquivalent: "")
    private var dynamicPackageItems: [NSMenuItem] = []

    private let autoUpgradeItem = NSMenuItem(
        title: "Auto-Upgrade on Schedule",
        action: #selector(toggleAutoUpgrade),
        keyEquivalent: ""
    )
    private var intervalItems: [(interval: CheckInterval, item: NSMenuItem)] = []

    private let includeCasksItem = NSMenuItem(title: "Include Casks", action: #selector(toggleIncludeCasks), keyEquivalent: "")
    private let greedyCasksItem = NSMenuItem(
        title: "Include Auto-Updating Casks (--greedy)",
        action: #selector(toggleGreedyCasks),
        keyEquivalent: ""
    )
    private let cleanupAfterItem = NSMenuItem(
        title: "Run brew cleanup After Upgrade",
        action: #selector(toggleCleanupAfterUpgrade),
        keyEquivalent: ""
    )
    private let notificationsItem = NSMenuItem(
        title: "macOS Notifications",
        action: #selector(toggleNotifications),
        keyEquivalent: ""
    )
    private let promptAdminItem = NSMenuItem(
        title: "Prompt for Admin Password (.pkg)",
        action: #selector(togglePromptForAdmin),
        keyEquivalent: ""
    )
    private let runCleanupNowItem = NSMenuItem(
        title: "Run brew cleanup Now",
        action: #selector(runCleanupNow),
        keyEquivalent: ""
    )
    private let runDoctorNowItem = NSMenuItem(
        title: "Run brew doctor Now",
        action: #selector(runDoctorNow),
        keyEquivalent: ""
    )
    private let launchAtLoginItem = NSMenuItem(
        title: "Launch at Login",
        action: #selector(toggleLaunchAtLogin),
        keyEquivalent: ""
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        relativeFormatter.unitsStyle = .abbreviated

        requestNotificationPermissionIfBundled()
        setupStatusItem()
        buildMenu()

        controller.onStateChanged = { [weak self] in
            self?.refreshUI()
        }
        controller.onLogUpdated = { [weak self] in
            self?.refreshLogWindow()
        }
        controller.onNotify = { [weak self] title, body in
            self?.sendNotification(title: title, body: body)
        }

        refreshUI()
        controller.start(runInitialCheck: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu
        statusItem.button?.imagePosition = .imageLeading
    }

    private func buildMenu() {
        menu.autoenablesItems = false
        menu.delegate = self

        statusHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)

        lastCheckItem.isEnabled = false
        menu.addItem(lastCheckItem)

        errorItem.isEnabled = false
        errorItem.isHidden = true
        menu.addItem(errorItem)

        menu.addItem(.separator())

        checkNowItem.target = self
        menu.addItem(checkNowItem)

        upgradeAllItem.target = self
        menu.addItem(upgradeAllItem)

        menu.addItem(.separator())

        packagesHeaderItem.isEnabled = false
        menu.addItem(packagesHeaderItem)

        menu.addItem(.separator())

        autoUpgradeItem.target = self
        menu.addItem(autoUpgradeItem)

        let scheduleRoot = NSMenuItem(title: "Check Schedule", action: nil, keyEquivalent: "")
        let scheduleSubmenu = NSMenu()
        intervalItems = CheckInterval.allCases.map { interval in
            let item = NSMenuItem(title: interval.title, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = interval.rawValue
            scheduleSubmenu.addItem(item)
            return (interval, item)
        }
        scheduleRoot.submenu = scheduleSubmenu
        menu.addItem(scheduleRoot)

        let optionsRoot = NSMenuItem(title: "Options", action: nil, keyEquivalent: "")
        let optionsSubmenu = NSMenu()
        for item in [includeCasksItem, greedyCasksItem, cleanupAfterItem, promptAdminItem, notificationsItem] {
            item.target = self
            optionsSubmenu.addItem(item)
        }
        optionsSubmenu.addItem(.separator())
        runCleanupNowItem.target = self
        optionsSubmenu.addItem(runCleanupNowItem)
        runDoctorNowItem.target = self
        optionsSubmenu.addItem(runDoctorNowItem)
        optionsRoot.submenu = optionsSubmenu
        menu.addItem(optionsRoot)

        menu.addItem(.separator())

        let viewLogItem = NSMenuItem(title: "View Live Update Log…", action: #selector(showLogWindow), keyEquivalent: "l")
        viewLogItem.target = self
        menu.addItem(viewLogItem)

        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit BrewBar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshUI()
    }

    private func refreshUI() {
        updateStatusButton()
        updateMenuItems()
        refreshLogWindow()
    }

    private func refreshLogWindow() {
        logWindowController.update(entries: controller.logEntries, statusText: controller.status.label)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }

        let outdatedCount = controller.actionablePackages.count
        let symbolName: String
        if controller.isBusy {
            symbolName = "arrow.triangle.2.circlepath"
        } else if outdatedCount > 0 {
            symbolName = "shippingbox.fill"
        } else {
            symbolName = "shippingbox"
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "BrewBar") {
            let config = NSImage.SymbolConfiguration(
                pointSize: 13,
                weight: outdatedCount > 0 ? .semibold : .regular
            )
            let configured = image.withSymbolConfiguration(config) ?? image
            configured.isTemplate = true
            button.image = configured
        }

        if controller.isBusy {
            button.title = " …"
        } else if outdatedCount > 0 {
            button.title = " \(outdatedCount)"
        } else {
            button.title = ""
        }

        if controller.brewPath == nil {
            button.toolTip = "BrewBar: Homebrew not found"
        } else if controller.isBusy {
            button.toolTip = "BrewBar: \(controller.status.label)"
        } else if outdatedCount > 0 {
            button.toolTip = "BrewBar: \(outdatedCount) outdated package(s)"
        } else {
            button.toolTip = "BrewBar: All Homebrew packages up to date"
        }
    }

    private func updateMenuItems() {
        let actionable = controller.actionablePackages
        let hasBrew = controller.brewPath != nil

        if !hasBrew {
            statusHeaderItem.title = "Homebrew not found"
        } else if controller.isBusy {
            statusHeaderItem.title = controller.status.label
        } else if actionable.isEmpty {
            statusHeaderItem.title = "Up to date"
        } else {
            statusHeaderItem.title = "\(actionable.count) package(s) ready to upgrade"
        }

        let now = Date()
        if let checked = controller.lastCheckedAt {
            let rel = relativeFormatter.localizedString(for: checked, relativeTo: now)
            lastCheckItem.title = "Last check: \(rel)"
        } else {
            lastCheckItem.title = "Last check: never"
        }

        if let error = controller.lastError, !error.isEmpty {
            errorItem.title = "Error: \(error)"
            errorItem.isHidden = false
        } else {
            errorItem.isHidden = true
        }

        checkNowItem.isEnabled = hasBrew && !controller.isBusy
        upgradeAllItem.title = actionable.isEmpty ? "Upgrade All" : "Upgrade All (\(actionable.count))"
        upgradeAllItem.isEnabled = hasBrew && !controller.isBusy && !actionable.isEmpty

        rebuildPackageItems()

        autoUpgradeItem.state = controller.autoUpgrade ? .on : .off
        for entry in intervalItems {
            entry.item.state = (entry.interval == controller.checkInterval) ? .on : .off
        }

        includeCasksItem.state = controller.includeCasks ? .on : .off
        greedyCasksItem.state = controller.greedyCasks ? .on : .off
        greedyCasksItem.isEnabled = controller.includeCasks
        cleanupAfterItem.state = controller.cleanupAfterUpgrade ? .on : .off
        promptAdminItem.state = controller.promptForAdmin ? .on : .off
        notificationsItem.state = controller.notificationsEnabled ? .on : .off
        runCleanupNowItem.isEnabled = hasBrew && !controller.isBusy
        runDoctorNowItem.isEnabled = hasBrew && !controller.isBusy

        if isRunningFromAppBundle {
            launchAtLoginItem.isEnabled = true
            launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        } else {
            launchAtLoginItem.isEnabled = false
            launchAtLoginItem.state = .off
        }
    }

    private func rebuildPackageItems() {
        for item in dynamicPackageItems {
            menu.removeItem(item)
        }
        dynamicPackageItems.removeAll()

        let headerIndex = menu.index(of: packagesHeaderItem)
        guard headerIndex >= 0 else { return }

        let packages = controller.outdatedPackages
        if packages.isEmpty {
            packagesHeaderItem.title = controller.lastCheckedAt == nil
                ? "Outdated Packages (waiting for check…)"
                : "No outdated packages"
            return
        }

        packagesHeaderItem.title = "Outdated Packages (click to upgrade one):"
        let maxVisible = 15
        let visible = Array(packages.prefix(maxVisible))

        var insertAt = headerIndex + 1
        for pkg in visible {
            let suffix = pkg.pinned ? " [pinned]" : ""
            let title = "  \(pkg.name) (\(pkg.kind.label)): \(pkg.installedDisplay) → \(pkg.currentVersion)\(suffix)"
            let item = NSMenuItem(title: title, action: #selector(upgradeSinglePackage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pkg.id
            item.isEnabled = !controller.isBusy && !pkg.pinned
            menu.insertItem(item, at: insertAt)
            dynamicPackageItems.append(item)
            insertAt += 1
        }

        if packages.count > maxVisible {
            let overflowItem = NSMenuItem(
                title: "  … and \(packages.count - maxVisible) more (use Upgrade All)",
                action: nil,
                keyEquivalent: ""
            )
            overflowItem.isEnabled = false
            menu.insertItem(overflowItem, at: insertAt)
            dynamicPackageItems.append(overflowItem)
        }
    }

    private var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private func requestNotificationPermissionIfBundled() {
        guard isRunningFromAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendNotification(title: String, body: String) {
        guard isRunningFromAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "BrewBar-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    @objc private func checkNow() {
        Task { await controller.checkNow(triggeredAutomatically: false) }
    }

    @objc private func upgradeAll() {
        Task { await controller.upgradeAll(triggeredAutomatically: false) }
    }

    @objc private func upgradeSinglePackage(_ sender: NSMenuItem) {
        guard let pkgID = sender.representedObject as? String,
              let pkg = controller.outdatedPackages.first(where: { $0.id == pkgID }) else {
            return
        }
        Task { await controller.upgradePackage(pkg) }
    }

    @objc private func toggleAutoUpgrade() {
        controller.autoUpgrade.toggle()
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let interval = CheckInterval(rawValue: raw) else {
            return
        }
        controller.checkInterval = interval
    }

    @objc private func toggleIncludeCasks() {
        controller.includeCasks.toggle()
    }

    @objc private func toggleGreedyCasks() {
        controller.greedyCasks.toggle()
    }

    @objc private func toggleCleanupAfterUpgrade() {
        controller.cleanupAfterUpgrade.toggle()
    }

    @objc private func toggleNotifications() {
        controller.notificationsEnabled.toggle()
    }

    @objc private func togglePromptForAdmin() {
        controller.promptForAdmin.toggle()
    }

    @objc private func runCleanupNow() {
        Task { await controller.runCleanup() }
    }

    @objc private func runDoctorNow() {
        refreshLogWindow()
        logWindowController.present()
        Task { await controller.runDoctor() }
    }

    @objc private func showLogWindow() {
        refreshLogWindow()
        logWindowController.present()
    }

    @objc private func toggleLaunchAtLogin() {
        guard isRunningFromAppBundle else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("BrewBar: Launch at Login update failed: %@", error.localizedDescription)
        }
        refreshUI()
    }

    @objc private func quitApp() {
        controller.stop()
        NSApp.terminate(nil)
    }
}
