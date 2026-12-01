import Foundation

/// Before a document is overwritten for the first time in this run, its original bytes are copied to
/// Application Support/iosHWP/Backups (newest 20 kept). If the copy fails the write is refused, so an
/// original is never lost to a failed backup. (Same rule as ieumoffice mobile's HWP backup gate.)
enum Backup {
    static let keep = 20
    private static let lock = NSLock()
    private static var done = Set<String>()

    static var folder: URL {
        let u = Paths.support.appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func isDocument(_ file: URL) -> Bool { ["hwp", "hwpx"].contains(file.pathExtension.lowercased()) }

    /// `original` = the current bytes of the file about to be replaced (nil when it does not exist yet)
    static func beforeOverwrite(_ file: URL, original: () throws -> Data?) throws {
        guard isDocument(file) else { return }
        lock.lock(); let seen = done.contains(file.path); lock.unlock()
        if seen { return }
        guard let data = try original(), !data.isEmpty else { return }   // a new file: nothing to protect
        let name = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))-\(file.lastPathComponent)"
        let target = folder.appendingPathComponent(name)
        try data.write(to: target, options: .atomic)
        lock.lock(); done.insert(file.path); lock.unlock()
        prune()
    }

    private static func prune() {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = all.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for u in sorted.dropFirst(keep) { try? fm.removeItem(at: u) }
    }
}
