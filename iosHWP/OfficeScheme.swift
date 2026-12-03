import UIKit
import WebKit

// The HWP editor is a web app (the 이음오피스 한글 editor, built by AllEditor: office/hwp). It runs in a WKWebView and
// speaks to the device through one custom scheme, the way AllEditor's Tauri app does (office.rs):
//   office://localhost/<file>                      the bundled web files (office/ folder of the app)
//   POST office://localhost/__ae/<plugin>/<method> JSON in, JSON out (AEFiles, AEShare, AEPick, AEPrint, AEApp, …)
//   genoffice-app://ui-fonts/<file>                 the UI font
// Documents live in the app's Documents folder (visible in the Files app).

enum Paths {
    /// where the documents are now (Storage.swift: iCloud Drive, this device, or a picked folder)
    static var documents: URL { Storage.documents }
    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iosHWP", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var bundleRoot: URL? { Bundle.main.resourceURL?.appendingPathComponent("office", isDirectory: true) }

    /// a relative path below `base`, refusing `..` and absolute paths
    static func join(_ base: URL, _ rel: String) -> URL? {
        var out = base
        for part in rel.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return nil }
            out.appendPathComponent(String(part))
        }
        return out
    }

    /// the folder of a kind of document (as AllEditor keeps them): HWP and HWPX apart
    static func kindFolder(_ ext: String) -> String? {
        switch ext.lowercased() { case "hwp": return "HWP"; case "hwpx": return "HWPX"; case "": return nil; default: return ext.uppercased() }
    }
}

/// what the web page asks of the app that only the app can do
protocol OfficeHostDelegate: AnyObject {
    func hostPickFolder(completion: @escaping (URL?) -> Void)
    func hostShare(name: String, data: Data, completion: @escaping (Error?) -> Void)
    func hostPickDocument(completion: @escaping (URL?) -> Void)
    func hostPrintPdf(_ data: Data, jobName: String, completion: @escaping (Bool, Error?) -> Void)
    func hostOpenURL(_ url: URL)
    func hostAiChanged()
    /// false while the editor's page is lost, being left, or in read-only view: no write reaches a file then
    func hostMayWrite() -> Bool
    /// the document this editor was opened on (its path as the editor knows it), nil for a new one
    func hostOpenDocument() -> String?
    /// the editor saved under another name (Save As) or renamed its document: the tab follows (path as the app writes it, "/Documents/…")
    func hostDocumentMoved(to path: String)
}

