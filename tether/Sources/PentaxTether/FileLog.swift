import Foundation

/// Writes a timestamped session log to ~/Library/Logs/PentaxTether.
final class FileLog: @unchecked Sendable {
    static let folder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/PentaxTether", isDirectory: true)

    let url: URL
    private let queue = DispatchQueue(label: "PentaxTether.log")
    private var handle: FileHandle?
    private let stamp: DateFormatter

    init() {
        let names = DateFormatter()
        names.locale = Locale(identifier: "en_US_POSIX")
        names.dateFormat = "yyyyMMdd-HHmmss"
        stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "HH:mm:ss.SSS"
        url = FileLog.folder.appendingPathComponent("PentaxTether-\(names.string(from: Date())).log")
        try? FileManager.default.createDirectory(at: FileLog.folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        FileLog.removeOldLogs()
    }

    func write(_ line: String) {
        let text = "\(stamp.string(from: Date())) \(line)\n"
        queue.async { [weak self] in
            guard let data = text.data(using: .utf8) else { return }
            try? self?.handle?.write(contentsOf: data)
        }
    }

    func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    func writeReport(_ text: String, prefix: String) -> URL? {
        let names = DateFormatter()
        names.locale = Locale(identifier: "en_US_POSIX")
        names.dateFormat = "yyyyMMdd-HHmmss"
        let reportURL = FileLog.folder.appendingPathComponent("\(prefix)-\(names.string(from: Date())).txt")
        do {
            try text.write(to: reportURL, atomically: true, encoding: .utf8)
            return reportURL
        } catch {
            write("Couldn't save report: \(error)")
            return nil
        }
    }

    /// Keeps the newest 30 files.
    private static func removeOldLogs() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(30) { try? fm.removeItem(at: old) }
    }
}

enum SystemInfo {
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    static var macModel: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    static var summary: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "PentaxTether \(appVersion), macOS \(os), \(macModel), \(arch)"
    }
}
