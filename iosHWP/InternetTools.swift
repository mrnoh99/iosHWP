import Foundation

/// The AI's internet tools (web search, reading a page): the editor bundle holds the tools themselves; the app lets them run.
///  · BundlePatch — the bundle answers "are internet tools on?" with a fixed false (AllEditor's shell shim), and has no
///    handler for "may the AI open these addresses?": while serving hwp/runtime.js the one place that says so is
///    replaced by an answer from the app's setting (AIStore.internetTools) and a native question. The files in office/
///    stay as they are; if the text to replace is not in the bundle any more nothing is changed.
///  · NetGuard — the page cannot fetch other sites itself (CORS), so the app does it (https, public addresses only).

enum BundlePatch {
    private static let lock = NSLock()
    private static var cache: Data?
    static let anchor = #"t("ai:internet-tools",()=>!1)"#
    static let replacement = #"t("ai:internet-tools",()=>globalThis.__iosInternetTools===!0),t("ai:confirm-addresses",async(e,a)=>typeof globalThis.__iosConfirmAddresses=="function"?globalThis.__iosConfirmAddresses(a&&a.tool,a&&a.addresses):!1),t("generate-editor:open-for-current-tab",async()=>{try{window.webkit.messageHandlers.iosHWP.postMessage({action:"generate"});return{ok:!0}}catch(e){return{ok:!1,reason:"unavailable"}}})"#

    static func apply(_ data: Data) -> Data {
        lock.lock(); defer { lock.unlock() }
        if let c = cache { return c }
        guard let r = data.range(of: Data(anchor.utf8)) else { return data }   // a changed bundle: left as it is
        var d = data
        d.replaceSubrange(r, with: Data(replacement.utf8))
        cache = d
        return d
    }
}

enum NetGuard {
    /// a host that is not on the public internet (this device, the home network): the AI may not reach it
    static func isPrivate(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") || host.hasSuffix(".lan") || host.hasSuffix(".home") { return true }
        if host.contains(":") { return host == "::1" || host == "::" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80") || host.hasPrefix("::ffff:") }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) {
            let (a, b) = (parts[0], parts[1])
            return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 100 && (64...127).contains(b)) || a >= 224
        }
        return !host.contains(".")   // a bare name ("printer") is on the local network
    }

    /// redirects stay on public https addresses
    final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let u = request.url, u.scheme == "https", let h = u.host, !NetGuard.isPrivate(h) { completionHandler(request) } else { completionHandler(nil) }
        }
    }

    static let maxBytes = 8 * 1024 * 1024

    /// the app's own fetch for the page: `args` = {url, method, headers, body}
    static func fetch(_ a: [String: Any]) -> (status: Int, mime: String, body: Data)? {
        guard AIStore.enabled, AIStore.internetTools,
              let s = a["url"] as? String, let url = URL(string: s), url.scheme == "https", let host = url.host, !isPrivate(host) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 25)
        let method = (a["method"] as? String ?? "GET").uppercased()
        req.httpMethod = method
        for (k, v) in (a["headers"] as? [String: Any]) ?? [:] where !["host", "content-length", "origin", "referer", "cookie"].contains(k.lowercased()) {
            req.setValue("\(v)", forHTTPHeaderField: k)
        }
        if let b = a["body"] as? String, method != "GET", method != "HEAD" { req.httpBody = Data(b.utf8) }
        let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let sem = DispatchSemaphore(value: 0)
        var result: (Data?, URLResponse?, Error?) = (nil, nil, nil)
        session.dataTask(with: req) { d, r, e in result = (d, r, e); sem.signal() }.resume()
        sem.wait()
        guard let http = result.1 as? HTTPURLResponse, let data = result.0 else { return nil }
        return (http.statusCode, http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream", data.count > maxBytes ? data.prefix(maxBytes) : data)
    }
}
