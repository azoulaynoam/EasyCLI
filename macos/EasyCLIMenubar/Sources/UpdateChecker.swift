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

    static func easycliBinary() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let local = home.appendingPathComponent(".local/bin/easycli").path
        if FileManager.default.isExecutableFile(atPath: local) {
            return local
        }
        return "/usr/local/bin/easycli"
    }

    static func check() async -> UpdateStatus? {
        await runJSON(arguments: ["update-check", "--json"])
    }

    static func startDetachedUpdate() -> Bool {
        let bin = easycliBinary()
        guard FileManager.default.isExecutableFile(atPath: bin) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["update", "--detach"]
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        proc.environment = env
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            return true
        } catch {
            return false
        }
    }

    private static func runJSON(arguments: [String]) async -> UpdateStatus? {
        let bin = easycliBinary()
        guard FileManager.default.isExecutableFile(atPath: bin) else { return nil }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                env["PATH"] = "\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
                proc.environment = env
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