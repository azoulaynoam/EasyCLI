import Foundation

enum EnabledStore {
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state/cli-autocomplete/enabled")
    }

    /// Default: enabled when the file does not exist.
    static func read() -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return true
        }
        guard let data = try? Data(contentsOf: fileURL),
              let text = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines)
        else {
            return true
        }
        if text == "0" || text.lowercased() == "false" {
            return false
        }
        return true
    }

    static func write(_ enabled: Bool) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = enabled ? Data("1\n".utf8) : Data("0\n".utf8)
        try? payload.write(to: fileURL, options: .atomic)
    }
}