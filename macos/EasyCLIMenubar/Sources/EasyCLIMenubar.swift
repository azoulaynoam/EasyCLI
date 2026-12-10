import AppKit
import SwiftUI

@MainActor
final class AutocompleteController: ObservableObject {
    @Published var isEnabled: Bool
    @Published var isCaseSensitive: Bool
    @Published var openAtLogin: Bool
    @Published var launchAtLoginError: String?
    @Published var installedVersion: String = "—"
    @Published var remoteVersion: String = ""
    @Published var updateAvailable = false
    @Published var updateChecking = false
    @Published var updateInProgress = false
    @Published var updateMessage: String?
    @Published var usesHomebrewUpdates = false
    private var pollTimer: Timer?

    init() {
        isEnabled = EnabledStore.read()
        isCaseSensitive = CaseSensitiveStore.read()
        openAtLogin = LaunchAtLogin.isEnabled
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncFromDisk()
            }
        }
        syncUpdateProgress()
        Task { await checkForUpdates() }
    }

    func checkForUpdates() async {
        if updateInProgress && UpdateChecker.isUpdateInProgress() {
            return
        }
        updateChecking = true
        if !updateInProgress {
            updateMessage = nil
        }
        defer { updateChecking = false }
        let result = await UpdateChecker.check()
        installedVersion = result.installedVersion
        usesHomebrewUpdates = result.usesHomebrew
        if let status = result.status {
            remoteVersion = status.remoteVersion
            updateAvailable = status.updateAvailable
            if let err = status.error {
                updateMessage = err
            } else {
                updateMessage = result.homebrewHint
            }
        } else {
            remoteVersion = ""
            updateAvailable = false
            updateMessage = result.homebrewHint
        }
    }

    func installUpdate() {
        guard !updateInProgress, !usesHomebrewUpdates else { return }
        updateInProgress = true
        updateMessage = "Updating… The menu bar icon will reappear when finished."
        let ok = UpdateChecker.startDetachedUpdate()
        if !ok {
            updateInProgress = false
            updateMessage = "Could not start update. Try brew upgrade easycli."
        }
    }

    func installHomebrewUpdate() async {
        guard !updateInProgress, usesHomebrewUpdates, updateAvailable else { return }
        updateInProgress = true
        updateMessage = "Running brew upgrade easycli…"
        let err = await UpdateChecker.runHomebrewUpgrade()
        updateInProgress = false
        if let err {
            updateMessage = err
        } else {
            updateMessage = "Updated. Restart zsh or run: source ~/.zshrc"
        }
        await checkForUpdates()
    }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        EnabledStore.write(on)
    }

    func setCaseSensitive(_ on: Bool) {
        isCaseSensitive = on
        CaseSensitiveStore.write(on)
    }

    func setOpenAtLogin(_ on: Bool) {
        launchAtLoginError = nil
        do {
            try LaunchAtLogin.setEnabled(on)
            openAtLogin = LaunchAtLogin.isEnabled
        } catch {
            openAtLogin = LaunchAtLogin.isEnabled
            launchAtLoginError =
                "Could not change login item. Install EasyCLI to Applications and try again."
        }
    }

    func toggle() {
        setEnabled(!isEnabled)
    }

    func syncFromDisk() {
        let diskEnabled = EnabledStore.read()
        if diskEnabled != isEnabled {
            isEnabled = diskEnabled
        }
        let diskCase = CaseSensitiveStore.read()
        if diskCase != isCaseSensitive {
            isCaseSensitive = diskCase
        }
        let login = LaunchAtLogin.isEnabled
        if login != openAtLogin {
            openAtLogin = login
        }
        syncUpdateProgress()
    }

    private func syncUpdateProgress() {
        let running = UpdateChecker.isUpdateInProgress()
        if running {
            if !updateInProgress {
                updateInProgress = true
                updateMessage = "Updating… The menu bar icon will reappear when finished."
            }
            return
        }
        if updateInProgress {
            updateInProgress = false
            updateMessage = nil
            Task { await checkForUpdates() }
        }
    }
}

@main
struct EasyCLIMenubarApp: App {
    @StateObject private var controller = AutocompleteController()

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("EasyCLI")
                        .font(.headline)
                    Spacer()
                    Image(systemName: controller.isEnabled ? "terminal.fill" : "terminal")
                        .foregroundStyle(controller.isEnabled ? .primary : .secondary)
                }

                Toggle(
                    "Terminal autocomplete",
                    isOn: Binding(
                        get: { controller.isEnabled },
                        set: { controller.setEnabled($0) }
                    )
                )
                .toggleStyle(.switch)

                Toggle(
                    "Case-sensitive matching",
                    isOn: Binding(
                        get: { controller.isCaseSensitive },
                        set: { controller.setCaseSensitive($0) }
                    )
                )
                .toggleStyle(.switch)

                Toggle(
                    "Open at login",
                    isOn: Binding(
                        get: { controller.openAtLogin },
                        set: { controller.setOpenAtLogin($0) }
                    )
                )
                .toggleStyle(.switch)

                if let err = controller.launchAtLoginError {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(
                    controller.isEnabled
                        ? "Suggestions show while you type in zsh."
                        : "Disabled — zsh behaves as usual."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Version \(controller.installedVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if controller.updateChecking {
                        Text("Checking for updates…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if controller.updateInProgress {
                        Text("Updating…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if controller.usesHomebrewUpdates && controller.updateAvailable {
                        Text("Update available: \(controller.remoteVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Upgrade with Homebrew") {
                            Task { await controller.installHomebrewUpdate() }
                        }
                        Button("Check for updates") {
                            Task { await controller.checkForUpdates() }
                        }
                    } else if controller.usesHomebrewUpdates {
                        Text("Installed with Homebrew · up to date")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Check for updates") {
                            Task { await controller.checkForUpdates() }
                        }
                    } else if controller.updateAvailable {
                        Text("Update available: \(controller.remoteVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Update from GitHub") {
                            controller.installUpdate()
                        }
                    } else {
                        Text("Up to date")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Check for updates") {
                            Task { await controller.checkForUpdates() }
                        }
                    }
                    if let msg = controller.updateMessage {
                        Text(msg)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                Button("Open Terminal") {
                    TerminalLauncher.openNewWindow()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(14)
            .frame(width: 280)
        } label: {
            Image(systemName: controller.isEnabled ? "terminal.fill" : "terminal")
        }
        .menuBarExtraStyle(.window)
    }
}