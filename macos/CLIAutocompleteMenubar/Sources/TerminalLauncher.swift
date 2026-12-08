import AppKit

enum TerminalLauncher {
    /// Opens a new window in iTerm (if installed) or Terminal.app.
    static func openNewWindow() {
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") != nil {
            runAppleScript(
                """
                tell application "iTerm"
                    activate
                    create window with default profile
                end tell
                """
            )
            return
        }
        runAppleScript(
            """
            tell application "Terminal"
                activate
                do script ""
            end tell
            """
        )
    }

    private static func runAppleScript(_ source: String) {
        guard let script = NSAppleScript(source: source) else { return }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if error != nil,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        {
            let config = NSWorkspace.OpenConfiguration()
            config.promptsUserIfNeeded = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }
}