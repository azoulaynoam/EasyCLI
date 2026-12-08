import AppKit
import SwiftUI

@MainActor
final class AutocompleteController: ObservableObject {
    @Published var isEnabled: Bool
    private var pollTimer: Timer?

    init() {
        isEnabled = EnabledStore.read()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncFromDisk()
            }
        }
    }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        EnabledStore.write(on)
    }

    func toggle() {
        setEnabled(!isEnabled)
    }

    func syncFromDisk() {
        let disk = EnabledStore.read()
        if disk != isEnabled {
            isEnabled = disk
        }
    }
}

@main
struct CLIAutocompleteMenubarApp: App {
    @StateObject private var controller = AutocompleteController()

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("CLI AutoComplete")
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

                Text(
                    controller.isEnabled
                        ? "Suggestions show while you type in zsh."
                        : "Disabled — zsh behaves as usual."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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