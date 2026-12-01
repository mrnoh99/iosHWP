import Foundation

/// Before a document is overwritten for the first time in this run, its original bytes are copied to
/// Application Support/iosHWP/Backups (newest 20 kept) together with a small `.json` note saying where the document was,
/// so the 백업 screen can put it back. If the copy fails the write is refused, so an original is never lost to a failed
/// backup. (Same rule as ieumoffice mobile's HWP backup gate.)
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

    /// where a backed-up document was: in the app's documents folder (`rel`), or at its original place (`ext` id)
    struct Note: Codable { var name: String; var rel: String?; var ext: String?; var date: Date }

    private static func note(for file: URL) -> Note {
        if let id = ExternalFiles.shared.id(for: file) { return Note(name: file.lastPathComponent, rel: nil, ext: id, date: Date()) }
        let docs = Paths.documents.standardizedFileURL.resolvingSymlinksInPath().path
        let p = file.standardizedFileURL.resolvingSymlinksInPath().path
        let rel = p.hasPrefix(docs + "/") ? String(p.dropFirst(docs.count + 1)) : nil
        return Note(name: file.lastPathComponent, rel: rel, ext: nil, date: Date())
    }

    /// `original` = the current bytes of the file about to be replaced (nil when it does not exist yet)
    static func beforeOverwrite(_ file: URL, original: () throws -> Data?) throws {
        guard isDocument(file) else { return }
        lock.lock(); let seen = done.contains(file.path); lock.unlock()
        if seen { return }
        guard let data = try original(), !data.isEmpty else { return }   // a new file: nothing to protect
        try create(file, data)
        lock.lock(); done.insert(file.path); lock.unlock()
    }

    /// always makes a backup of `data` (the bytes of `file` as they are now)
    @discardableResult
    static func create(_ file: URL, _ data: Data) throws -> URL {
        let n = note(for: file)
        let name = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))-\(file.lastPathComponent)"
        let target = folder.appendingPathComponent(name)
        try data.write(to: target, options: .atomic)
        if let j = try? JSONEncoder().encode(n) { try? j.write(to: noteURL(target), options: .atomic) }   // without the note a backup can still be shared
        prune()
        return target
    }

    private static func noteURL(_ backup: URL) -> URL { backup.appendingPathExtension("json") }

    private static func dataFiles() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.filter { $0.pathExtension.lowercased() != "json" }.sorted { date($0) > date($1) }
    }
    private static func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }

    private static func prune() {
        let fm = FileManager.default
        for u in dataFiles().dropFirst(keep) { try? fm.removeItem(at: u); try? fm.removeItem(at: noteURL(u)) }
    }

    // MARK: the 백업 screen

    struct Item: Identifiable {
        let url: URL
        let name: String        // the document's name
        let date: Date
        let size: Int
        let note: Note?
        var id: String { url.lastPathComponent }
        var canRestore: Bool { note?.rel != nil || note?.ext != nil }
        var place: String { note?.ext != nil ? "원래 위치" : (note?.rel.map { ($0 as NSString).deletingLastPathComponent }.flatMap { $0.isEmpty ? "문서" : $0 } ?? "알 수 없음") }
    }

    static func items() -> [Item] {
        dataFiles().map { u in
            let n = (try? Data(contentsOf: noteURL(u))).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Item(url: u, name: n?.name ?? u.lastPathComponent, date: date(u), size: size, note: n)
        }
    }

    static func delete(_ item: Item) {
        try? FileManager.default.removeItem(at: item.url); try? FileManager.default.removeItem(at: noteURL(item.url))
    }

    /// puts a backup back where the document was. What is there now is backed up first, so a restore can itself be undone.
    static func restore(_ item: Item) throws {
        guard let n = item.note else { throw err("이 백업은 원래 위치를 알 수 없어 복원할 수 없습니다. 내보내기로 꺼내 쓰세요.") }
        let target: URL
        if let id = n.ext {
            guard let u = ExternalFiles.shared.url(forID: id) else { throw err("원래 위치의 파일에 더는 접근할 수 없습니다. 파일을 다시 열어 목록에 넣은 뒤 복원하세요.") }
            target = u
        } else if let rel = n.rel, let u = Paths.join(Paths.documents, rel) { target = u }
        else { throw err("원래 위치를 알 수 없습니다.") }
        let data = try Data(contentsOf: item.url)
        let fm = FileManager.default
        var failure: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { u in
            do {
                if fm.fileExists(atPath: u.path), let current = try? Data(contentsOf: u), !current.isEmpty { try create(target, current) }
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                // at its original place only the file itself is within reach: written in place, not through a temp file beside it
                try data.write(to: u, options: ExternalFiles.shared.isExternal(u) ? [] : .atomic)
            } catch { failure = error }
        }
        if let e = coordError ?? (failure as NSError?) { throw e }
        // the editor's own copy of this document (if open) is older now: it must be closed and opened again
        lock.lock(); done.remove(target.path); lock.unlock()
    }

    private static func err(_ m: String) -> NSError { NSError(domain: "iosHWP", code: 2, userInfo: [NSLocalizedDescriptionKey: m]) }
}
