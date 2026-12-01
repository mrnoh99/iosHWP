import SwiftUI
import UniformTypeIdentifiers

@main
struct IosHWPApp: App {
    @StateObject private var library = Library()
    @StateObject private var workspace = Workspace()

    var body: some Scene {
        WindowGroup {
            RootView(workspace: workspace)
                .environmentObject(library)
                .task { Storage.setup { library.reload(); workspace.restore() } }   // tabs come back once the documents folder is settled
                .onOpenURL { url in
                    // "Open in iosHWP" from Files, Mail, …: opened where it is (no copy)
                    if url.isFileURL, let p = library.openFile(url) { workspace.open(path: p) }
                }
        }
    }
}

/// the tab strip on top; below it the home screen or the editor of the selected tab. The editors of the other tabs stay
/// alive behind it (a document's page keeps its state while another tab shows).
struct RootView: View {
    @EnvironmentObject var library: Library
    @ObservedObject var workspace: Workspace
    @State private var closing: DocTab?
    @State private var generating: DocTab?
    @State private var notice: String?
    @State private var renaming: DocTab?
    @State private var newName = ""
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            TabBar(workspace: workspace, onClose: { closing = $0 }, onRename: { askRename($0) })
            ZStack {
                HomeView(workspace: workspace)
                    .opacity(workspace.selected == nil ? 1 : 0).allowsHitTesting(workspace.selected == nil).zIndex(workspace.selected == nil ? 1 : 0)
                ForEach(workspace.tabs) { tab in
                    let on = workspace.selected == tab.id
                    HwpScreen(open: tab.path, prompt: tab.prompt, onGenerate: { startGenerate(tab) }, tabID: tab.id) { workspace.showHome() }
                        .ignoresSafeArea(.container, edges: .bottom)
                        .opacity(on ? 1 : 0).allowsHitTesting(on).zIndex(on ? 1 : 0)
                        .accessibilityHidden(!on)
                }
            }
        }
        .sheet(item: $generating) { tab in
            GenerateSheet(source: tab, onMake: { make(from: tab, instruction: $0) }, onCancel: { generating = nil })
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
        .confirmationDialog("탭을 닫을까요?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible, presenting: closing) { tab in
            Button("닫기", role: .destructive) { workspace.close(tab); library.reload() }
            Button("취소", role: .cancel) {}
        } message: { tab in
            Text("\(tab.title) — 저장하지 않은 변경은 사라질 수 있습니다. 먼저 편집기에서 저장하세요.")
        }
    }

    /// the editor's chip "다른 문서로 만들기"
    private func startGenerate(_ tab: DocTab) {
        guard tab.path != nil else { notice = "새 문서는 먼저 저장하세요 (파일 › 저장). 저장한 문서를 바탕으로 만듭니다."; return }
        guard AIStore.enabled else { notice = "AI가 꺼져 있습니다. 설정 › AI에서 \"AI 사용\"을 켜세요."; return }
        guard AIStore.hasKey(AIStore.provider) else { notice = "AI가 연결되지 않았습니다. 설정 › AI › AI 연결에서 키를 넣으세요."; return }
        generating = tab
    }

    private func make(from tab: DocTab, instruction: String) {
        guard let path = tab.path else { return }
        guard let copy = library.duplicate(path: path) else { generating = nil; notice = "문서의 사본을 만들지 못했습니다."; return }
        generating = nil
        let prompt = "이 문서는 원본 '\(tab.title)'의 사본입니다. 아래 지시에 따라 이 문서의 내용을 고쳐 새 문서로 완성해 주세요. 원본의 서식과 구조는 가능한 한 유지하고, 지시와 관계없는 부분은 바꾸지 마세요.\n\n지시: " + instruction
        workspace.open(path: copy, prompt: prompt)
    }

    /// long press on a tab: ask for the new file name
    private func askRename(_ tab: DocTab) {
        guard tab.path != nil else { notice = "저장하지 않은 새 문서입니다. 먼저 저장한 뒤에 이름을 바꿀 수 있습니다."; return }
        newName = tab.title
        renaming = tab
    }

    /// the editor leaves its page first (it writes what it has while the file is still where it was), then the file is
    /// renamed and the editor opens it under the new name
    private func rename(_ tab: DocTab, to name: String) {
        guard let path = tab.path else { return }
        let editor = EditorHub.shared.controller(for: tab.id)
        busy = true
        editor?.detach()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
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
}
