import Foundation

/// Documents that stay where they are (Files app, iCloud Drive, another app's folder, a USB drive…): they are opened
/// and saved IN PLACE, in their own format (.hwp stays .hwp, .hwpx stays .hwpx) — nothing is copied or converted.
/// The editor names such a file "/Documents/_ext/<id>/<name>"; the id leads to a security-scoped bookmark, kept so
/// the file is in the list again after the app restarts.
final class ExternalFiles {
    static let shared = ExternalFiles()
    static let prefix = "_ext/"

    struct Entry: Codable, Identifiable { var id: String; var name: String; var bookmark: Data; var date: Date }

    private let lock = NSLock()
    private let key = "iosHWP.externalFiles"
    private var entries: [Entry]
    private var live: [String: URL] = [:]   // id → URL whose security scope is open (kept open while the app runs)

    private init() {
        if let d = UserDefaults.standard.data(forKey: key), let e = try? JSONDecoder().decode([Entry].self, from: d) { entries = e } else { entries = [] }
    }

    private func save() { if let d = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(d, forKey: key) } }

    var all: [Entry] { lock.lock(); defer { lock.unlock() }; return entries.sorted { $0.date > $1.date } }

    /// the editor's path below Documents ("_ext/<id>/<name>") for a file at its original place
    func register(_ url: URL) -> String? {
        _ = url.startAccessingSecurityScopedResource()   // stays open on purpose: the editor reads and saves later
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        lock.lock(); defer { lock.unlock() }
        if let e = entries.first(where: { live[$0.id]?.standardizedFileURL.resolvingSymlinksInPath().path == path }) {
            touch(e.id)
            return Self.prefix + e.id + "/" + e.name
        }
        guard let bm = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return nil }
        let e = Entry(id: UUID().uuidString.prefix(8).lowercased().description, name: url.lastPathComponent, bookmark: bm, date: Date())
        entries.append(e); live[e.id] = url; save()
        return Self.prefix + e.id + "/" + e.name
    }

    private func touch(_ id: String) {
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].date = Date(); save() }
    }

    /// the file behind "_ext/<id>/<name>" (nil if it is not one of ours or cannot be reached any more)
    func resolve(_ rel: String) -> URL? {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, "_ext/" == parts[0] + "/" else { return nil }
        return url(forID: parts[1])
    }

    func url(forID id: String) -> URL? {
        lock.lock(); defer { lock.unlock() }
        if let u = live[id] { return u }
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: entries[i].bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        _ = u.startAccessingSecurityScopedResource()
        if stale, let bm = try? u.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) { entries[i].bookmark = bm; save() }
        live[id] = u
        return u
    }

    /// the id of the entry whose file is `url` (nil if it is not one of ours)
    func id(for url: URL) -> String? {
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        lock.lock(); defer { lock.unlock() }
        return live.first { $0.value.standardizedFileURL.resolvingSymlinksInPath().path == p }?.key
    }

    func isExternal(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        lock.lock(); defer { lock.unlock() }
        return live.values.contains { $0.standardizedFileURL.resolvingSymlinksInPath().path == p }
    }

    /// takes the file off the list only; the file itself is never touched
    func remove(id: String) {
        lock.lock(); defer { lock.unlock() }
        if let u = live.removeValue(forKey: id) { u.stopAccessingSecurityScopedResource() }
        entries.removeAll { $0.id == id }; save()
    }
}
