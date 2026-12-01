import SwiftUI

/// the documents: .hwp / .hwpx files anywhere below the app's Documents folder (the Files app shows it)
struct DocItem: Identifiable, Hashable {
    let rel: String // "HWPX/문서.hwpx"
    let modified: Date
    let size: Int
    var id: String { rel }
    var title: String { ((rel as NSString).lastPathComponent as NSString).deletingPathExtension }
    var folder: String { let d = (rel as NSString).deletingLastPathComponent; return d.isEmpty ? "문서" : d }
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
        items = out.sorted { $0.modified > $1.modified }
    }

    /// a picked or shared file copied into the folder of its kind; a .hwp copy opens as an import (the editor saves it as .hwpx)
    func importFile(_ url: URL) -> Session? {
        let ext = url.pathExtension.lowercased()
        guard ext == "hwp" || ext == "hwpx" else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let docs = Paths.documents.standardizedFileURL.resolvingSymlinksInPath().path
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        if p.hasPrefix(docs + "/") { return Session(path: "/Documents/" + String(p.dropFirst(docs.count + 1)), imported: false) }
        let folder = Paths.kindFolder(ext) ?? "HWP"
        let dir = Paths.documents.appendingPathComponent(folder, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = url.deletingPathExtension().lastPathComponent
        var dest = dir.appendingPathComponent(url.lastPathComponent), n = 2
        while fm.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent("\(stem) \(n).\(ext)"); n += 1 }
        do { try fm.copyItem(at: url, to: dest) } catch { return nil }
        reload()
        return Session(path: "/Documents/\(folder)/\(dest.lastPathComponent)", imported: ext == "hwp")
    }

    func delete(_ item: DocItem) {
        if let u = Paths.join(Paths.documents, item.rel) { try? FileManager.default.removeItem(at: u) }
        reload()
    }

    func rename(_ item: DocItem, to name: String) {
        let clean = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, let from = Paths.join(Paths.documents, item.rel) else { return }
        let to = from.deletingLastPathComponent().appendingPathComponent(clean + "." + from.pathExtension)
        guard to != from, !FileManager.default.fileExists(atPath: to.path) else { return }
        try? FileManager.default.moveItem(at: from, to: to)
        reload()
    }
}
