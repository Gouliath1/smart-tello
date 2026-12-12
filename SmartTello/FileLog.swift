import Foundation

/// Timestamped log written to Documents/tello-log.txt so it can be shared from the app.
final class FileLog {
    static let shared = FileLog()
    let url: URL
    private let queue = DispatchQueue(label: "tello.filelog")

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("tello-log.txt")
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 1_000_000 { try? FileManager.default.removeItem(at: url) }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
    }

    func log(_ tag: String, _ message: String) {
        let now = Date()
        queue.async { [url] in
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss.SSS"
            let line = "\(f.string(from: now)) [\(tag)] \(message)\n"
            guard let data = line.data(using: .utf8), let h = try? FileHandle(forWritingTo: url) else { return }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        }
    }

    func clear() {
        queue.async { [url] in try? Data().write(to: url) }
    }
}
