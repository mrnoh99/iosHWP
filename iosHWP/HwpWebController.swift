import SwiftUI
import UIKit
import WebKit

/// the HWP editor (office/hwp, a web app) full screen in a WKWebView
final class HwpWebController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, OfficeHostDelegate, UIDocumentPickerDelegate {
    private var url: URL
    private let scheme = OfficeScheme()
    private var webView: WKWebView!
    private var pickCompletion: ((URL?) -> Void)?
    private var pickIsFolder = false
    // 받아쓰기: the mic button, the words as they come, the text put in at the cursor when listening ends
    private let mic = UIButton(type: .system)
    private let live = UILabel()
    private var listening = false
    private var promptSent = false
    var onClose: (() -> Void)?
    /// the chip "다른 문서로 만들기" was pressed in this editor
    var onGenerate: (() -> Void)?
    /// what the AI is asked to do with this document as soon as the page is ready (nil: nothing)
    private let autoPrompt: String?

    /// `open`: the document's path as the editor names it ("/Documents/HWPX/문서.hwpx", or "/Documents/_ext/<id>/문서.hwp"
    /// for a file at its original place), nil for a new one. A .hwp is saved as .hwp, a .hwpx as .hwpx.
    private static func makeURL(open: String?) -> URL {
        var c = URLComponents(string: "office://localhost/hwp/index.html")!
        if let open { c.queryItems = [URLQueryItem(name: "open", value: open)] }
        return c.url!
    }

