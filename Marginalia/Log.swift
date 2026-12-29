import Foundation

enum Log {
    static let url: URL = {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Marginalia.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }()

    private static let queue = DispatchQueue(label: "marginalia.log")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func trimIfLarge(maxBytes: Int = 512_000, keepBytes: Int = 200_000) {
        queue.async {
            guard let data = try? Data(contentsOf: url), data.count > maxBytes else { return }
            var tail = data.suffix(keepBytes)
            if let newline = tail.firstIndex(of: 0x0A) { tail = tail[(newline + 1)...] }
            try? Data(tail).write(to: url)
        }
    }

    static func write(_ message: String) {
        let line = formatter.string(from: Date()) + "  " + message + "\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
