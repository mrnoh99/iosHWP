import Foundation
import UIKit

// 문서 저장 위치: where the documents live — iCloud Drive (the app's public container: iCloud Drive › iosHWP in the Files
// app, Finder and iCloud.com), On My iPad › iosHWP (the app's Documents folder), or a folder the person picks in the
// Files app (a provider, an external drive …). The choice is kept in Application Support:
//   .storage-location  "icloud" | "local" | "custom"   (absent: never chosen: iCloud when it is there)
//   .storage-bookmark  the custom folder (a bookmark: the app reaches it only through the picker's grant)
//   .icloud-documents  the path the documents are in now (absent: the local Documents folder)

enum Storage {
    static let containerID = "iCloud.com.mrnoh99.ioshwp"
    private static let markerName = ".icloud-documents", locationName = ".storage-location", bookmarkName = ".storage-bookmark"
    private static var customAccess: URL?
    private static var cached: URL?
    private static let lock = NSLock()

    private static var support: URL { Paths.support }
    static var local: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static var choice: String? {
        (try? String(contentsOf: support.appendingPathComponent(locationName), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func setChoice(_ kind: String) {
        try? kind.write(to: support.appendingPathComponent(locationName), atomically: true, encoding: .utf8)
    }

    /// where the documents are now
    static var documents: URL {
        lock.lock(); defer { lock.unlock() }
        if let c = cached { return c }
        var out = local
        if let p = try? String(contentsOf: support.appendingPathComponent(markerName), encoding: .utf8) {
            let u = URL(fileURLWithPath: p.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { out = u }
        }
        cached = out
        return out
    }
    private static func resetCache() { lock.lock(); cached = nil; lock.unlock() }

    /// outside the app's own Documents folder (iCloud, a picked folder): files go through a file coordinator
    static var coordinated: Bool { documents.standardizedFileURL.resolvingSymlinksInPath() != local.standardizedFileURL.resolvingSymlinksInPath() }

    static var icloudAvailable: Bool { FileManager.default.ubiquityIdentityToken != nil }

    /// the iCloud container's Documents folder (off the main thread: Apple's container lookup may block)
    static func icloudDocuments() -> URL? {
        guard let c = FileManager.default.url(forUbiquityContainerIdentifier: containerID) ?? FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
        let d = c.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func customDocuments() -> URL? {
        if let u = customAccess { return u }
        guard let data = try? Data(contentsOf: support.appendingPathComponent(bookmarkName)) else { return nil }
        var stale = false
        guard let parent = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        _ = parent.startAccessingSecurityScopedResource()
        if stale, let fresh = try? parent.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            try? fresh.write(to: support.appendingPathComponent(bookmarkName))
        }
        let folder = parent.lastPathComponent == "iosHWP" ? parent : parent.appendingPathComponent("iosHWP", isDirectory: true)
        var err: NSError?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &err) { u in try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        customAccess = folder
        return folder
    }
    private static func saveBookmark(_ parent: URL) -> Bool {
        let scoped = parent.startAccessingSecurityScopedResource(); defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        guard let data = try? parent.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return false }
        do { try data.write(to: support.appendingPathComponent(bookmarkName)) } catch { return false }
        customAccess = nil
        return true
    }

    /// 한글 folders made ahead (once per folder), so they are there in the Files app from the start
    private static func ensureKindFolders(_ root: URL) {
        let fm = FileManager.default
        let done = support.appendingPathComponent(".kind-folders")
        let made = (try? String(contentsOf: done, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        if made.contains(root.standardizedFileURL.path) { return }
        try? (made.filter { !$0.isEmpty } + [root.standardizedFileURL.path]).joined(separator: "\n").write(to: done, atomically: true, encoding: .utf8)
        for name in ["HWP", "HWPX"] {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            if fm.fileExists(atPath: dir.path) { continue }
            var err: NSError?
            NSFileCoordinator().coordinate(writingItemAt: dir, options: [], error: &err) { u in try? fm.createDirectory(at: u, withIntermediateDirectories: true) }
        }
    }

    /// point the app at a folder (nil: the local Documents folder)
    private static func writeMarker(_ url: URL?) {
        ensureKindFolders(url ?? local)
        let marker = support.appendingPathComponent(markerName)
        if let url { try? url.path.write(to: marker, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: marker) }
        resetCache()
    }

    /// at launch (off the main thread): the choice becomes the folder in use
    static func setup(done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async {
            defer { DispatchQueue.main.async { done?() } }
            let fm = FileManager.default
            switch choice {
            case "local": writeMarker(nil); return
            case "custom": writeMarker(customDocuments()); return // out of reach: the local folder meanwhile
            default: break
            }
            let chosen = choice == "icloud"
            guard let cloud = icloudDocuments() else {
                try? fm.removeItem(at: support.appendingPathComponent(markerName)); resetCache()
                ensureKindFolders(local)
                return
            }
            // never chosen: the documents of this device move into iCloud once (a name already there stays where it is)
            if !chosen, let items = try? fm.contentsOfDirectory(at: local, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for item in items {
                    let target = cloud.appendingPathComponent(item.lastPathComponent)
                    if fm.fileExists(atPath: target.path) { continue }
                    try? fm.setUbiquitous(true, itemAt: item, destinationURL: target)
                }
            }
            // documents only in the cloud (placeholders) are asked for, so they open
            for item in (try? fm.contentsOfDirectory(at: cloud, includingPropertiesForKeys: nil, options: [])) ?? [] {
                let name = item.lastPathComponent
                if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                    try? fm.startDownloadingUbiquitousItem(at: cloud.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count))))
                } else { try? fm.startDownloadingUbiquitousItem(at: item) }
            }
            writeMarker(cloud)
        }
    }

    static func label(_ kind: String, _ url: URL) -> String {
        switch kind {
        case "icloud": return "iCloud Drive › iosHWP"
        case "local": return "이 기기 › iosHWP"
        default: return url.deletingLastPathComponent().lastPathComponent + " › " + url.lastPathComponent
        }
    }

    static func currentKind() -> String {
        let c = choice ?? "icloud"
        let d = documents
        if d.path.contains("Mobile Documents") && c != "custom" { return "icloud" }
        return d.standardizedFileURL == local.standardizedFileURL ? "local" : c
    }

    static func info() -> [String: Any] {
        let d = documents, kind = currentKind()
        return ["kind": kind, "chosen": choice ?? "icloud", "path": d.path, "label": label(kind, d), "icloudAvailable": icloudAvailable,
                "memory": Double(ProcessInfo.processInfo.physicalMemory)]
    }

    /// change where the documents live; `copy`: the documents of the old place are copied into the new one (a name already
    /// there is left as it is). `parent`: the folder picked for "custom".
    static func set(kind: String, copy: Bool, parent: URL?, completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            func fail(_ m: String) { completion(.failure(NSError(domain: "iosHWP", code: 1, userInfo: [NSLocalizedDescriptionKey: m]))) }
            let target: URL
            switch kind {
            case "icloud":
                guard let d = icloudDocuments() else { fail("iCloud Drive를 쓸 수 없습니다. 설정 › Apple 계정 › iCloud › iCloud Drive를 켜 주세요."); return }
                target = d
            case "local": target = local
            case "custom":
                guard let p = parent, saveBookmark(p), let d = customDocuments() else { fail("그 폴더를 쓸 수 없습니다."); return }
                target = d
            default: fail("알 수 없는 위치"); return
            }
            let fm = FileManager.default, old = documents
            if copy, old.standardizedFileURL != target.standardizedFileURL {
                for item in (try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                    let dest = target.appendingPathComponent(item.lastPathComponent)
                    var err: NSError?
                    NSFileCoordinator().coordinate(readingItemAt: item, options: [], writingItemAt: dest, options: .forReplacing, error: &err) { src, dst in
                        if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
                    }
                }
            }
            setChoice(kind)
            writeMarker(kind == "local" ? nil : target)
            completion(.success(target))
        }
    }
}