    init(open: String?, prompt: String? = nil) {
        self.autoPrompt = prompt
        self.url = HwpWebController.makeURL(open: open)
        super.init(nibName: nil, bundle: nil)
        scheme.host = self
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let cfg = WKWebViewConfiguration()
        // the editor's "AI settings" link posts ae-open-settings to its parent (itself, here): the app's settings open
        let ucc = WKUserContentController()
        ucc.add(self, name: "iosHWP")
        ucc.addUserScript(WKUserScript(source: "window.addEventListener('message',function(e){var d=e.data;if(d&&d.type==='ae-open-settings'){window.webkit.messageHandlers.iosHWP.postMessage({action:'settings'})}})", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // the editor's own round ⌂ button (bottom left, over the AI panel's input): the home tab replaces it
        ucc.addUserScript(WKUserScript(source: "(function(){var s=document.createElement('style');s.textContent='#ae-home{display:none!important}';(document.head||document.documentElement).appendChild(s)})()", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // 복사: navigator.clipboard does not exist on a custom-scheme page, so the editor's copy buttons (AI replies, the
        // editor's clipboard) did nothing: it is given one that sets the system pasteboard.
        ucc.addUserScript(WKUserScript(source: HwpWebController.clipboardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // AI off by default, and a question before document content is sent to an AI service (AIGuard.swift)
        ucc.addUserScript(WKUserScript(source: AIGuard.source(enabled: AIStore.enabled, internet: AIStore.internetTools), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc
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
        webView.hideSystemInputBar()   // no 한/영 · ^ v · mic bar of the system: the app has its own mic
        buildMic()
        webView.load(URLRequest(url: url))
        NotificationCenter.default.addObserver(self, selector: #selector(aiChanged), name: .aiChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storageChanged), name: .storageChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leavingApp), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leavingApp), name: UIApplication.didEnterBackgroundNotification, object: nil)
        // the app going to the background: the editor saves what is open (its own pagehide / visibility handlers)
    }

    static let clipboardScript = """
    (function(){
      var post=function(a){try{window.webkit.messageHandlers.iosHWP.postMessage(a)}catch(e){}};
      var c=navigator.clipboard;
      if(!c||typeof c.writeText!=='function'||!window.isSecureContext){
        var shim={
          writeText:function(t){post({action:'copy',text:String(t)});return Promise.resolve()},
          readText:function(){return Promise.reject(new DOMException('not available','NotAllowedError'))}
        };
        try{Object.defineProperty(navigator,'clipboard',{value:shim,configurable:true})}catch(e){}
      }
    })();
    """

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any] else { return }
        if (m["action"] as? String) == "generate" { onGenerate?(); return }
        if (m["action"] as? String) == "copy" {
            if let t = m["text"] as? String { UIPasteboard.general.string = t }
            return
        }
        guard (m["action"] as? String) == "settings" else { return }
        let host = UIHostingController(rootView: SettingsView { [weak self] in self?.dismiss(animated: true) })
        top().present(host, animated: true)
    }

    @objc private func aiChanged() {
        webView.evaluateJavaScript("window.__iosAiEnabled&&window.__iosAiEnabled(\(AIStore.enabled));window.__iosInternetTools=\(AIStore.internetTools);window.__aeAiRefresh&&window.__aeAiRefresh()", completionHandler: nil)
    }
    /// the documents moved: the editor reads its folders again
    /// the app goes to the background or is switched away: let the editor write pending edits now, and keep the
    /// process alive a few seconds so the (asynchronous) save reaches the file.
    @objc private func leavingApp() {
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "iosHWP.save") {
            UIApplication.shared.endBackgroundTask(task); task = .invalid
        }
        webView.evaluateJavaScript("window.__aeFlush&&window.__aeFlush();window.__aeFlushInk&&window.__aeFlushInk();0", completionHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
        }
    }

    @objc private func storageChanged() { webView.reload() }
    func hostAiChanged() { aiChanged() }

    // MARK: renaming the open document (the tab's long press)

    /// leaves the editor page: its own pagehide handlers write what it has to the file (best effort) while the file is
    /// still where it was
    func detach() { webView.load(URLRequest(url: URL(string: "about:blank")!)) }

    /// opens the (renamed) document in this editor again
    func reopen(path: String) {
        url = HwpWebController.makeURL(open: path)
        promptSent = true
        webView.load(URLRequest(url: url))
    }

    // MARK: 받아쓰기

    private func buildMic() {
        var c = UIButton.Configuration.filled()
        c.image = UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        c.cornerStyle = .capsule
        c.baseBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.92)
        c.baseForegroundColor = .white
        mic.configuration = c
        mic.accessibilityLabel = "받아쓰기"
        mic.translatesAutoresizingMaskIntoConstraints = false
        mic.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        live.translatesAutoresizingMaskIntoConstraints = false
        live.numberOfLines = 3
        live.font = .systemFont(ofSize: 15)
        live.textColor = .white
        live.backgroundColor = UIColor(white: 0, alpha: 0.7)
        live.layer.cornerRadius = 10
        live.layer.masksToBounds = true
        live.isHidden = true
        view.addSubview(mic); view.addSubview(live)
        NSLayoutConstraint.activate([
            mic.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            mic.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
            mic.widthAnchor.constraint(equalToConstant: 52), mic.heightAnchor.constraint(equalToConstant: 52),
            live.trailingAnchor.constraint(equalTo: mic.leadingAnchor, constant: -8),
            live.centerYAnchor.constraint(equalTo: mic.centerYAnchor),
            live.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            live.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
        ])
    }

    @objc private func micTapped() {
        if listening { AEDictation.shared.stop(); return } // the last words come as final
        AEDictation.shared.nativeListener = { [weak self] text, final in
            guard let self else { return }
            self.live.isHidden = text.isEmpty && !final
            self.live.text = "  " + text + "  "
            if final { self.endListening(text) }
        }
        let lang = Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en-US" : "ko-KR"
        AEDictation.shared.start(lang: lang) { [weak self] err in
            guard let self else { return }
            if let err {
                AEDictation.shared.nativeListener = nil
                let a = UIAlertController(title: "받아쓰기를 시작하지 못했습니다", message: err == "mic-denied" || err == "speech-denied" ? "설정 › iosHWP 에서 마이크와 음성 인식을 허용해 주세요." : err, preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "확인", style: .default))
                self.top().present(a, animated: true)
                return
            }
            self.listening = true
            self.mic.configuration?.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.92)
            self.mic.configuration?.image = UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        }
    }

    private func endListening(_ text: String) {
        listening = false
        AEDictation.shared.nativeListener = nil
        mic.configuration?.baseBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.92)
        mic.configuration?.image = UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        live.isHidden = true
        guard !text.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["type": "ae-dictation-insert", "text": text]), let json = String(data: data, encoding: .utf8) else { return }
        // the page puts it where the cursor is (the field focused, else the one focused last)
        webView.evaluateJavaScript("window.postMessage(\(json),'*')", completionHandler: nil)
    }

    // MARK: the editor's own home button goes back to the list

    /// "다른 문서로 만들기": the instruction is put into the AI panel and sent, once the page has its composer
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let prompt = autoPrompt, !promptSent else { return }
        promptSent = true
        let arg = (try? JSONSerialization.data(withJSONObject: [prompt])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        let js = """
        (function(prompt){
          var tries=0, sent=false;
          function box(){ return document.querySelector('.ai-input-box textarea'); }
          function go(){
            var ta=box();
            if(!ta){ if(++tries<120) setTimeout(go,500); return; }
            if(tries<4){ tries=4; setTimeout(go,1500); return; }   // the document and the AI settings are still loading
            var set=Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value').set;
            set.call(ta,prompt); ta.dispatchEvent(new Event('input',{bubbles:true}));
            var n=0;
            (function click(){
              var b=document.querySelector('.ai-send-btn:not(.ai-stop-btn)');
              if(b&&!b.disabled){ b.click(); sent=true; return; }
              if(++n<20) setTimeout(click,300);
            })();
          }
          go();
        })(\(arg)[0]);
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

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

    func hostPickFolder(completion: @escaping (URL?) -> Void) {
        pickCompletion = completion
        pickIsFolder = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        top().present(picker, animated: true)
    }

    func hostPickDocument(completion: @escaping (URL?) -> Void) {
        pickCompletion = completion
        pickIsFolder = false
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
    var prompt: String? = nil
    var onGenerate: (() -> Void)? = nil
    var tabID: UUID? = nil
    let onClose: () -> Void
    func makeUIViewController(context: Context) -> HwpWebController {
        let c = HwpWebController(open: open, prompt: prompt)
        if let tabID { EditorHub.shared.register(tabID, c) }
        c.onClose = onClose
        c.onGenerate = onGenerate
        return c
    }
    func updateUIViewController(_ vc: HwpWebController, context: Context) {}
}

extension Notification.Name {
    static let aiChanged = Notification.Name("iosHWP.aiChanged")
    static let storageChanged = Notification.Name("iosHWP.storageChanged")
}

/// the editor of each tab, so the app can ask one of them to leave its page or open another document
final class EditorHub {
    static let shared = EditorHub()
    private struct Ref { weak var controller: HwpWebController? }
    private var map: [UUID: Ref] = [:]
    func register(_ id: UUID, _ c: HwpWebController) { map[id] = Ref(controller: c) }
    func controller(for id: UUID) -> HwpWebController? { map[id]?.controller }
}
