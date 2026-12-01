import UIKit
import WebKit
import ObjectiveC

extension WKWebView {
    /// The editor has its own 받아쓰기 (the app's mic button): the system's bar under a focused input — the 한/영 switch,
    /// the ^ v field arrows and the system mic — is not wanted. The arrows are WebKit's `inputAccessoryView`; the rest is the
    /// keyboard's shortcuts bar, filled from `inputAssistantItem`. WebKit's content view gets a subclass whose
    /// accessory view is nil, and the assistant groups are emptied.
    func hideSystemInputBar() {
        guard let content = scrollView.subviews.first(where: { String(describing: type(of: $0)).hasPrefix("WKContent") }) else { return }
        content.inputAssistantItem.leadingBarButtonGroups = []
        content.inputAssistantItem.trailingBarButtonGroups = []
        guard let base = object_getClass(content) else { return }
        let name = "\(NSStringFromClass(base))_iosHWPNoAccessory"
        var cls: AnyClass? = NSClassFromString(name)
        if cls == nil, let method = class_getInstanceMethod(base, #selector(getter: UIResponder.inputAccessoryView)),
           let new = objc_allocateClassPair(base, name, 0) {
            let block: @convention(block) (AnyObject) -> UIView? = { _ in nil }
            class_addMethod(new, #selector(getter: UIResponder.inputAccessoryView), imp_implementationWithBlock(block), method_getTypeEncoding(method))
            objc_registerClassPair(new)
            cls = new
        }
        if let cls, object_getClass(content) != cls { object_setClass(content, cls) }
    }
}