final class OfficeScheme: NSObject, WKURLSchemeHandler {
    weak var host: OfficeHostDelegate?
    private let lock = NSLock()
    private var stopped = Set<ObjectIdentifier>()
    private let queue = DispatchQueue(label: "iosHWP.scheme", qos: .userInitiated, attributes: .concurrent)

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        queue.async { [self] in
            let (status, mime, body) = handle(task.request)
            lock.lock(); let gone = stopped.remove(id) != nil; lock.unlock()
            if gone { return }
            guard let url = task.request.url else { return }
            let headers = ["Content-Type": mime, "Content-Length": String(body.count), "Access-Control-Allow-Origin": "*",
                           "Access-Control-Allow-Methods": "POST, OPTIONS", "Access-Control-Allow-Headers": "content-type", "Cache-Control": "no-cache"]
            let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            DispatchQueue.main.async {
                // a task stopped meanwhile must not be answered
                self.lock.lock(); let gone = self.stopped.remove(id) != nil; self.lock.unlock()
                if gone { return }
                task.didReceive(resp)
                task.didReceive(body)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        lock.lock(); stopped.insert(ObjectIdentifier(task)); lock.unlock()
    }

    // MARK: routing

    private func json(_ v: Any, status: Int = 200) -> (Int, String, Data) {
        (status, "application/json", (try? JSONSerialization.data(withJSONObject: v)) ?? Data("{}".utf8))
    }
    private func fail(_ msg: String) -> (Int, String, Data) { json(["error": msg], status: 500) }

    private func handle(_ req: URLRequest) -> (Int, String, Data) {
        guard let url = req.url else { return (400, "text/plain", Data()) }
        // the UI font scheme
        if url.scheme == "genoffice-app" {
            let host = url.host ?? ""
            let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let rel = host == "ui-fonts" ? "ui-fonts/\(path)" : path
            return rel.hasPrefix("ui-fonts/") ? staticFile(rel) : (404, "text/plain", Data())
        }
        let path = (url.path.removingPercentEncoding ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasPrefix("__ae/") {
            if req.httpMethod == "OPTIONS" { return (204, "text/plain", Data()) }
            return native(String(path.dropFirst(5)), url: url, body: body(of: req))
        }
        return staticFile(path)
    }

    private func body(of req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let s = req.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var out = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 65536)
        defer { buf.deallocate() }
        // read to the end (hasBytesAvailable can be false between chunks of a large body)
        while true {
            let n = s.read(buf, maxLength: 65536)
            if n <= 0 { break }
            out.append(buf, count: n)
        }
        return out
    }

    private func staticFile(_ rel: String) -> (Int, String, Data) {
        guard let root = Paths.bundleRoot else { return (404, "text/plain", Data("office suite not bundled".utf8)) }
        let r = rel.isEmpty || rel.hasSuffix("/") ? rel + "index.html" : rel
        guard let u = Paths.join(root, r), var d = try? Data(contentsOf: u, options: .mappedIfSafe) else {
            return (404, "text/plain", Data("not found: \(r)".utf8))
        }
        if r.hasPrefix("hwp/studio/assets/index-"), r.hasSuffix(".js") { d = StudioPatch.apply(d) }   // engine handle for the picture mask (PictureMask.swift)
        if r == "hwp/runtime.js" { d = BundlePatch.apply(d) }   // internet tools for the AI (InternetTools.swift)
        return (200, mime(u.pathExtension), d)
    }

    private func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "map": return "application/json"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "txt", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    // MARK: the native calls

    private func native(_ rest: String, url: URL, body: Data) -> (Int, String, Data) {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var q: [String: String] = [:]
        for i in comps?.queryItems ?? [] { q[i.name] = i.value ?? "" }
        let parts = rest.split(separator: "/", maxSplits: 1).map(String.init)
        let plugin = parts.first ?? "", method = parts.count > 1 ? parts[1] : ""

        // documents as raw bytes (no base64 or JSON around them)
        if plugin == "AEFiles", method == "readFileRaw" || method == "writeFileRaw" || method == "appendFileRaw" {
            guard let file = target(q["dir"] ?? "documents", q["path"] ?? "") else { return fail("Path escapes its folder") }
            do {
                switch method {
                case "readFileRaw":
                    if let o = q["offset"].flatMap(UInt64.init), let l = q["length"].flatMap(Int.init) {
                        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
                        try h.seek(toOffset: o)
                        return (200, "application/octet-stream", try h.read(upToCount: l) ?? Data())
                    }
                    return (200, "application/octet-stream", try coordRead(file))
                case "writeFileRaw":
                    try write(body, to: file)
                    return (200, "application/octet-stream", Data())
                default:
                    guard host?.hostMayWrite() != false else { return fail("지금은 이 문서를 저장하지 않습니다. 파일은 그대로 두었습니다.") }
                    guard let at = q["at"].flatMap(UInt64.init) else { return fail("append: no size") }
                    let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
                    guard size == at else { return fail("the file changed") }
                    let h = try FileHandle(forWritingTo: file); defer { try? h.close() }
                    try h.seekToEnd(); try h.write(contentsOf: body)
                    return (200, "application/octet-stream", Data())
                }
            } catch { return fail(error.localizedDescription) }
        }

        let args = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
        switch plugin {
        case "AEFiles": return files(method, args)
        case "AEHttp":
            guard method == "fetch" else { return fail("unknown AEHttp method \(method)") }
            guard let r = NetGuard.fetch(args) else { return json(["error": "the address cannot be fetched (internet tools are off, or not a public https address)"], status: 502) }
            return (r.status, r.mime, r.body)
        case "AEShare": return share(args)
        case "AEPick": return pick()
        case "AEPrint": return printPdf(method, args)
        case "AEApp":
            switch method {
            case "ping": return json(["native": "swift", "platform": "ios"])
            case "version":
                let info = Bundle.main.infoDictionary
                return json(["version": info?["CFBundleShortVersionString"] as? String ?? "1.0", "build": info?["CFBundleVersion"] as? String ?? "1"])
            case "openUrl":
                guard let s = args["url"] as? String, let u = URL(string: s), ["https", "http", "mailto"].contains(u.scheme ?? "") else { return fail("only http(s) and mailto links open outside the app") }
                DispatchQueue.main.async { self.host?.hostOpenURL(u) }
                return json([:])
            default: return fail("unknown AEApp method \(method)")
            }
        // the editors ask for these when they start; this app has no AI and no other storage place
        case "AEAi":
            switch method {
            case "get": return json(AIStore.snapshot())
            case "set":
                do { let snap = try AIStore.set(args); DispatchQueue.main.async { self.host?.hostAiChanged() }; return json(snap) } catch { return fail(error.localizedDescription) }
            case "export": return json(AIStore.export())
            default: return fail("unknown AEAi method \(method)")
            }
        case "AEStorage":
            switch method {
            case "info": return json(Storage.info())
            case "set":
                let kind = args["kind"] as? String ?? "", copy = args["copy"] as? Bool ?? false
                var parent: URL?
                if kind == "custom" {
                    parent = wait { done in self.host?.hostPickFolder(completion: { done($0) }) ?? done(nil) }
                    if parent == nil { return json(["canceled": true]) }
                }
                let sem = DispatchSemaphore(value: 0)
                var res: Result<URL, Error> = .failure(NSError(domain: "iosHWP", code: 1))
                Storage.set(kind: kind, copy: copy, parent: parent) { res = $0; sem.signal() }
                sem.wait()
                switch res {
                case .success(let u): return json(["ok": true, "path": u.path, "label": Storage.label(kind, u)])
                case .failure(let e): return fail(e.localizedDescription)
                }
            default: return fail("unknown AEStorage method \(method)")
            }
        // 받아쓰기 is the app's own mic button (HwpWebController)
        case "AEDictation": return json([:])
        default: return fail("unknown plugin \(plugin)")
        }
    }

    // iCloud and picked folders: reads and writes go through a file coordinator (iCloud sees one finished change); a file
    // iCloud has not downloaded is asked for first (its placeholder is ".<name>.icloud")
    private func coordRead(_ url: URL) throws -> Data {
        let fm = FileManager.default
        if Storage.coordinated || ExternalFiles.shared.isExternal(url) {
            if !fm.fileExists(atPath: url.path) {
                let ph = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
                if fm.fileExists(atPath: ph.path) { try? fm.startDownloadingUbiquitousItem(at: url) }
            }
            var err: NSError?, out: Data?, inner: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
                do { out = try Data(contentsOf: u, options: .mappedIfSafe) } catch { inner = error }
            }
            if let e = err ?? (inner as NSError?) { throw e }
            return out ?? Data()
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private func target(_ dir: String, _ rel: String) -> URL? {
        // a document kept at its original place
        if dir != "support", rel.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasPrefix(ExternalFiles.prefix) { return ExternalFiles.shared.resolve(rel) }
        return Paths.join(dir == "support" ? Paths.support : Paths.documents, rel)
    }

    private let writeLock = NSRecursiveLock()   // the writes of one editor reach the files one after the other, in the order they came

    // documents this editor may write over: the one it was opened on, and the ones it made or renamed itself
    private var owned = Set<String>()
    private func key(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
    /// the path a tab keeps for a document file ("/Documents/<below documents>" or "/Documents/_ext/<id>/<name>")
    private func tabPath(for file: URL) -> String? {
        if let id = ExternalFiles.shared.id(for: file) { return "/Documents/" + ExternalFiles.prefix + id + "/" + file.lastPathComponent }
        let docs = Paths.documents.standardizedFileURL.resolvingSymlinksInPath().path
        let p = file.standardizedFileURL.resolvingSymlinksInPath().path
        return p.hasPrefix(docs + "/") ? "/Documents/" + String(p.dropFirst(docs.count + 1)) : nil
    }
    private func ownDocuments() {
        if owned.isEmpty, let o = host?.hostOpenDocument(), let u = target("documents", o) { owned.insert(key(u)) }
    }

    private func write(_ data: Data, to file: URL) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        // "Save as" onto another document that already exists would replace it: refused (the open document itself is saved as always)
        ownDocuments()
        if Backup.isDocument(file), !owned.contains(key(file)), FileManager.default.fileExists(atPath: file.path),
           ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 0 {
            throw NSError(domain: "iosHWP", code: 3, userInfo: [NSLocalizedDescriptionKey: "같은 이름의 다른 문서가 이미 있어 덮어쓰지 않았습니다. 다른 이름으로 저장하세요."])
        }
        let isNewTarget = Backup.isDocument(file) && !owned.contains(key(file))
        defer {
            if Backup.isDocument(file), FileManager.default.fileExists(atPath: file.path) {
                owned.insert(key(file))
                if isNewTarget, let p = tabPath(for: file) { DispatchQueue.main.async { [weak self] in self?.host?.hostDocumentMoved(to: p) } }
            }
        }
        // a page that was lost, is being left, or is only shown (read-only) must not change a file: late bytes, or a blank page, would replace the document
        if host?.hostMayWrite() == false {
            throw NSError(domain: "iosHWP", code: 2, userInfo: [NSLocalizedDescriptionKey: "지금은 이 문서를 저장하지 않습니다(화면을 잃었거나 읽기 전용입니다). 파일은 그대로 두었습니다."])
        }
        // the original is saved first; if that fails the document is left untouched
        var original: Data?
        if Backup.isDocument(file), FileManager.default.fileExists(atPath: file.path) { original = try coordRead(file) }
        // a password-protected or 배포용 .hwp cannot be written back correctly: it is left as it is
        if file.pathExtension.lowercased() == "hwp", let o = original, let info = HwpInfo.inspect(o), info.protected {
            throw NSError(domain: "iosHWP", code: 1, userInfo: [NSLocalizedDescriptionKey: info.encrypted
                ? "암호가 걸린 문서는 저장할 수 없습니다. 원본은 그대로 두었습니다."
                : "배포용 문서는 저장할 수 없습니다. 원본은 그대로 두었습니다."])
        }
        try Backup.beforeOverwrite(file) { original }
        // put back what the editor's engine drops when it writes an .hwp (master pages, memos, unknown fields)
        var data = data
        if file.pathExtension.lowercased() == "hwp", let o = original { data = HwpFixes.apply(saved: data, original: o) }
        if ExternalFiles.shared.isExternal(file) {
            // in place, in the file's own format: only the file itself is within reach (not its folder), so no temp file beside it
            var err: NSError?, inner: Error?
            NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &err) { u in
                do { try data.write(to: u) } catch { inner = error }
            }
            if let e = err ?? (inner as NSError?) { throw e }
            return
        }
        if Storage.coordinated {
            var err: NSError?, inner: Error?
            NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &err) { u in
                do { try self.writeLocal(data, to: u) } catch { inner = error }
            }
            if let e = err ?? (inner as NSError?) { throw e }
            return
        }
        try writeLocal(data, to: file)
    }

