import Darwin
import Foundation

struct UpdateStatus: Decodable {
    let localVersion: String
    let remoteVersion: String
    let localCommit: String?
    let remoteCommit: String?
    let updateAvailable: Bool
    let sourceRoot: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case localVersion = "local_version"
        case remoteVersion = "remote_version"
        case localCommit = "local_commit"
        case remoteCommit = "remote_commit"
        case updateAvailable = "update_available"
        case sourceRoot = "source_root"
        case error
    }
}

struct UpdateCheckResult {
    var status: UpdateStatus?
    var installedVersion: String
    var usesHomebrew: Bool
    var homebrewHint: String?
}

enum UpdateChecker {
    static var updateLockURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/easycli/updating")
    }

    /// True while `easycli update --detach` is running.
    static func isUpdateInProgress() -> Bool {
        let path = updateLockURL.path
        guard FileManager.default.fileExists(atPath: path),
              let text = try? String(contentsOf: updateLockURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            try? FileManager.default.removeItem(at: updateLockURL)
            return false
        }
        if kill(pid, 0) == 0 {
            return true
        }
        try? FileManager.default.removeItem(at: updateLockURL)
        return false
    }

    static func easycliBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/easycli",
            "/opt/homebrew/bin/easycli",
            "/usr/local/bin/easycli",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func isHomebrewBinary(_ path: String) -> Bool {
        path.contains("/opt/homebrew/") || path.contains("/homebrew/Cellar/easycli")
    }

    static func supportsInAppUpdate(binary: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = ["update-check", "--json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return false
        }
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    }

    static func check() async -> UpdateCheckResult {
        guard let bin = easycliBinary() else {
            return UpdateCheckResult(
                status: nil,
                installedVersion: "—",
                usesHomebrew: false,
                homebrewHint: "easycli not found on PATH."
            )
        }

        let version = await versionFromDoctor(binary: bin) ?? "—"
        let homebrew = isHomebrewBinary(bin)

        if homebrew && !supportsInAppUpdate(binary: bin) {
            return UpdateCheckResult(
                status: nil,
                installedVersion: version,
                usesHomebrew: true,
                homebrewHint: "Run in Terminal: brew upgrade easycli"
            )
        }

        if let status = await runJSON(binary: bin, arguments: ["update-check", "--json"]) {
            return UpdateCheckResult(
                status: status,
                installedVersion: status.localVersion,
                usesHomebrew: homebrew,
                homebrewHint: homebrew ? "Or: brew upgrade easycli" : nil
            )
        }

        return UpdateCheckResult(
            status: nil,
            installedVersion: version,
            usesHomebrew: homebrew,
            homebrewHint: homebrew
                ? "Run in Terminal: brew upgrade easycli"
                : "Could not check for updates."
        )
    }

    static func brewExecutable() -> String? {
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// `brew upgrade easycli` and re-run `easycli install` for the zsh plugin. Returns an error message on failure.
    static func runHomebrewUpgrade() async -> String? {
        guard let brew = brewExecutable() else {
            return "Homebrew not found."
        }
        let upgradeCode = await runProcess(executable: brew, arguments: ["upgrade", "easycli"])
        if upgradeCode != 0 {
            return "brew upgrade easycli failed (exit \(upgradeCode))."
        }
        guard let bin = easycliBinary() else {
            return "Upgrade finished, but easycli was not found."
        }
        let prefix = await runProcessOutput(executable: brew, arguments: ["--prefix"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "/opt/homebrew"
        let plugin = "\(prefix)/share/easycli/easycli.zsh"
        let installCode = await runProcess(executable: bin, arguments: ["install", "--plugin", plugin])
        if installCode != 0 {
            return "Upgraded, but plugin install failed. Run easycli install in Terminal."
        }
        return nil
    }

    static func startDetachedUpdate() -> Bool {
        guard let bin = easycliBinary(), supportsInAppUpdate(binary: bin) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["update", "--detach"]
        proc.environment = augmentedEnvironment()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            return true
        } catch {
            return false
        }
    }

    private static func augmentedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] =
            "\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return env
    }

    private static func versionFromDoctor(binary: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binary)
                proc.arguments = ["doctor"]
                proc.environment = augmentedEnvironment()
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let text = String(data: data, encoding: .utf8) ?? ""
                for line in text.split(separator: "\n") {
                    if line.contains("version:") {
                        let part = line.split(separator: ":").last?
                            .trimmingCharacters(in: .whitespaces) ?? ""
                        continuation.resume(returning: part.isEmpty ? nil : String(part))
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private static func runProcess(executable: String, arguments: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = augmentedEnvironment()
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: -1)
                    return
                }
                proc.waitUntilExit()
                continuation.resume(returning: proc.terminationStatus)
            }
        }
    }

    private static func runProcessOutput(executable: String, arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = augmentedEnvironment()
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }

    private static func runJSON(binary: String, arguments: [String]) async -> UpdateStatus? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binary)
                proc.arguments = arguments
                proc.environment = augmentedEnvironment()
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                let decoded = try? JSONDecoder().decode(UpdateStatus.self, from: data)
                continuation.resume(returning: decoded)
            }
        }
    }
}