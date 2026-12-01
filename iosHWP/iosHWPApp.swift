import SwiftUI
import UniformTypeIdentifiers

@main
struct IosHWPApp: App {
    @StateObject private var library = Library()
    @State private var session: Session?

    var body: some Scene {
        WindowGroup {
            LibraryView(session: $session)
                .environmentObject(library)
                .task { Storage.setup { library.reload() } }
                .onOpenURL { url in
                    // "Open in iosHWP" from Files, Mail, …
                    if url.isFileURL, let s = library.importFile(url) { session = s }
                }
        }
    }
}

/// one open document: nil path = a new one
struct Session: Identifiable {
    let id = UUID()
    let path: String?
    let imported: Bool
}

struct LibraryView: View {
    @EnvironmentObject var library: Library
    @Binding var session: Session?
    @State private var picking = false
    @State private var renaming: DocItem?
    @State private var newName = ""
    @State private var message: String?
    @State private var settings = false

    var body: some View {
        NavigationStack {
            List {
                if library.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text("한글 문서가 없습니다").font(.headline)
                        Text("＋ 로 새 문서를 만들거나, 파일 열기로 .hwp / .hwpx 를 가져오세요.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 60).listRowSeparator(.hidden)
                }
                ForEach(library.items) { item in
                    Button { session = Session(path: item.editorPath, imported: false) } label: {
                        HStack {
                            Image(systemName: "doc.text").foregroundStyle(.blue)
                            VStack(alignment: .leading) {
                                Text(item.title).foregroundStyle(.primary)
                                Text("\(item.folder) · \(item.modified.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { library.delete(item) } label: { Label("지우기", systemImage: "trash") }
                        Button { newName = item.title; renaming = item } label: { Label("이름", systemImage: "pencil") }.tint(.blue)
                    }
                }
                Text("iosHWP — Developed by JaiSung NOH MD 2026\n이음오피스(IeumOffice, 박준일)의 한글 편집기와 rhwp를 바탕으로 합니다. 자세한 내용은 NOTICE.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).listRowSeparator(.hidden)
            }
            .navigationTitle("iosHWP")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { settings = true } label: { Label("설정", systemImage: "gearshape") }
                    Button { picking = true } label: { Label("파일 열기", systemImage: "folder") }
                    Button { session = Session(path: nil, imported: false) } label: { Label("새 문서", systemImage: "plus") }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result {
                    if let s = library.importFile(url) { session = s } else { message = "문서를 가져오지 못했습니다" }
                }
            }
            .alert("이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("이름", text: $newName)
                Button("바꾸기") { if let r = renaming { library.rename(r, to: newName) }; renaming = nil }
                Button("취소", role: .cancel) { renaming = nil }
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("확인") {} }
        }
        .sheet(isPresented: $settings) { SettingsView { settings = false; library.reload() } }
        .fullScreenCover(item: $session, onDismiss: { library.reload() }) { s in
            HwpScreen(open: s.path, imported: s.imported) { session = nil }.ignoresSafeArea()
        }
        .onAppear { library.reload() }
    }
}
