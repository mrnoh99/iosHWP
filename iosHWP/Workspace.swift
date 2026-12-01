import SwiftUI

/// one open document in a tab: `path` is how the editor names it ("/Documents/HWPX/문서.hwpx"), nil for a new one
struct DocTab: Identifiable, Equatable {
    let id = UUID()
    var path: String?
    var title: String
    /// the AI is asked this as soon as the document is open (a document made from another one)
    var prompt: String? = nil

    static func title(for path: String?) -> String {
        guard let path else { return "새 문서" }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }
    var ext: String { ((path ?? "") as NSString).pathExtension.lowercased() }
}

/// the open tabs and which one shows (nil = 홈). The tabs that have a document are remembered, so they are open again
/// when the app starts (as in AllEditor); a new document that was never saved has no path and is not.
final class Workspace: ObservableObject {
    @Published var tabs: [DocTab] = []
    @Published var selected: UUID?          // nil: the home screen
    private let key = "iosHWP.tabs"

    private var restored = false

    /// the tabs of the last run (called once the documents folder is settled)
    func restore() {
        guard !restored else { return }
        restored = true
        guard let d = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([String].self, from: d) else { return }
        for path in saved where Workspace.exists(path) { tabs.append(DocTab(path: path, title: DocTab.title(for: path))) }
    }

    /// does the document still exist (a file that went away is not reopened)
    private static func exists(_ path: String) -> Bool {
        let rel = String(path.dropFirst("/Documents/".count))
        if rel.hasPrefix(ExternalFiles.prefix) { return ExternalFiles.shared.resolve(rel) != nil }
        guard let u = Paths.join(Paths.documents, rel) else { return false }
        return FileManager.default.fileExists(atPath: u.path)
    }

    private func save() {
        let paths = tabs.compactMap { $0.path }
        if let d = try? JSONEncoder().encode(paths) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// opens a document in a tab; one that is open already is shown, not opened twice
    func open(path: String?, prompt: String? = nil) {
        if let path, let t = tabs.first(where: { $0.path == path }) { selected = t.id; return }
        let t = DocTab(path: path, title: DocTab.title(for: path), prompt: prompt)
        tabs.append(t); selected = t.id; save()
    }

    /// the document of a tab got a new path (renamed)
    func setPath(_ tab: DocTab, to path: String) {
        guard let i = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs[i].path = path; tabs[i].title = DocTab.title(for: path); save()
    }

    func isOpen(path: String) -> Bool { tabs.contains { $0.path == path } }

    func close(_ tab: DocTab) {
        let idx = tabs.firstIndex(of: tab)
        tabs.removeAll { $0.id == tab.id }
        if selected == tab.id { selected = idx.flatMap { tabs.isEmpty ? nil : tabs[min($0, tabs.count - 1)].id } }
        save()
    }

    func showHome() { selected = nil }
}
