import SwiftUI
import UniformTypeIdentifiers

@main
struct IosHWPApp: App {
    @StateObject private var library = Library()
    @StateObject private var workspace = Workspace()
    @State private var ready = false          // the documents folder is settled (files handed over before that wait)
    @State private var pending: [URL] = []
    @State private var incomingNotice: String?

    private func openIncoming(_ url: URL) {
        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        guard ext == "hwp" || ext == "hwpx" else { incomingNotice = "HWP·HWPX 문서만 열 수 있습니다: \(url.lastPathComponent)"; return }
        if let p = library.openFile(url) { workspace.open(path: p) }
        else { incomingNotice = "그 파일에 접근할 수 없습니다: \(url.lastPathComponent). 파일 앱에서 다시 열어 주세요." }
    }

    var body: some Scene {
        WindowGroup {
            RootView(workspace: workspace)
                .environmentObject(library)
                .task { Storage.setup {
                    library.reload(); workspace.restore()
                    // CI measurement only (launch argument "-smokeTabs N"): N new documents open at start
                    let a = CommandLine.arguments
                    if let i = a.firstIndex(of: "-smokeTabs"), i + 1 < a.count, let n = Int(a[i + 1]), n > 0 { for _ in 0..<n { workspace.open(path: nil) } }
                    // files handed over while the app was starting wait for the documents folder, then open
                    ready = true
                    let waiting = pending; pending = []
                    for u in waiting { openIncoming(u) }
                } }   // tabs come back once the documents folder is settled
                .onOpenURL { url in
                    // "Open in iosHWP" from Files, Mail, …: opened where it is (no copy)
                    if ready { openIncoming(url) } else { pending.append(url) }
                }
                .alert("파일을 열 수 없습니다", isPresented: Binding(get: { incomingNotice != nil }, set: { if !$0 { incomingNotice = nil } })) {
                    Button("확인", role: .cancel) {}
                } message: { Text(incomingNotice ?? "") }
        }
    }
}

/// the tab strip on top; below it the home screen or the editor of the selected tab. The editors of the other tabs stay
/// alive behind it (a document's page keeps its state while another tab shows).
struct RootView: View {
    @EnvironmentObject var library: Library
    @ObservedObject var workspace: Workspace
    @State private var closing: DocTab?
    @State private var notice: String?
    @State private var renaming: DocTab?
    @State private var newName = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            TabBar(workspace: workspace, onClose: { requestClose($0) }, onRename: { askRename($0) })
            ZStack {
                HomeView(workspace: workspace)
                    .opacity(workspace.selected == nil ? 1 : 0).allowsHitTesting(workspace.selected == nil).zIndex(workspace.selected == nil ? 1 : 0)
                ForEach(workspace.tabs) { tab in
                    let on = workspace.selected == tab.id
                    HwpScreen(open: tab.path, onGenerate: { startGenerate(tab) }, tabID: tab.id, onPathChange: { workspace.setPath(tab, to: $0) }) { workspace.showHome() }
                        // the keyboard's bar (한/영, the hardware keyboard's shortcuts) floats over the editor: the editor is not made shorter for it
                        .ignoresSafeArea([.container, .keyboard], edges: .bottom)
                        .opacity(on ? 1 : 0).allowsHitTesting(on).zIndex(on ? 1 : 0)
                        .accessibilityHidden(!on)
                }
            }
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("확인") {} }
        .alert("파일 이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { tab in
            TextField("이름", text: $newName)
            Button("바꾸기") { rename(tab, to: newName) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("확장자는 그대로 둡니다. 저장하지 않은 변경은 사라질 수 있으니 먼저 저장하세요.")
        }
        .overlay { if busy { ProgressView("이름을 바꾸는 중…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .confirmationDialog("저장하지 않은 변경이 있습니다", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible, presenting: closing) { tab in
            Button("저장하고 닫기") { saveAndClose(tab) }
            Button("저장하지 않고 닫기", role: .destructive) { workspace.close(tab); library.reload() }
            Button("취소", role: .cancel) {}
        } message: { tab in
            Text("\(tab.title)")
        }
    }

    /// the editor's chip "다른 문서로 만들기": the document as it is now — with the AI's work applied — becomes a new file
    /// ("이름 사본"), opened in a new tab. The editor saves first, so the copy holds what is on the screen.
    private func startGenerate(_ tab: DocTab) {
        guard let path = tab.path else { notice = "새 문서는 먼저 저장하세요 (파일 › 저장). 저장한 문서를 새 파일로 만듭니다."; return }
        guard !busy else { return }
        busy = true
        let editor = EditorHub.shared.controller(for: tab.id)
        let finish = { (saved: Bool) in
            if let copy = library.duplicate(path: path) {
                workspace.open(path: copy)
                if !saved { notice = "저장하지 못해, 마지막으로 저장된 내용으로 새 파일을 만들었습니다." }
            } else {
                notice = "새 파일을 만들지 못했습니다."
            }
            busy = false
        }
        if let editor { editor.saveNow(finish) } else { finish(false) }
    }

    /// long press on a tab: ask for the new file name
    private func askRename(_ tab: DocTab) {
        guard tab.path != nil else { notice = "저장하지 않은 새 문서입니다. 먼저 저장한 뒤에 이름을 바꿀 수 있습니다."; return }
        newName = tab.title
        renaming = tab
    }

    /// the tab's ✕: closed at once when everything is saved; asked only when the editor holds something that is not
    private func requestClose(_ tab: DocTab) {
        guard let editor = EditorHub.shared.controller(for: tab.id) else { workspace.close(tab); library.reload(); return }
        editor.checkDirty { dirty in
            if dirty { closing = tab } else { workspace.close(tab); library.reload() }
        }
    }

    private func saveAndClose(_ tab: DocTab) {
        guard let editor = EditorHub.shared.controller(for: tab.id) else { workspace.close(tab); library.reload(); return }
        editor.saveNow { ok in
            if ok { workspace.close(tab); library.reload() }
            else { notice = "저장하지 못했습니다. 탭을 닫지 않았습니다." }
        }
    }

    /// the editor saves and leaves its page while the file is still where it was, then the file is renamed and the
    /// editor opens it under the new name
    private func rename(_ tab: DocTab, to name: String) {
        guard let path = tab.path else { return }
        let editor = EditorHub.shared.controller(for: tab.id)
        busy = true
        func renameFile() {
            editor?.detach()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                defer { busy = false }
                do {
                    let newPath = try library.renameDocument(path: path, to: name)
                    workspace.setPath(tab, to: newPath)
                    editor?.reopen(path: newPath)
                } catch {
                    notice = error.localizedDescription
                    editor?.reopen(path: path)
                }
            }
        }
        // the editor saves first (its own save), then leaves its page, then the file is renamed
        if let editor { editor.saveNow { _ in renameFile() } } else { renameFile() }
    }
}
