import SwiftUI
import UniformTypeIdentifiers

/// the colors of the two kinds of document (tabs and the list)
func docColor(_ ext: String) -> Color { ext == "hwp" ? Color(red: 0.16, green: 0.45, blue: 0.90) : Color(red: 0.0, green: 0.62, blue: 0.58) }

/// the app's mark: 한 in a Myeongjo face on orange, as the icon
struct BrandMark: View {
    var size: CGFloat = 40
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23).fill(LinearGradient(colors: [Color(red: 1, green: 0.6, blue: 0.2), Color(red: 0.88, green: 0.38, blue: 0.04)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Text("한").font(.system(size: size * 0.62, weight: .bold, design: .serif)).foregroundStyle(.white))
    }
}

/// the tab strip: 홈, then one tab per open document
struct TabBar: View {
    @ObservedObject var workspace: Workspace
    let onClose: (DocTab) -> Void
    var onRename: (DocTab) -> Void = { _ in }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(selected: workspace.selected == nil) { workspace.showHome() } label: {
                    HStack(spacing: 6) { Image(systemName: "house.fill"); Text("홈") }
                }
                ForEach(workspace.tabs) { tab in
                    let on = workspace.selected == tab.id
                    HStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Circle().fill(docColor(tab.ext)).frame(width: 8, height: 8)
                            Text(tab.title).lineLimit(1).frame(maxWidth: 180, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { workspace.selected = tab.id }
                        .onLongPressGesture(minimumDuration: 0.5) { onRename(tab) }   // long press: rename the file
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                        .accessibilityHint("길게 누르면 파일 이름을 바꿉니다")
                        Button {
                            let on = !workspace.readOnly.contains(tab.id)
                            EditorHub.shared.controller(for: tab.id)?.setReadOnly(on)
                            if on { workspace.readOnly.insert(tab.id) } else { workspace.readOnly.remove(tab.id) }
                        } label: { Image(systemName: workspace.readOnly.contains(tab.id) ? "lock.fill" : "lock.open").font(.caption.weight(.bold)) }
                            .buttonStyle(.plain).foregroundStyle(workspace.readOnly.contains(tab.id) ? Color.orange : .secondary)
                            .accessibilityLabel(workspace.readOnly.contains(tab.id) ? "읽기 전용 끄기" : "읽기 전용 켜기")
                        Button { onClose(tab) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("탭 닫기")
                    }
                    .padding(.horizontal, 12).frame(height: 36)
                    .background(on ? Color(.systemBackground) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? docColor(tab.ext).opacity(0.6) : .clear, lineWidth: 1.5))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func chip<L: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) { label().padding(.horizontal, 12).frame(height: 36) }
            .buttonStyle(.plain)
            .background(selected ? Color(.systemBackground) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1.5))
    }
}

/// 홈: new document, open a file, the recent documents (the layout of AllEditor's home)
struct HomeView: View {
    @EnvironmentObject var library: Library
    @ObservedObject var workspace: Workspace
    @State private var picking = false
    @State private var renaming: DocItem?
    @State private var newName = ""
    @State private var message: String?
    @State private var settings = false
    @State private var query = ""
    @AppStorage("iosHWP.recentView") private var view = "time"

    private var shown: [DocItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? library.items : library.items.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    BrandMark()
                    Text("iosHWP").font(.title.weight(.bold))
                    Spacer()
                    Button { settings = true } label: { Image(systemName: "gearshape").font(.title3) }.accessibilityLabel("설정")
                }

                Text("새 문서").font(.headline)
                Button { workspace.open(path: nil) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text("한").font(.system(size: 22, weight: .bold, design: .serif)).foregroundStyle(.white)
                            .frame(width: 40, height: 40).background(docColor("hwpx"), in: RoundedRectangle(cornerRadius: 10)); Spacer() }
                        Text("새 한글 문서").font(.headline).foregroundStyle(.primary)
                        Text(".hwpx").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(14).frame(maxWidth: 240, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)

                Button { picking = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder").font(.title3).frame(width: 40, height: 40).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("파일 열기").font(.headline).foregroundStyle(.primary)
                            Text("한글(.hwp · .hwpx) — 원래 위치에서 그대로 열고 저장합니다").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(12).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)

                HStack {
                    Text("최근 문서").font(.headline)
                    Spacer()
                    Picker("보기", selection: $view) { Text("최신순").tag("time"); Text("폴더별").tag("folder"); Text("종류별").tag("kind") }
                        .pickerStyle(.segmented).frame(maxWidth: 260)
                }
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("문서 이름으로 찾기", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain) }
                }
                .padding(10).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                if shown.isEmpty {
                    Text(library.items.isEmpty ? "최근 문서가 없습니다. 새로 만들거나 파일을 여세요." : "찾는 문서가 없습니다.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 30)
                } else {
                    ForEach(groups, id: \.title) { g in
                        if let t = g.title { Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6) }
                        ForEach(g.items) { item in row(item) }
                    }
                }

                Text("iosHWP — Developed by JaiSung NOH MD 2026\n이음오피스(IeumOffice, 박준일)의 한글 편집기와 rhwp를 바탕으로 합니다. 자세한 내용은 NOTICE.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 16)
            }
            .padding(20).frame(maxWidth: 900).frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
        .sheet(isPresented: $settings) { SettingsView { settings = false; library.reload() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                if let p = library.openFile(url) { workspace.open(path: p) } else { message = "한글 문서(.hwp, .hwpx)만 열 수 있습니다" }
            }
        }
        .alert("이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("이름", text: $newName)
            Button("바꾸기") { if let r = renaming { library.rename(r, to: newName) }; renaming = nil }
            Button("취소", role: .cancel) { renaming = nil }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("확인") {} }
        .onAppear { library.reload() }
    }

    private struct DocGroup { let title: String?; let items: [DocItem] }
    private var groups: [DocGroup] {
        switch view {
        case "folder": return Dictionary(grouping: shown, by: { $0.folder }).sorted { $0.key < $1.key }.map { DocGroup(title: $0.key, items: $0.value) }
        case "kind":
            return ["hwpx", "hwp"].compactMap { k in let i = shown.filter { $0.ext == k }; return i.isEmpty ? nil : DocGroup(title: k == "hwp" ? "한글 (.hwp)" : "한글 (.hwpx)", items: i) }
        default: return [DocGroup(title: nil, items: shown)]
        }
    }

    private func row(_ item: DocItem) -> some View {
        Button { workspace.open(path: item.editorPath) } label: {
            HStack(spacing: 12) {
                Text(item.ext.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 44, height: 28).background(docColor(item.ext), in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).foregroundStyle(.primary).lineLimit(1)
                    Text("\(item.folder) · \(item.modified.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if workspace.isOpen(path: item.editorPath) { Text("열림").font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(10).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !item.external {
                Button { guard !workspace.isOpen(path: item.editorPath) else { message = "열려 있는 문서는 탭을 닫은 뒤에 바꿀 수 있습니다."; return }; newName = item.title; renaming = item } label: { Label("이름 바꾸기", systemImage: "pencil") }
            }
            Button(role: .destructive) {
                guard !workspace.isOpen(path: item.editorPath) else { message = "열려 있는 문서는 탭을 닫은 뒤에 뺄 수 있습니다."; return }
                library.delete(item)
            } label: { Label(item.external ? "목록에서 빼기" : "지우기", systemImage: item.external ? "minus.circle" : "trash") }
        }
    }
}
