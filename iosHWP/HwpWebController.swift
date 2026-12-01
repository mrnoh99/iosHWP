import SwiftUI
import UIKit
import WebKit

/// the HWP editor (office/hwp, a web app) full screen in a WKWebView
final class HwpWebController: UIViewController, WKUIDelegate, WKNavigationDelegate, OfficeHostDelegate, UIDocumentPickerDelegate {
    private let url: URL
    private let scheme = OfficeScheme()
    private var webView: WKWebView!
    private var pickCompletion: ((URL?) -> Void)?
    var onClose: (() -> Void)?

    /// `open`: the document's path as the editor names it ("/Documents/HWPX/문서.hwpx"), nil for a new one;
    /// `imported`: a .hwp copied in from elsewhere (the editor saves it as .hwpx)
    init(open: String?, imported: Bool) {
        var c = URLComponents(string: "office://localhost/hwp/index.html")!
        var items: [URLQueryItem] = []
        if let open { items.append(URLQueryItem(name: "open", value: open)) }
        if imported { items.append(URLQueryItem(name: "import", value: "1")) }
        c.queryItems = items.isEmpty ? nil : items
        self.url = c.url!
        super.init(nibName: nil, bundle: nil)
        scheme.host = self
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(scheme, forURLScheme: "office")
        cfg.setURLSchemeHandler(scheme, forURLScheme: "genoffice-app")
        cfg.allowsInlineMediaPlayback = true
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.isOpaque = false
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        webView.load(URLRequest(url: url))
        // the app going to the background: the editor saves what is open (its own pagehide / visibility handlers)
    }

    // MARK: the editor's own home button goes back to the list

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = action.request.url, u.scheme == "office", action.targetFrame?.isMainFrame == true {
            let p = u.path
            if p == "/index.html" || p == "/" { decisionHandler(.cancel); onClose?(); return }
        }
        decisionHandler(.allow)
    }

    // MARK: alert / confirm / prompt (the editors use them for questions)

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler() })
        top().present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler(true) })
        top().present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "확인", style: .default) { [weak a] _ in completionHandler(a?.textFields?.first?.text) })
        top().present(a, animated: true)
    }

    private func top() -> UIViewController {
        var t: UIViewController = self
        while let p = t.presentedViewController { t = p }
        return t
    }

    // MARK: OfficeHostDelegate

    func hostShare(name: String, data: Data, completion: @escaping (Error?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent(name)
            try data.write(to: f)
            let vc = UIActivityViewController(activityItems: [f], applicationActivities: nil)
            vc.completionWithItemsHandler = { _, _, _, _ in completion(nil); try? FileManager.default.removeItem(at: dir) }
            vc.popoverPresentationController?.sourceView = view
            vc.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            top().present(vc, animated: true)
        } catch { completion(error) }
    }

    func hostPickDocument(completion: @escaping (URL?) -> Void) {
        pickCompletion = completion
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.delegate = self
        picker.directoryURL = Paths.documents
        top().present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { pickCompletion?(urls.first); pickCompletion = nil }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { pickCompletion?(nil); pickCompletion = nil }

    func hostPrintPdf(_ data: Data, jobName: String, completion: @escaping (Bool, Error?) -> Void) {
        let ctl = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = jobName
        ctl.printInfo = info
        ctl.printingItem = data
        let done: UIPrintInteractionController.CompletionHandler = { _, completed, error in completion(completed, error) }
        if UIDevice.current.userInterfaceIdiom == .pad {
            ctl.present(from: CGRect(x: view.bounds.midX - 1, y: view.bounds.midY - 1, width: 2, height: 2), in: view, animated: true, completionHandler: done)
        } else {
            ctl.present(animated: true, completionHandler: done)
        }
    }

    func hostOpenURL(_ url: URL) { UIApplication.shared.open(url) }
}

/// the editor as a SwiftUI view
struct HwpScreen: UIViewControllerRepresentable {
    let open: String?
    let imported: Bool
    let onClose: () -> Void
    func makeUIViewController(context: Context) -> HwpWebController {
        let c = HwpWebController(open: open, imported: imported)
        c.onClose = onClose
        return c
    }
    func updateUIViewController(_ vc: HwpWebController, context: Context) {}
}
