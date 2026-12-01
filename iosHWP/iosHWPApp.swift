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

    var body: some View {
        VStack(spacing: 0) {
            TabBar(workspace: workspace) { closing = $0 }
            ZStack {
                HomeView(workspace: workspace)
                    .opacity(workspace.selected == nil ? 1 : 0).allowsHitTesting(workspace.selected == nil).zIndex(workspace.selected == nil ? 1 : 0)
                ForEach(workspace.tabs) { tab in
                    let on = workspace.selected == tab.id
                    HwpScreen(open: tab.path) { workspace.showHome() }
                        .ignoresSafeArea(.container, edges: .bottom)
                        .opacity(on ? 1 : 0).allowsHitTesting(on).zIndex(on ? 1 : 0)
                        .accessibilityHidden(!on)
                }
            }
        }
        .confirmationDialog("탭을 닫을까요?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible, presenting: closing) { tab in
            Button("닫기", role: .destructive) { workspace.close(tab); library.reload() }
            Button("취소", role: .cancel) {}
        } message: { tab in
            Text("\(tab.title) — 저장하지 않은 변경은 사라질 수 있습니다. 먼저 편집기에서 저장하세요.")
        }
    }
}
