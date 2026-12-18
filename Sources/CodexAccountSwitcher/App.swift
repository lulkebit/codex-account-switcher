import AppKit
import Foundation
import ServiceManagement
import SwitcherCore

@main
struct AccountSwitcherApp {
    @MainActor
    static func main() {
        switch Array(CommandLine.arguments.dropFirst()) {
        case ["--launch-at-login-status"]:
            print(SMAppService.mainApp.status.diagnosticName)
            return
        case ["--enable-launch-at-login"]:
            let item = LaunchAtLogin(service: SMAppService.mainApp)
            do {
                let status = try item.enable()
                print(status.diagnosticName)
                if status == .requiresApproval {
                    fail("Approve Codex Account Switcher in System Settings → General → Login Items.")
                }
            } catch {
                print(item.status.diagnosticName)
                fail(LaunchAtLogin.errorMessage(for: error))
            }
            return
        default:
            break
        }

        let app = NSApplication.shared
        let controller = MenuController(demo: CommandLine.arguments.contains("--demo"))
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let demo: Bool
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let launchAtLogin: LaunchAtLogin?
    private lazy var launchAtLoginItem = actionItem("Launch at Login", #selector(toggleLaunchAtLogin))
    private var switcher: Switcher?
    private var installation: Installation?
    private var home: URL?
    private var accounts: [AccountSummary] = []
    private var busy = false
    private var loginTask: Task<Void, Never>?
    private var usageTask: Task<Void, Never>?
    private var generation = 0
    private var status: String?

    init(demo: Bool) {
        self.demo = demo
        launchAtLogin = demo ? nil : LaunchAtLogin(service: SMAppService.mainApp)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "person.crop.circle.badge.checkmark",
                                   accessibilityDescription: "Codex Account Switcher")
            button.image?.isTemplate = true
            button.toolTip = "Codex Account Switcher"
        }
        statusItem.menu = menu
        menu.delegate = self
        menu.autoenablesItems = false
        if demo {
            accounts = demoAccounts()
            rebuildMenu()
            return
        }
        status = "Checking ChatGPT installation…"
        rebuildMenu()
        Task { await initialize() }
    }