    private func writeLocal(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // beside, then in place: a half-written document is never what the file holds
        let tmp = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).ae-tmp")
        try data.write(to: tmp)
        if fm.fileExists(atPath: file.path) { _ = try fm.replaceItemAt(file, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: file) }
    }

    private func files(_ method: String, _ args: [String: Any]) -> (Int, String, Data) {
        let dir = args["dir"] as? String ?? "documents"
        guard let file = target(dir, args["path"] as? String ?? "") else { return fail("Path escapes its folder") }
        let fm = FileManager.default
        do {
            switch method {
            case "readFile": return json(["data": try coordRead(file).base64EncodedString()])
            case "writeFile":
                guard let s = args["data"] as? String, let d = Data(base64Encoded: s) else { return fail("Invalid data") }
                try write(d, to: file)
                return json([:])
            case "rename":
                if ExternalFiles.shared.isExternal(file) { return fail("a document at its original place is renamed in the Files app") }
                guard let to = target(dir, args["to"] as? String ?? "") else { return fail("Path escapes its folder") }
                if fm.fileExists(atPath: to.path) { return fail("a file with that name already exists") }
                try fm.moveItem(at: file, to: to)
                writeLock.lock(); let wasOwn = owned.contains(key(file)); if wasOwn { owned.insert(key(to)) }; writeLock.unlock()
                if wasOwn, let p = tabPath(for: to) { DispatchQueue.main.async { [weak self] in self?.host?.hostDocumentMoved(to: p) } }
                return json([:])
            case "deleteFile":
                if ExternalFiles.shared.isExternal(file) { return fail("a document at its original place is deleted in the Files app") }
                try fm.removeItem(at: file)
                return json([:])
            case "readdir":
                var list: [[String: Any]] = []
                for u in (try? fm.contentsOfDirectory(at: file, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])) ?? [] {
                    var name = u.lastPathComponent
                    if name.hasSuffix(".ae-tmp") { continue }
                    // a file iCloud has not downloaded: listed under its own name, with no size yet
                    if name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > ".icloud".count + 1 {
                        name = String(name.dropFirst().dropLast(".icloud".count))
                        if list.contains(where: { ($0["name"] as? String) == name }) { continue }
                        try? fm.startDownloadingUbiquitousItem(at: file.appendingPathComponent(name))
                        list.append(["name": name, "type": "file", "size": 0, "mtime": 0, "cloud": true])
                        continue
                    }
                    if name.hasPrefix(".") { continue }
                    let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    list.append(["name": name, "type": v?.isDirectory == true ? "directory" : "file", "size": v?.fileSize ?? 0,
                                 "mtime": Int((v?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)])
                }
                return json(["files": list])
            default: return fail("unknown AEFiles method \(method)")
            }
        } catch { return fail(error.localizedDescription) }
    }

    // calls that wait for the person (a sheet, the picker): the request thread waits for the answer
    private func wait<T>(_ start: @escaping (@escaping (T) -> Void) -> Void) -> T {
        let sem = DispatchSemaphore(value: 0)
        var result: T!
        DispatchQueue.main.async { start { r in result = r; sem.signal() } }
        sem.wait()
        return result
    }

    private func share(_ args: [String: Any]) -> (Int, String, Data) {
        guard let s = args["data"] as? String, let d = Data(base64Encoded: s) else { return fail("data missing") }
        let name = (args["name"] as? String) ?? "document"
        let err: Error? = wait { done in self.host?.hostShare(name: name, data: d, completion: { done($0) }) ?? done(nil) }
        return err == nil ? json([:]) : fail(err!.localizedDescription)
    }

    private func pick() -> (Int, String, Data) {
        let picked: URL? = wait { done in self.host?.hostPickDocument(completion: { done($0) }) ?? done(nil) }
        guard let url = picked else { return json(["canceled": true]) }
        let fm = FileManager.default
        let docs = Paths.documents.standardizedFileURL.resolvingSymlinksInPath().path
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        if p.hasPrefix(docs + "/") { return json(["name": String(p.dropFirst(docs.count + 1)), "copied": false]) }
        // a file from elsewhere stays where it is: opened and saved in place (no copy, no conversion)
        guard let name = ExternalFiles.shared.register(url) else { return fail("cannot keep access to that file") }
        return json(["name": name, "copied": false])
    }

    private func printPdf(_ method: String, _ args: [String: Any]) -> (Int, String, Data) {
        guard method == "printPdf", let s = args["data"] as? String, let d = Data(base64Encoded: s) else { return fail("printing needs the system print dialog (printPdf)") }
        let name = (args["jobName"] as? String) ?? "iosHWP"
        let r: (Bool, Error?) = wait { done in self.host?.hostPrintPdf(d, jobName: name, completion: { ok, e in done((ok, e)) }) ?? done((false, nil)) }
        return r.1 == nil ? json(["completed": r.0]) : fail("Print failed: \(r.1!.localizedDescription)")
    }
}
