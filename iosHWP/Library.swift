import SwiftUI

/// the documents: .hwp / .hwpx files anywhere below the app's Documents folder (the Files app shows it)
struct DocItem: Identifiable, Hashable {
    let rel: String // "HWPX/문서.hwpx"
    let modified: Date
    let size: Int
    /// a file kept at its original place (rel = "_ext/<id>/<name>"), not in the app's documents folder
    var external = false
    var place = ""
    var id: String { rel }
    var title: String { ((rel as NSString).lastPathComponent as NSString).deletingPathExtension }
    var ext: String { (rel as NSString).pathExtension.lowercased() }
    var folder: String { external ? place : { let d = (rel as NSString).deletingLastPathComponent; return d.isEmpty ? "문서" : d }() }
    var extID: String? { external ? rel.split(separator: "/").dropFirst().first.map(String.init) : nil }
    /// as the editor names it
    var editorPath: String { "/Documents/" + rel }
}

final class Library: ObservableObject {
    @Published var items: [DocItem] = []

    init() {
        reload()
        NotificationCenter.default.addObserver(forName: .storageChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
    }

    func reload() {
        let fm = FileManager.default
        let root = Paths.documents.standardizedFileURL.resolvingSymlinksInPath()
        var out: [DocItem] = []
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: []) {
            for case let u as URL in en {
                var u = u
                // a file iCloud has not downloaded is a hidden ".<name>.icloud": listed under its own name
                let n = u.lastPathComponent
                if n.hasPrefix(".") && n.hasSuffix(".icloud") && n.count > ".icloud".count + 1 {
                    u = u.deletingLastPathComponent().appendingPathComponent(String(n.dropFirst().dropLast(".icloud".count)))
                } else if n.hasPrefix(".") { continue }
                let ext = u.pathExtension.lowercased()
                guard ext == "hwp" || ext == "hwpx" else { continue }
                let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let full = u.standardizedFileURL.resolvingSymlinksInPath().path
                guard full.hasPrefix(root.path + "/") else { continue }
                let rel = String(full.dropFirst(root.path.count + 1))
                out.append(DocItem(rel: rel, modified: v?.contentModificationDate ?? .distantPast, size: v?.fileSize ?? 0))
            }
        }
        // files opened from elsewhere: listed where they are (not copied)
        for e in ExternalFiles.shared.all {
            let u = ExternalFiles.shared.url(forID: e.id)
            let v = u.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) }
            let place = u.map { $0.deletingLastPathComponent().lastPathComponent } ?? "연결 끊김"
            out.append(DocItem(rel: ExternalFiles.prefix + e.id + "/" + e.name, modified: v?.contentModificationDate ?? e.date, size: v?.fileSize ?? 0, external: true, place: place))
        }
        items = out.sorted { $0.modified > $1.modified }
    }

    /// a picked or shared file is opened where it is: no copy, no conversion (.hwp saves as .hwp, .hwpx as .hwpx)
    func openFile(_ url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        guard ext == "hwp" || ext == "hwpx" else { return nil }
        let docs = Paths.documents.standardizedFileURL.resolvingSymlinksInPath().path
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        if p.hasPrefix(docs + "/") { return "/Documents/" + String(p.dropFirst(docs.count + 1)) }
        guard let rel = ExternalFiles.shared.register(url) else { return nil }
        reload()
        return "/Documents/" + rel
    }

    /// a copy of a document as a new document next to the others ("이름 사본.hwpx"); nil when it cannot be made.
    /// The original is only read.
    func duplicate(path: String) -> String? {
        let rel = String(path.dropFirst("/Documents/".count))
        guard let src = rel.hasPrefix(ExternalFiles.prefix) ? ExternalFiles.shared.resolve(rel) : Paths.join(Paths.documents, rel) else { return nil }
        let ext = src.pathExtension.lowercased()
        guard let folder = Paths.kindFolder(ext) else { return nil }
        var out: Data?
        var readErr: NSError?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &readErr) { u in out = try? Data(contentsOf: u) }
        guard let data = out, !data.isEmpty, readErr == nil else { return nil }
        let fm = FileManager.default
        let dir = Paths.documents.appendingPathComponent(folder, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = src.deletingPathExtension().lastPathComponent + " 사본"
        var dest = dir.appendingPathComponent("\(stem).\(ext)"), n = 2
        while fm.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent("\(stem) \(n).\(ext)"); n += 1 }
        var ok = false
        var writeErr: NSError?
        NSFileCoordinator().coordinate(writingItemAt: dest, options: .forReplacing, error: &writeErr) { u in ok = (try? data.write(to: u, options: .atomic)) != nil }
        guard ok, writeErr == nil else { return nil }
        reload()
        return "/Documents/\(folder)/\(dest.lastPathComponent)"
    }

    func delete(_ item: DocItem) {
        if let id = item.extID { ExternalFiles.shared.remove(id: id); reload(); return }   // only off the list; the file stays
        if let u = Paths.join(Paths.documents, item.rel) { try? FileManager.default.removeItem(at: u) }
        reload()
    }

    /// renames a document of the app's folder, keeping its type; returns the new path as the editor names it
    func renameDocument(path: String, to name: String) throws -> String {
        func fail(_ m: String) -> NSError { NSError(domain: "iosHWP", code: 3, userInfo: [NSLocalizedDescriptionKey: m]) }
        let rel = String(path.dropFirst("/Documents/".count))
        guard !rel.hasPrefix(ExternalFiles.prefix) else { throw fail("원래 위치의 파일은 파일 앱에서 이름을 바꾸세요. 이 앱은 그 폴더에 쓸 수 없습니다.") }
        guard let from = Paths.join(Paths.documents, rel) else { throw fail("문서를 찾을 수 없습니다.") }
        let ext = from.pathExtension
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.lowercased().hasSuffix("." + ext.lowercased()) { clean = String(clean.dropLast(ext.count + 1)) }
        while clean.hasPrefix(".") { clean.removeFirst() }
        guard !clean.isEmpty else { throw fail("이름을 입력하세요.") }
        let to = from.deletingLastPathComponent().appendingPathComponent(clean + "." + ext)
        if to == from { return path }
        guard !FileManager.default.fileExists(atPath: to.path) else { throw fail("같은 이름의 문서가 이미 있습니다.") }
        var moveError: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &coordError) { a, b in
            do { try FileManager.default.moveItem(at: a, to: b) } catch { moveError = error }
        }
        if let e = coordError ?? moveError { throw e }
        reload()
        let dir = (path as NSString).deletingLastPathComponent
        return dir + "/" + to.lastPathComponent
    }

    func rename(_ item: DocItem, to name: String) {
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        guard !item.external, !clean.isEmpty, let from = Paths.join(Paths.documents, item.rel) else { return }
        let to = from.deletingLastPathComponent().appendingPathComponent(clean + "." + from.pathExtension)
        guard to != from, !FileManager.default.fileExists(atPath: to.path) else { return }
        try? FileManager.default.moveItem(at: from, to: to)
        reload()
    }
}