    private func initialize() async {
        do {
            let found = try await Installation.verified()
            let desktop = DesktopAdapter(installation: found)
            let environment = ProcessInfo.processInfo.environment
            let home: URL
            if let value = environment["CODEX_HOME"], !value.isEmpty {
                home = URL(fileURLWithPath: value, isDirectory: true)
            } else {
                home = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".codex", isDirectory: true)
            }
            installation = found
            self.home = home
            switcher = Switcher(
                home: home,
                vault: KeychainVault(service: "local.codex-account-switcher.profiles"),
                client: CodexClient(executable: found.cli),
                desktop: desktop
            )
            status = nil
            await reloadAccounts()
        } catch {
            status = "ChatGPT or its Codex CLI was not found or has an invalid signature."
        }
        rebuildMenu()
    }

    private func reloadAccounts() async {
        guard let switcher else { return }
        do {
            accounts = try await switcher.accounts()
        } catch {
            status = "Could not load accounts. Check the local login and Keychain."
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu, !demo else { return }
        updateLaunchAtLoginItem()
        guard !busy, let home else { return }
        let currentGeneration = generation
        Task { @MainActor in
            let activeID = await Task.detached {
                do {
                    return try AuthStore(home: home).read()?.id
                } catch {
                    return nil as String?
                }
            }.value
            guard !busy, generation == currentGeneration else { return }
            accounts = accounts.map {
                AccountSummary(id: $0.id, email: $0.email, plan: $0.plan,
                               isActive: $0.id == activeID, usage: $0.usage)
            }
            for item in menu.items {
                guard let id = item.representedObject as? String else { continue }
                item.state = id == activeID ? .on : .off
                if let account = accounts.first(where: { $0.id == id }) {
                    item.title = accountTitle(account)
                    let details = usageSubtitle(account.usage)
                    if #available(macOS 14.4, *) { item.subtitle = details }
                    item.toolTip = usageTooltip(account.usage)
                }
            }
        }
    }

    private func startUsage(id: String?, verify: Bool) {
        guard !demo, !busy, let switcher else { return }
        let previous = usageTask
        previous?.cancel()
        status = nil
        usageTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await previous?.value
            do {
                try Task.checkCancellation()
                if verify, let installation { try await installation.recheck() }
                try Task.checkCancellation()
                try await switcher.refreshUsage(id: id)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    status = "Some usage data could not be refreshed. Previous values were kept."
                }
            }
            guard !Task.isCancelled else { return }
            await reloadAccounts()
            guard !Task.isCancelled else { return }
            usageTask = nil
            rebuildMenu()
        }
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        var subtitles: [String] = []
        if let status {
            addDisabled(status, to: menu)
            menu.addItem(.separator())
        }
        if accounts.isEmpty {
            addDisabled("No saved accounts", to: menu)
        }
        for account in accounts {
            let item = actionItem(accountTitle(account), #selector(activateAccount(_:)))
            item.representedObject = account.id
            item.state = account.isActive ? .on : .off
            item.isEnabled = !demo && !busy && switcher != nil
            let details = usageSubtitle(account.usage)
            subtitles.append(details)
            if #available(macOS 14.4, *) {
                item.subtitle = details
            }
            item.toolTip = usageTooltip(account.usage)
            menu.addItem(item)
            if #unavailable(macOS 14.4) {
                addDisabled("    " + details, to: menu)
            }
        }
        menu.addItem(.separator())
        addAction("Save Current Account", #selector(saveCurrent), enabled: canAct)
        if loginTask != nil {
            addAction("Cancel Sign-In", #selector(cancelLogin), enabled: true)
        } else {
            addAction("Add Account…", #selector(addAccount), enabled: canAct)
        }
        addAction("Refresh Usage", #selector(refreshUsage), enabled: canAct && !accounts.isEmpty)
        let saved = NSMenuItem(title: "Saved Accounts", action: nil, keyEquivalent: "")
        let savedMenu = NSMenu()
        savedMenu.autoenablesItems = false
        for account in accounts {
            let item = actionItem("Remove · " + account.email, #selector(removeAccount(_:)))
            item.representedObject = account.id
            item.isEnabled = canAct
            savedMenu.addItem(item)
        }
        if accounts.isEmpty { addDisabled("No accounts", to: savedMenu) }
        saved.submenu = savedMenu
        saved.isEnabled = !demo && !busy && !accounts.isEmpty
        menu.addItem(saved)
        menu.addItem(.separator())
        addDisabled("Switching restarts ChatGPT", to: menu)
        if usageTask != nil { addDisabled("Refreshing usage…", to: menu) }
        if busy { addDisabled("Working…", to: menu) }
        launchAtLoginItem.isEnabled = launchAtLogin != nil
        menu.addItem(launchAtLoginItem)
        addAction("Quit", #selector(quitApp), enabled: !busy)
        let font = NSFont.menuFont(ofSize: 11)
        let widest = subtitles.map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        // Allow room for the checkmark and the menu's native text margins.
        menu.minimumWidth = ceil(widest + 48)
    }

    private var canAct: Bool { !demo && !busy && switcher != nil }

    private func actionItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func addAction(_ title: String, _ action: Selector, enabled: Bool) {
        let item = actionItem(title, action)
        item.isEnabled = enabled
        menu.addItem(item)
    }

    private func addDisabled(_ title: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func accountTitle(_ account: AccountSummary) -> String {
        var title = account.email + (account.plan.map { " · " + $0.capitalized } ?? "")
        if let usage = account.usage { title += " · as of " + dateText(usage.fetchedAt) }
        return title
    }

    private func usageSubtitle(_ usage: UsageSnapshot?) -> String {
        guard let usage else { return "No usage data" }
        let windows = usage.windows.map { window in
            var label = ""
            if let minutes = window.minutes {
                if minutes % 1440 == 0 {
                    label = "\(minutes / 1440)d "
                } else if minutes % 60 == 0 {
                    label = "\(minutes / 60)h "
                } else {
                    label = "\(minutes)m "
                }
            }
            label += "\(window.remainingPercent)% left"
            if let reset = window.resetsAt {
                label += reset <= Date() ? " · reset passed" : " · resets " + dateText(reset)
            }
            return label
        }.joined(separator: "   |   ")
        return windows.isEmpty ? "No windows" : windows
    }

    private func usageTooltip(_ usage: UsageSnapshot?) -> String {
        guard let usage else { return "No usage data" }
        let now = Date()
        return usageSubtitle(usage) + " · as of " + dateText(usage.fetchedAt)
            + usage.windows.compactMap { window in
                window.resetsAt.flatMap { $0 <= now ? " · reset time " + dateText($0) : nil }
            }.joined()
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MMM d, HH:mm"
        return formatter.string(from: date)
    }

    private func demoAccounts() -> [AccountSummary] {
        let now = Date()
        return [
            AccountSummary(id: "demo-a", email: "alex@example.com", plan: "Pro", isActive: true,
                           usage: UsageSnapshot(windows: [
                            UsageWindow(remainingPercent: 72, minutes: 300, resetsAt: now.addingTimeInterval(3600)),
                            UsageWindow(remainingPercent: 86, minutes: 10080, resetsAt: now.addingTimeInterval(86400))
                           ], fetchedAt: now)),
            AccountSummary(id: "demo-b", email: "sam@example.com", plan: "Pro", isActive: false,
                           usage: UsageSnapshot(windows: [
                            UsageWindow(remainingPercent: 38, minutes: 10080, resetsAt: now.addingTimeInterval(86400))
                           ], fetchedAt: now.addingTimeInterval(-1800))),
        ]
    }

    private func perform(_ operation: @escaping @Sendable (Switcher) async throws -> String?,
                         login: Bool = false, refreshActive: Bool = false, verify: Bool = true) {
        guard canAct, let switcher else { return }
        busy = true
        generation += 1
        status = nil
        let previousUsage = usageTask
        previousUsage?.cancel()
        usageTask = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await previousUsage?.value
            var refreshID: String?
            var succeeded = false
            do {
                if verify, let installation { try await installation.recheck() }
                try Task.checkCancellation()
                refreshID = try await operation(switcher)
                succeeded = true
            } catch is CancellationError {
                // A cancelled sign-in leaves the menu ready for another attempt.
            } catch {
                showError(error)
            }
            await reloadAccounts()
            if refreshActive && succeeded { refreshID = accounts.first(where: { $0.isActive })?.id }
            loginTask = nil
            busy = false
            rebuildMenu()
            if let refreshID { startUsage(id: refreshID, verify: false) }
        }
        if login { loginTask = task }
        rebuildMenu()
    }

    @objc private func saveCurrent() {
        perform({ switcher in
            try await switcher.saveCurrent()
            return nil
        }, refreshActive: true)
    }

    @objc private func addAccount() {
        perform({ try await $0.addAccount() }, login: true)
    }

    @objc private func cancelLogin() {
        loginTask?.cancel()
    }

    @objc private func refreshUsage() {
        guard canAct else { return }
        startUsage(id: nil, verify: true)
    }

    @objc private func activateAccount(_ sender: NSMenuItem) {
        guard sender.state != .on, let id = sender.representedObject as? String else { return }
        perform { switcher in
            try await switcher.activate(id: id)
            return id
        }
    }

    @objc private func removeAccount(_ sender: NSMenuItem) {
        guard canAct, let id = sender.representedObject as? String,
              let account = accounts.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove saved account?"
        alert.informativeText = "Saved credentials and usage for \(account.email) will be removed. The current Codex login stays in place."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform({ switcher in
            try await switcher.remove(id: id)
            return nil
        }, verify: false)
    }

    private func updateLaunchAtLoginItem() {
        guard let status = launchAtLogin?.status else { return }
        launchAtLoginItem.title = status == .requiresApproval
            ? "Approve Launch at Login in System Settings…"
            : "Launch at Login"
        launchAtLoginItem.state = status == .enabled ? .on : .off
    }

    @objc private func toggleLaunchAtLogin() {
        guard let launchAtLogin else { return }
        do {
            if try launchAtLogin.toggle() {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            showLaunchAtLoginError(error)
        }
        updateLaunchAtLoginItem()
    }

    private func showLaunchAtLoginError(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not change Launch at Login"
        alert.informativeText = LaunchAtLogin.errorMessage(for: error)
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc private func quitApp() {
        busy = true
        let previousUsage = usageTask
        previousUsage?.cancel()
        Task { @MainActor in
            await previousUsage?.value
            NSApp.terminate(nil)
        }
    }

    private func showError(_ error: any Error) {
        let message: String
        switch error {
        case is KeychainVaultError:
            message = "Keychain could not access the saved account. Check that your login Keychain is unlocked and try again."
        case AuthStoreError.unsupportedCredentialStore:
            message = "Codex is configured to store credentials outside the supported local file. Use the local file credential store before switching."
        case AuthStoreError.unsafeFile, AuthStoreError.unsafeHome:
            message = "The local Codex files or folder have unsafe permissions or links. Check their ownership and permissions before switching."
        case SessionError.unsupportedAuthentication:
            message = "This login uses an unsupported authentication method or contains multiple sessions. Sign in with a single ChatGPT account and try again."
        case SessionError.invalidDocument, SessionError.invalidToken, SessionError.missingIdentity, SessionError.conflictingIdentity:
            message = "The local ChatGPT login could not be read safely. Sign in again with a single account and try again."
        case CodexClientError.timedOut:
            message = "Codex took too long to respond. Check your connection and try again."
        default:
            message = switchMessage(error)
        }
        guard !message.isEmpty else { return }
        showWarning("Operation failed", message: message)
    }

    private func showWarning(_ title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    private func switchMessage(_ error: any Error) -> String {
        switch error as? SwitchError {
        case .noLogin:
            return "There is no local ChatGPT login. Add an account first."
        case .alreadyActive:
            return "This account is already active. Select the other account in the browser to add it."
        case .unknownAccount:
            return "Save the current account before switching, or add an account first."
        case .accountChanged:
            return "The local login changed. Please try again."
        case .quitFailed:
            return "ChatGPT could not be quit safely."
        case .launchFailed:
            return "ChatGPT could not open. The switch was rolled back."
        case .rollbackFailed:
            return "Recovery failed. Check the local login before switching again."
        case .usageUnavailable:
            status = "Some usage data could not be refreshed. Previous values were kept."
            return ""
        case .busy:
            return "Another operation is already running."
        default:
            return "Check the local login, ChatGPT installation and Keychain, then try again."
        }
    }
}
