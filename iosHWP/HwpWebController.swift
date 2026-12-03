import SwiftUI
import UIKit
import WebKit

/// the HWP editor (office/hwp, a web app) full screen in a WKWebView
/// whether the editor's page may write its document: closed while the page is lost, being left (rename), or read-only
final class WriteGate {
    private let l = NSLock()
    private var _lost = false, _left = false, _readOnly = false
    var open: Bool { l.lock(); defer { l.unlock() }; return !(_lost || _left || _readOnly) }
    var lost: Bool { get { l.lock(); defer { l.unlock() }; return _lost } set { l.lock(); _lost = newValue; l.unlock() } }
    var left: Bool { get { l.lock(); defer { l.unlock() }; return _left } set { l.lock(); _left = newValue; l.unlock() } }
    var readOnly: Bool { get { l.lock(); defer { l.unlock() }; return _readOnly } set { l.lock(); _readOnly = newValue; l.unlock() } }
}

final class HwpWebController: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, UIEditMenuInteractionDelegate, OfficeHostDelegate, UIDocumentPickerDelegate {
    private var url: URL
    private let scheme = OfficeScheme()
    private var webView: WKWebView!
    private var pickCompletion: ((URL?) -> Void)?
    private var pickIsFolder = false
    // 받아쓰기: the mic button, the words as they come, the text put in at the cursor when listening ends
    private let mic = UIButton(type: .system)
    private let live = UILabel()
    private var listening = false
    private var editMenu: UIEditMenuInteraction?
    private var menuFrame: WKFrameInfo?
    private var menuOnPage = true       // the menu was opened on the document (the editor) or on other text / a field
    var onClose: (() -> Void)?
    /// the chip "다른 문서로 만들기" was pressed in this editor
    var onGenerate: (() -> Void)?
    let gate = WriteGate()
    private var lostView: UIView?
    /// read-only view changed (the tab bar shows it)
    var onReadOnlyChanged: ((Bool) -> Void)?

    /// `open`: the document's path as the editor names it ("/Documents/HWPX/문서.hwpx", or "/Documents/_ext/<id>/문서.hwp"
    /// for a file at its original place), nil for a new one. A .hwp is saved as .hwp, a .hwpx as .hwpx.
    private static func makeURL(open: String?) -> URL {
        var c = URLComponents(string: "office://localhost/hwp/index.html")!
        if let open { c.queryItems = [URLQueryItem(name: "open", value: open)] }
        return c.url!
    }

    let openPath: String?
    private lazy var webBottom: NSLayoutConstraint = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    var onPathChange: ((String) -> Void)?
    private var keyboardUp = false
    private var offsetWatch: NSKeyValueObservation?
    init(open: String?) {
        self.openPath = open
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
        ucc.addScriptMessageHandler(self, contentWorld: .page, name: "iosHWPAsync")   // calls that answer (paste)
        ucc.addUserScript(WKUserScript(source: "window.addEventListener('message',function(e){var d=e.data;if(d&&d.type==='ae-open-settings'){window.webkit.messageHandlers.iosHWP.postMessage({action:'settings'})}})", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // the editor's own round ⌂ button (bottom left, over the AI panel's input): the home tab replaces it
        ucc.addUserScript(WKUserScript(source: "(function(){var s=document.createElement('style');s.textContent='#ae-home{display:none!important}';(document.head||document.documentElement).appendChild(s)})()", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // Dark document pages are the canvases turned with a CSS filter (ae-doc-dark). A page that has pictures gets a <div> layer with the
        // white paper under a transparent canvas: the filter does not reach that div, so the page stayed white and only the text turned light
        // (unreadable). The layer's paper is made as dark as the filtered paper is (a photo keeps its own colours); so is a page that is still
        // being drawn (.page-placeholder).
        ucc.addUserScript(WKUserScript(source: "(function(){var s=document.createElement('style');s.textContent='html.ae-doc-dark #scroll-content div[data-rhwp-flow-image-page],html.ae-doc-dark #scroll-content .page-placeholder{background:#1a1a1a!important}';(document.head||document.documentElement).appendChild(s)})()", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // 복사: navigator.clipboard does not exist on a custom-scheme page, so the editor's copy buttons (AI replies, the
        // editor's clipboard) did nothing: it is given one that sets the system pasteboard.
        ucc.addUserScript(WKUserScript(source: HwpWebController.clipboardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // 그림 마스크 (Keynote 방식 사각형 틀)
        ucc.addUserScript(WKUserScript(source: PictureMask.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: TableSheet.script, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        // Apple Pencil works as a mouse on the page
        ucc.addUserScript(WKUserScript(source: HwpWebController.pencilScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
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
            webBottom,
        ])
        // the on-screen keyboard: the page is made shorter instead of being pushed up, so the editor's header stays where it is
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        offsetWatch = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            guard let self, self.keyboardUp, sv.contentOffset != .zero, !sv.isDragging, !sv.isZooming, sv.zoomScale <= 1.001 else { return }
            sv.contentOffset = .zero   // WebKit scrolls the page itself to the focused field: put back
        }
        let menu = UIEditMenuInteraction(delegate: self)
        webView.addInteraction(menu)
        editMenu = menu
        webView.hideSystemInputBar()   // no 한/영 · ^ v · mic bar of the system: the app has its own mic
        buildMic()
        webView.load(URLRequest(url: url))
        NotificationCenter.default.addObserver(self, selector: #selector(aiChanged), name: .aiChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(storageChanged), name: .storageChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leavingApp), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(leavingApp), name: UIApplication.didEnterBackgroundNotification, object: nil)
        // the app going to the background: the editor saves what is open (its own pagehide / visibility handlers)
    }

    /// Apple Pencil as a mouse. The editor takes its input from mouse events; iOS makes them only for a tap, never for a
    /// drag, and makes the Pencil scroll. So:
    ///  · on the page (#scroll-container, the rulers): a Pencil touch becomes mousedown / mousemove / mouseup / click (dblclick). The press
    ///    is held back for half a second: a still Pencil that is held shows the app's edit menu (a mouse's right click) with the selection
    ///    kept; a tap or a drag sends the press at once. The Pencil's pointer events say "mouse".
    ///  · elsewhere (the AI panel, text fields): a drag over text selects it as a mouse does, a held Pencil shows the menu, two taps select
    ///    the word; a plain tap is left to the system (focus, caret). Buttons, links and the tool areas are left alone.
    /// Fingers are not touched: they scroll, and the system's own menus are theirs.
    static let pencilScript = """
    (function(){
      if(window.__iosPencil) return; window.__iosPencil=true;
      var post=function(a){try{window.webkit.messageHandlers.iosHWP.postMessage(a)}catch(_){}};
      var log=function(m){post({action:'log',text:String(m)})};
      function absPt(x,y){ var w=window; try{ while(w!==w.top&&w.frameElement){ var r=w.frameElement.getBoundingClientRect(); x+=r.left; y+=r.top; w=w.parent } }catch(_){} return [x,y]; }
      function menuAt(x,y,ctx){ var p=absPt(x,y); post({action:'editmenu',x:p[0],y:p[1],ctx:ctx}) }
      function descr(el){ return el?((el.tagName||'?').toLowerCase()+(el.id?'#'+el.id:'')):'-' }
      // the pointer events of the Pencil are those of a mouse (the rulers' pins only start for a mouse)
      ['pointerdown','pointermove','pointerup','pointercancel'].forEach(function(n){
        window.addEventListener(n,function(e){
          if(e.pointerType==='pen'){ try{ e.__iosPen=true; Object.defineProperty(e,'pointerType',{value:'mouse'}) }catch(_){} }
        },true);
      });
      var cur=null, dom=null, last={t:0,x:0,y:0,n:0}, domLast={t:0,x:0,y:0}, hover=null;
      function at(x,y){ return document.elementFromPoint(x,y)||document.body; }
      function fire(type,el,t,buttons,detail){
        var ev=new MouseEvent(type,{bubbles:true,cancelable:true,composed:true,view:window,clientX:t.clientX,clientY:t.clientY,
          screenX:t.screenX,screenY:t.screenY,button:0,buttons:buttons,detail:detail||1});
        el.dispatchEvent(ev); return ev;
      }
      function pt(c){ return {clientX:c.x,clientY:c.y,screenX:c.sx,screenY:c.sy}; }
      // a picture placed by dragging keeps the picture's own proportions: the end of the drag is moved so that the box fits inside what was
      // dragged (the editor sizes the picture by the box and would stretch it). window.__iosAspect = width / height of the chosen file.
      function fitDrag(c,t){
        var r=window.__iosAspect; if(!r||!c||!c.placing||!c.moved) return t;
        var dx=t.clientX-c.x, dy=t.clientY-c.y, W=Math.min(Math.abs(dx),Math.abs(dy)*r), H=W/r;
        return {clientX:c.x+(dx<0?-W:W),clientY:c.y+(dy<0?-H:H),screenX:t.screenX,screenY:t.screenY};
      }
      function inEditor(el){ return !!(el&&el.closest&&el.closest('canvas, #scroll-container')) }
      function interactive(el){
        return !!(el&&el.closest&&el.closest('button, a, select, summary, [role=button], .tb-btn, #menu-bar, #icon-toolbar, #style-bar, #ae-ribbon, .ae-sub-pop, .menu-dropdown, #ae-ai-toggle'));
      }
      function fieldOf(el){ return el&&el.closest?el.closest('textarea, input[type=text], input[type=search], input:not([type])'):null }
      // hover: the Pencil held just above the screen (no contact) moves the mouse pointer: the editor's pointer logic
      // (the cursor over a handle, what is under it) follows it
      window.addEventListener('pointermove',function(e){
        if(!e.__iosPen||e.buttons!==0||cur) return;
        var first=!hover; hover={x:e.clientX,y:e.clientY,sx:e.screenX,sy:e.screenY};
        if(!first) return;
        requestAnimationFrame(function(){
          var h=hover; hover=null; if(!h||cur) return;
          var el=at(h.x,h.y);
          if(!inEditor(el)||document.querySelector('.pdf-page')) return;
          fire('mousemove',el,{clientX:h.x,clientY:h.y,screenX:h.sx,screenY:h.sy},0,0);
        });
      },true);
      function stylus(list){ for(var i=0;i<list.length;i++){ if(list[i].touchType==='stylus') return list[i]; } return null; }
      function find(list,id){ for(var i=0;i<list.length;i++){ if(list[i].identifier===id) return list[i]; } return null; }

      // ---- the page ------------------------------------------------------------------------------------------------------
      function press(){ if(!cur||cur.down) return; cur.down=true; fire('mousedown',cur.el,pt(cur),1,cur.n); }
      function startEditor(e,t,el){
        e.preventDefault();
        var now=Date.now(), near=Math.abs(t.clientX-last.x)<12&&Math.abs(t.clientY-last.y)<12&&now-last.t<400;
        var n=near?last.n+1:1;
        // the editor waiting for a picture / text box / shape to be placed shows a crosshair: there the press goes at once (a pen that
        // rests a moment to aim must not get a menu instead), and a double tap is two presses, not a word
        var sc=document.getElementById('scroll-container');
        var placing=!!(sc&&sc.style&&sc.style.cursor==='crosshair');
        cur={id:t.identifier,x:t.clientX,y:t.clientY,sx:t.screenX,sy:t.screenY,moved:false,n:n,el:at(t.clientX,t.clientY),down:false,held:false,released:false,placing:placing};
        log('Pencil 눌림: '+descr(cur.el)+' '+Math.round(t.clientX)+','+Math.round(t.clientY)+' 횟수 '+n+(placing?' [배치 모드]':''));
        if(placing){ press(); return; }
        // held still: the menu (a right click), the selection kept; with nothing selected the caret goes under the pen first
        cur.timer=setTimeout(function(){
          if(!cur||cur.down||cur.moved) return;
          cur.held=true;
          var sel=window.__iosProbe?window.__iosProbe():-1;
          if(sel<=0){ press(); fire('mouseup',cur.el,pt(cur),0,cur.n); cur.released=true; }
          log('Pencil 길게 누름: 메뉴 (선택 글자수 '+sel+')');
          menuAt(cur.x,cur.y,'editor');
        },500);
      }
      function editorEnd(e,cancelled){
        var t=find(e.changedTouches,cur.id); if(!t) return;
        e.preventDefault();
        clearTimeout(cur.timer);
        var c=cur; cur=null;
        if(c.held){ if(c.down&&!c.released) fire('mouseup',at(t.clientX,t.clientY),t,0,c.n); return; }   // the menu is up: no click
        if(!c.down){ c.down=true; fire('mousedown',c.el,pt(c),1,c.n); }
        var el=at(t.clientX,t.clientY);
        fire('mouseup',el,fitDrag(c,t),0,c.n);
        if(!cancelled&&!c.moved){
          fire('click',el,t,0,c.n);
          if(c.n===2&&!c.placing){ fire('dblclick',el,t,0,2); var wx=t.clientX, wy=t.clientY; if(window.__iosSelectWord) setTimeout(function(){ window.__iosSelectWord(wx,wy) },60); }   // a double tap selects the word
          last={t:Date.now(),x:t.clientX,y:t.clientY,n:c.n>=3?0:c.n};
        } else { last={t:0,x:0,y:0,n:0}; }
        var upX=t.clientX, upY=t.clientY;
        setTimeout(function(){   // for 설정 › 진단: is something selected now? and, as on iOS, the edit menu comes where the selection was made
          try{ var n=window.__iosProbe?window.__iosProbe():-2;
            log('Pencil 뗌: 끌기='+c.moved+(c.n>1?' 횟수 '+c.n:'')+(c.placing?' [배치 모드]':'')+' → 선택 글자수 '+n);
            if(n>0&&(c.moved||c.n>=2)&&!c.placing) menuAt(upX,upY,'editor');
          }catch(_){}
        },200);
      }

      // ---- the rest of the page: the AI panel, text fields ----------------------------------------------------------------
      function startDom(t,el){
        dom={id:t.identifier,x:t.clientX,y:t.clientY,moved:false,held:false,sel:false,field:fieldOf(el)};
        dom.timer=setTimeout(function(){
          if(!dom||dom.moved) return;
          dom.held=true;
          if(dom.field){ try{ dom.field.focus() }catch(_){} }
          log('Pencil 길게 누름(글·입력창): '+descr(el));
          menuAt(dom.x,dom.y,'dom');
        },500);
      }
      function selectWordDom(d,x,y){
        if(d.field){
          var f=d.field, v=String(f.value||''), pos=f.selectionStart;
          if(typeof pos!=='number') return false;
          var i=pos, j=pos; while(i>0&&/\\S/.test(v.charAt(i-1))) i--; while(j<v.length&&/\\S/.test(v.charAt(j))) j++;
          if(j<=i) return false; f.setSelectionRange(i,j); return true;
        }
        var r=document.caretRangeFromPoint?document.caretRangeFromPoint(x,y):null; if(!r) return false;
        var s=window.getSelection(); s.removeAllRanges(); s.collapse(r.startContainer,r.startOffset);
        try{ s.modify('move','backward','word'); s.modify('extend','forward','word'); }catch(_){ return false }
        return !s.isCollapsed;
      }
      function domEnd(e){
        var t=find(e.changedTouches,dom.id); if(!t) return;
        clearTimeout(dom.timer);
        var d=dom; dom=null;
        if(d.held) return;
        var x=t.clientX, y=t.clientY;
        if(d.sel){ var s=window.getSelection(); if(s&&!s.isCollapsed){ log('Pencil 끌기(글) 선택 '+String(s).length+'자'); menuAt(x,y,'dom'); } return; }
        if(d.moved) return;
        var now=Date.now(), near=Math.abs(x-domLast.x)<14&&Math.abs(y-domLast.y)<14&&now-domLast.t<400;
        domLast={t:near?0:now,x:x,y:y};
        if(near){ setTimeout(function(){ if(selectWordDom(d,x,y)){ log('Pencil 두 번 탭(글·입력창): 낱말 선택'); menuAt(x,y,'dom'); } },120); }
      }

      document.addEventListener('touchstart',function(e){
        if(cur||dom) return;
        var t=stylus(e.changedTouches); if(!t) return;
        if(document.querySelector('.pdf-page')) return;             // the PDF pen is left alone
        var el=e.target;
        if(inEditor(el)) return startEditor(e,t,el);
        if(interactive(el)) return;
        startDom(t,el);                                              // not prevented: a tap keeps its system behaviour
      },{capture:true,passive:false});
      document.addEventListener('touchmove',function(e){
        if(cur){
          var t=find(e.changedTouches,cur.id); if(!t) return;
          e.preventDefault();
          if(cur.held) return;
          var th=cur.placing?24:6;   // placing a picture: a small tremor is a tap (the editor takes any move as a drag, and then the picture is only 10 px)
          if(!cur.moved&&(Math.abs(t.clientX-cur.x)>=th||Math.abs(t.clientY-cur.y)>=th)){ cur.moved=true; clearTimeout(cur.timer); press(); }
          if(cur.moved) fire('mousemove',at(t.clientX,t.clientY),fitDrag(cur,t),1,0);
          return;
        }
        if(dom){
          var u=find(e.changedTouches,dom.id); if(!u||dom.held) return;
          if(!dom.moved&&Math.abs(u.clientX-dom.x)<8&&Math.abs(u.clientY-dom.y)<8) return;
          if(!dom.moved){
            dom.moved=true; clearTimeout(dom.timer);
            if(dom.field) return;                                    // in a text field the system keeps its own handling
            var r=document.caretRangeFromPoint?document.caretRangeFromPoint(dom.x,dom.y):null;
            if(r){ var s=window.getSelection(); s.removeAllRanges(); s.collapse(r.startContainer,r.startOffset); dom.sel=true; }
          }
          if(dom.sel){                                               // a drag over text selects, as with a mouse (and does not scroll)
            e.preventDefault();
            var r2=document.caretRangeFromPoint(u.clientX,u.clientY);
            if(r2){ try{ window.getSelection().extend(r2.startContainer,r2.startOffset) }catch(_){} }
          }
        }
      },{capture:true,passive:false});
      function onEnd(e,cancelled){
        if(cur) editorEnd(e,cancelled);
        else if(dom){ if(cancelled){ clearTimeout(dom.timer); dom=null; } else domEnd(e); }
      }
      document.addEventListener('touchend',function(e){onEnd(e,false)},{capture:true,passive:false});
      document.addEventListener('touchcancel',function(e){onEnd(e,true)},{capture:true,passive:false});
    })();
    """

    static let clipboardScript = """
    (function(){
      var post=function(a){try{window.webkit.messageHandlers.iosHWP.postMessage(a)}catch(e){}};
      var ask=function(a){try{return window.webkit.messageHandlers.iosHWPAsync.postMessage(a)}catch(e){return Promise.reject(e)}};
      var log=function(m){post({action:'log',text:String(m)})};
      function tag(el){ return el?((el.tagName||'?').toLowerCase()+(el.id?'#'+el.id:'')+(el.className&&typeof el.className==='string'?'.'+el.className.split(' ')[0]:'')):'-'; }

      // the editor's errors and warnings go to 설정 › 진단 (what an iPad shows no console for)
      window.addEventListener('error',function(e){ log('오류: '+e.message+' ('+String(e.filename||'').split('/').pop()+':'+e.lineno+')') });
      window.addEventListener('unhandledrejection',function(e){ log('거부된 약속: '+((e.reason&&e.reason.message)||e.reason)) });
      ['error','warn'].forEach(function(k){
        var o=console[k]; if(typeof o!=='function') return;
        console[k]=function(){
          try{ log('console.'+k+': '+Array.prototype.slice.call(arguments).map(function(a){ return typeof a==='string'?a:((a&&a.message)||JSON.stringify(a)) }).join(' ').slice(0,300)) }catch(e){}
          return o.apply(console,arguments);
        };
      });

      // 설정 › 진단: the picture flow. "그림" opens a file picker (a detached <input type=file>), then the editor waits for a tap / drag on the
      // page to place the picture (a crosshair on #scroll-container).
      try{
        var oc=HTMLInputElement.prototype.click;
        HTMLInputElement.prototype.click=function(){
          if(this.type==='file'){
            // where the caret is now (a picture goes there, not where the person taps next)
            try{ window.__iosCaretAt=null; var cc=document.querySelector('.caret'); if(cc){ var rr=cc.getBoundingClientRect(), cs0=getComputedStyle(cc);
              if(cs0.display!=='none'&&cs0.visibility!=='hidden'&&(rr.width||rr.height)&&rr.bottom>0&&rr.top<innerHeight) window.__iosCaretAt={x:rr.left+rr.width/2,y:rr.top+rr.height/2,t:Date.now()} } }catch(e){}
            log('파일 선택창 열기: accept "'+String(this.accept).slice(0,40)+'", 사용자 동작 '+((navigator.userActivation&&navigator.userActivation.isActive)?'있음':'없음/알 수 없음'));
            this.addEventListener('change',function(){
              var f=this.files&&this.files[0]; log('파일 선택됨: '+(f?(f.name+' '+f.type+' '+f.size+'바이트'):'없음'));
              window.__iosAspect=0; window.__iosPicked=!!f;
              if(f){ try{ var u=URL.createObjectURL(f), im=new Image(); im.onload=function(){ if(im.naturalWidth&&im.naturalHeight){ window.__iosAspect=im.naturalWidth/im.naturalHeight; log('그림 크기: '+im.naturalWidth+'x'+im.naturalHeight+' (끌어 놓을 때 이 비율을 지킵니다)') } URL.revokeObjectURL(u) }; im.onerror=function(){ URL.revokeObjectURL(u) }; im.src=u }catch(e){} }
            },{once:true});
            this.addEventListener('cancel',function(){ log('파일 선택 취소') },{once:true});
            // iOS does not always send change / cancel: the input is watched for a while, and the page coming back is logged
            var inp=this, t0=Date.now(), seen=false, ticks=0;
            var back=function(){ log('선택창에서 돌아옴 ('+Math.round((Date.now()-t0)/1000)+'초 뒤, 파일 '+((inp.files&&inp.files.length)||0)+'개)') };
            window.addEventListener('focus',back,{once:true});
            var w=setInterval(function(){
              ticks++;
              if(!seen&&inp.files&&inp.files.length){ seen=true; var f=inp.files[0]; log('파일 감지: '+f.name+' '+f.type+' '+f.size+'바이트'); clearInterval(w) }
              if(ticks>240) clearInterval(w);
            },500);
          }
          return oc.apply(this,arguments);
        };
      }catch(e){}
      try{
        var rt=document.documentElement;
        var th=function(){ return (rt.dataset.themeEffective||'?')+'/'+(rt.style.colorScheme||'-')+'/시스템 '+((window.matchMedia&&matchMedia('(prefers-color-scheme: dark)').matches)?'어두움':'밝음') };
        log('화면 모드: '+th());
        new MutationObserver(function(){ log('화면 모드 바뀜: '+th()) }).observe(rt,{attributes:true,attributeFilter:['data-theme-effective','data-theme-mode','style','class']});
        if(window.matchMedia){ matchMedia('(prefers-color-scheme: dark)').addEventListener('change',function(){ log('시스템 밝기 바뀜: '+th()) }) }
        addEventListener('pagehide',function(){ log('페이지 닫힘(pagehide)') });
      }catch(e){}
      // 보기 전용 (read-only view), after the guard of ieumoffice's mobile editor: nothing the person does changes the document.
      // On the window, in the capture phase, ahead of the studio's own listeners: keys never reach the studio (the arrow and page
      // keys scroll the page), no focus or virtual keyboard, no text input, paste, cut, drop, double click, context menu; a press on
      // the page or on a toolbar command never reaches the studio (no caret, no drags of tables, objects, rulers). Scrolling,
      // pinch zoom, the AI panel and the copy button stay.
      try{
        var ro=function(){ try{ return !!window.top.__iosReadOnly }catch(e){ return !!window.__iosReadOnly } };
        var scrollKey=function(ev){
          var sc=document.getElementById('scroll-container'); if(!sc||ev.shiftKey||ev.ctrlKey||ev.altKey||ev.metaKey) return;
          var k=ev.key, pg=Math.round(sc.clientHeight*0.9);
          if(k==='ArrowDown') sc.scrollTop+=40; else if(k==='ArrowUp') sc.scrollTop-=40;
          else if(k==='ArrowRight') sc.scrollLeft+=40; else if(k==='ArrowLeft') sc.scrollLeft-=40;
          else if(k==='PageDown') sc.scrollTop+=pg; else if(k==='PageUp') sc.scrollTop-=pg;
          else if(k==='Home') sc.scrollTop=0; else if(k==='End') sc.scrollTop=sc.scrollHeight;
        };
        var inAi=function(t){ return !!(t&&t.closest&&t.closest('#ai-panel,[class*="ai-panel"],[class*="AiPanel"],#ae-ai,[data-ai-panel]')) };
        var lockFields=function(on){
          var nodes=document.querySelectorAll('[aria-label="문서 편집 입력"],#scroll-container textarea,#scroll-container input,#scroll-container [contenteditable]');
          for(var n=0;n<nodes.length;n++){ var f=nodes[n];
            if(f.tagName==='TEXTAREA'||f.tagName==='INPUT'){ f.readOnly=on; f.inputMode=on?'none':''; f.tabIndex=on?-1:0; if(on&&document.activeElement===f) f.blur() }
            else if(on){ if(!f.hasAttribute('data-ios-ce')) f.setAttribute('data-ios-ce', f.getAttribute('contenteditable')||'true'); f.setAttribute('contenteditable','false') }
            else if(f.hasAttribute('data-ios-ce')){ f.setAttribute('contenteditable', f.getAttribute('data-ios-ce')); f.removeAttribute('data-ios-ce') }
          }
          if(on&&document.activeElement&&document.activeElement!==document.body&&!inAi(document.activeElement)&&document.activeElement.blur) document.activeElement.blur();
        };
        window.__iosSetReadOnly=function(on){
          window.__iosReadOnly=on; lockFields(on);
          for(var i=0;i<frames.length;i++){ try{ frames[i].__iosSetReadOnly&&frames[i].__iosSetReadOnly(on) }catch(e){} }
        };
        ['beforeinput','keypress','compositionstart','paste','cut','dblclick','contextmenu','dragenter','dragover','drop'].forEach(function(n){
          addEventListener(n,function(e){ if(!ro()) return; if(inAi(e.target)) return; e.preventDefault(); e.stopImmediatePropagation() },true);
        });
        addEventListener('keydown',function(e){
          if(!ro()||inAi(e.target)) return;
          if((e.metaKey||e.ctrlKey)&&(e.key==='c'||e.key==='f')) return;   // copy and find leave the document alone
          e.stopImmediatePropagation();
          if(e.key==='Tab'&&!e.ctrlKey&&!e.altKey&&!e.metaKey) return;
          e.preventDefault(); scrollKey(e);
        },true);
        addEventListener('focusin',function(e){ if(!ro()||inAi(e.target)) return; lockFields(true); if(e.target&&e.target.blur&&(e.target.closest('#scroll-container')||e.target.getAttribute('aria-label')==='문서 편집 입력')) e.target.blur() },true);
        // no preventDefault: a press can still work the scroll bar
        addEventListener('mousedown',function(e){
          if(!ro()||inAi(e.target)) return;
          var t=e.target, el=t&&t.closest?t.closest('#scroll-container,[data-cmd],.tb-btn,.sb-btn,.menu-item,.md-item,.dropdown-item'):null;
          if(!el) return;
          if(el.closest('.tb-btn')&&el.closest('.tb-btn').querySelector('.icon-copy')) return;   // the copy button
          e.stopImmediatePropagation();
        },true);
        addEventListener('pointerdown',function(e){ if(!ro()||inAi(e.target)) return; var sc=document.getElementById('scroll-container'); if(sc&&sc.contains(e.target)) return; var t=e.target; if(t&&t.closest&&t.closest('.tb-btn .icon-copy')) return; if(t&&t.closest&&t.closest('#ruler,[class*="ruler"]')) e.stopImmediatePropagation() },true);
        new MutationObserver(function(){ if(ro()) lockFields(true) }).observe(document.documentElement,{childList:true,subtree:true});
      }catch(e){}
      // pictures: what fails while one is decoded or drawn is written to the diagnostics (설정 › 진단)
      try{
        var cib=window.createImageBitmap;
        if(cib){ window.createImageBitmap=function(src){
          var d=(src&&src.size!==undefined)?(src.type+' '+src.size+'바이트'):((src&&src.width)?(src.width+'x'+src.height):'?');
          return cib.apply(this,arguments).then(function(b){ if(b&&b.width*b.height>16000000) log('큰 그림 디코드: '+b.width+'x'+b.height); return b },function(e){ log('그림 디코드 실패('+d+'): '+(e&&e.message||e)); throw e });
        } }
        document.addEventListener('error',function(e){ var t=e.target; if(t&&t.tagName==='IMG') log('그림 불러오기 실패: '+String(t.src).slice(0,60)) },true);
        var dI=CanvasRenderingContext2D.prototype.drawImage, drawFail=0;
        CanvasRenderingContext2D.prototype.drawImage=function(){ try{ return dI.apply(this,arguments) }catch(e){ if(drawFail++<5) log('그림 그리기 실패: '+(e&&e.message||e)); throw e } };
      }catch(e){}
      try{
        var seenLayer=false;
        new MutationObserver(function(){
          var l=document.querySelector('#scroll-content div[data-rhwp-flow-image-page]');
          if(l&&!seenLayer){ seenLayer=true; var cs=getComputedStyle(l); log('그림이 있는 쪽 레이어: 배경 '+cs.backgroundColor+', 문서 어둡게 '+document.documentElement.classList.contains('ae-doc-dark')) }
          if(!l) seenLayer=false;
        }).observe(document.documentElement,{childList:true,subtree:true});
      }catch(e){}
      // 그림 마스크: shapes a picture can be cut into. The editor's own "fill a shape with a picture" has its controls switched off, so the
      // picture is cut here: a PNG with a transparent background that the editor takes as any picture.
      try{
        var SHAPES=[['none','안 함 (그대로)'],['circle','원'],['ellipse','타원'],['round','둥근 사각형'],['diamond','마름모'],['heart','하트'],['star','별'],['hex','육각형']];
        function pathFor(c,k,x,y,w,h){
          c.beginPath();
          if(k==='ellipse'||k==='circle'){ c.ellipse(x+w/2,y+h/2,w/2,h/2,0,0,Math.PI*2) }
          else if(k==='round'){ var r=Math.min(w,h)*0.14; c.moveTo(x+r,y); c.arcTo(x+w,y,x+w,y+h,r); c.arcTo(x+w,y+h,x,y+h,r); c.arcTo(x,y+h,x,y,r); c.arcTo(x,y,x+w,y,r); }
          else if(k==='diamond'){ c.moveTo(x+w/2,y); c.lineTo(x+w,y+h/2); c.lineTo(x+w/2,y+h); c.lineTo(x,y+h/2); }
          else if(k==='heart'){ var P=function(a,b){return [x+a*w,y+b*h]}; var m=P(.5,.92); c.moveTo(m[0],m[1]);
            c.bezierCurveTo.apply(c,P(.05,.58).concat(P(0,.28),P(.22,.14))); c.bezierCurveTo.apply(c,P(.36,.05).concat(P(.5,.14),P(.5,.28)));
            c.bezierCurveTo.apply(c,P(.5,.14).concat(P(.64,.05),P(.78,.14))); c.bezierCurveTo.apply(c,P(1,.28).concat(P(.95,.58),P(.5,.92))); }
          else if(k==='star'){ for(var i=0;i<10;i++){ var a=-Math.PI/2+i*Math.PI/5, rr=(i%2?0.2:0.5)*Math.min(w,h)*(i%2?1:1); c[i?'lineTo':'moveTo'](x+w/2+Math.cos(a)*rr*(i%2?1:1)*(w/Math.min(w,h)),y+h/2+Math.sin(a)*rr*(h/Math.min(w,h))) } }
          else if(k==='hex'){ for(var j=0;j<6;j++){ var b=Math.PI/6+j*Math.PI/3; c[j?'lineTo':'moveTo'](x+w/2+Math.cos(b)*w/2,y+h/2+Math.sin(b)*h/2) } }
          c.closePath();
        }
        function cut(file,kind,done){
          createImageBitmap(file).then(function(bm){
            var W=bm.width,H=bm.height, sc=Math.min(1,2048/Math.max(W,H)), sq=(kind==='circle'||kind==='heart'||kind==='star'||kind==='hex');
            var sw=sq?Math.min(W,H):W, sh=sq?Math.min(W,H):H, sx=(W-sw)/2, sy=(H-sh)/2;
            var cv=document.createElement('canvas'); cv.width=Math.max(1,Math.round(sw*sc)); cv.height=Math.max(1,Math.round(sh*sc));
            var c=cv.getContext('2d'); pathFor(c,kind,0,0,cv.width,cv.height); c.save(); c.clip(); c.drawImage(bm,sx,sy,sw,sh,0,0,cv.width,cv.height); c.restore();
            if(bm.close) bm.close();
            cv.toBlob(function(b){ if(!b){ log('마스크: 그림을 만들지 못함'); return done(file) }
              var nm=String(file.name||'그림').replace(/\\.[^.]*$/,'')+'-'+kind+'.png';
              log('마스크 '+kind+': '+cv.width+'x'+cv.height+', '+b.size+'바이트'); done(new File([b],nm,{type:'image/png'})) },'image/png');
          },function(e){ log('마스크: 그림을 열지 못함 '+(e&&e.message||e)); done(file) });
        }
        window.__iosMaskPick=function(file,done){
          var ov=document.createElement('div');
          ov.style.cssText='position:fixed;inset:0;z-index:2147483000;background:rgba(0,0,0,.45);display:flex;align-items:center;justify-content:center;font-family:-apple-system,sans-serif';
          var box=document.createElement('div');
          box.style.cssText='background:#2b3037;color:#eef1f5;border-radius:14px;padding:18px 20px;max-width:560px;width:calc(100% - 48px);box-shadow:0 10px 40px rgba(0,0,0,.5)';
          var h=document.createElement('div'); h.textContent='그림 모양 (마스크)'; h.style.cssText='font-size:18px;font-weight:600;margin-bottom:4px'; box.appendChild(h);
          var sub=document.createElement('div'); sub.textContent='고른 모양으로 그림을 오려 넣습니다. 오려낸 바깥은 투명합니다.'; sub.style.cssText='font-size:13px;color:#b6c0cc;margin-bottom:12px'; box.appendChild(sub);
          var grid=document.createElement('div'); grid.style.cssText='display:grid;grid-template-columns:repeat(4,1fr);gap:8px'; box.appendChild(grid);
          var closed=false;
          function pick(k){ if(closed) return; closed=true; ov.remove(); if(k==='none') return done(file); cut(file,k,done) }
          SHAPES.forEach(function(sp){
            var b=document.createElement('button'); b.type='button'; b.textContent=sp[1];
            b.style.cssText='min-height:48px;border-radius:10px;border:1px solid #596270;background:'+(sp[0]==='none'?'#4f78d7':'#3b424d')+';color:#fff;font-size:15px;'+(sp[0]==='none'?'grid-column:span 4;':'');
            b.addEventListener('click',function(e){ e.preventDefault(); e.stopPropagation(); pick(sp[0]) });
            grid.appendChild(b);
          });
          ov.appendChild(box); (document.body||document.documentElement).appendChild(ov);
        };
      }catch(e){}
      // 내려받기: a menu command that "downloads" a file (export to HTML or Word, save as another format) makes a blob link with a download
      // name and clicks it. A web view does nothing with that; the file is handed to the app instead, which offers it in the share sheet
      // (save to Files, AirDrop, mail, ...).
      try{
        var aClick=HTMLAnchorElement.prototype.click;
        var sendBlob=function(a){
          var href=a.href, name=a.getAttribute('download')||'document';
          log('내려받기 요청: '+name);
          fetch(href).then(function(r){ return r.blob() }).then(function(b){
            return new Promise(function(res,rej){ var fr=new FileReader(); fr.onload=function(){ res(String(fr.result).split(',')[1]||'') }; fr.onerror=function(){ rej(fr.error) }; fr.readAsDataURL(b) });
          }).then(function(b64){
            return fetch('office://localhost/__ae/AEShare/share',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:name,data:b64})});
          }).then(function(r){ log('내려받기 공유창: '+(r&&r.ok?'열림':'실패 '+(r&&r.status))) }).catch(function(e){ log('내려받기 실패: '+(e&&e.message||e)) });
        };
        HTMLAnchorElement.prototype.click=function(){
          if(this.hasAttribute('download')&&/^blob:/.test(this.href)){ sendBlob(this); return; }
          return aClick.apply(this,arguments);
        };
        document.addEventListener('click',function(e){
          var a=e.target&&e.target.closest?e.target.closest('a[download]'):null;
          if(a&&/^blob:/.test(a.href)&&!e.defaultPrevented){ e.preventDefault(); sendBlob(a); }
        },true);
      }catch(e){}
      // 인쇄: window.print() does nothing in a web view. The page that is to be printed (the menu draws it into a hidden frame and calls
      // print() there) is sent to the app, which opens the iPad's print dialog for it. Canvases become pictures first.
      try{
        window.print=function(){
          try{
            var doc=document, clone=doc.documentElement.cloneNode(true);
            var cs=doc.querySelectorAll('canvas'), cc=clone.querySelectorAll('canvas');
            for(var i=0;i<cs.length&&i<cc.length;i++){ try{ var im=doc.createElement('img'); im.src=cs[i].toDataURL('image/png'); im.style.cssText=cs[i].style.cssText; im.width=cs[i].width; im.height=cs[i].height; cc[i].parentNode.replaceChild(im,cc[i]) }catch(e){} }
            var html='<!doctype html>'+clone.outerHTML;
            log('인쇄 요청: '+Math.round(html.length/1024)+'KB, 그림 '+cs.length+'개');
            post({action:'print',html:html,title:doc.title||'문서'});
          }catch(e){ log('인쇄 요청 실패: '+(e&&e.message||e)) }
        };
      }catch(e){}
      var wasPlacing=false;
      setInterval(function(){
        var sc=document.getElementById('scroll-container'), on=!!(sc&&sc.style&&sc.style.cursor==='crosshair');
        if(on!==wasPlacing){ if(!on&&window.__iosPicked!==undefined) window.__iosPlacedAt=Date.now(); wasPlacing=on; log(on?'배치 모드 켜짐: 문서 위를 탭하거나 끌어 위치를 정합니다':'배치 모드 꺼짐');
          // the chosen picture goes to the caret: the editor's placing step is answered with a tap at the caret (its own size and place), no tap needed
          var ca=window.__iosCaretAt;
          if(on&&window.__iosPicked&&ca&&Date.now()-ca.t<180000&&typeof mouse==='function'){
            window.__iosPicked=false; window.__iosCaretAt=null;
            setTimeout(function(){
              var el=document.elementFromPoint(ca.x,ca.y);
              if(!el||!el.closest||!el.closest('canvas, #scroll-container')){ log('캐럿이 화면 밖이라 직접 위치를 정합니다'); return; }
              log('캐럿 위치에 그림 넣기: '+Math.round(ca.x)+','+Math.round(ca.y));
              mouse('mousedown',el,ca.x,ca.y,1,1); mouse('mouseup',el,ca.x,ca.y,0,1);
            },150);
          } }
      },400);

      // 1. navigator.clipboard does not exist on a custom-scheme page: it is given one on the system pasteboard
      var shim={
        writeText:function(t){post({action:'copy',text:String(t)});return Promise.resolve()},
        readText:function(){return ask({action:'paste'}).then(function(r){return (r&&r.text)||''})},
        write:function(items){
          var out={text:'',html:''}, ps=[];
          (items||[]).forEach(function(it){ (it.types||[]).forEach(function(t){
            if(t==='text/plain'||t==='text/html'){ ps.push(it.getType(t).then(function(b){return b.text()}).then(function(x){ out[t==='text/html'?'html':'text']=x })) }
          }) });
          return Promise.all(ps).then(function(){ post({action:'copy',text:out.text,html:out.html}) });
        },
        read:function(){return Promise.reject(new DOMException('not available','NotAllowedError'))}
      };
      var c=navigator.clipboard;
      if(!c||typeof c.writeText!=='function'||!window.isSecureContext){
        try{Object.defineProperty(navigator,'clipboard',{value:shim,configurable:true})}catch(e){}
      }

      // 2. the editor's 복사 / 잘라내기 / 붙이기 buttons use execCommand, which a web view refuses when a script asks:
      //    the same events a keyboard shortcut makes are made here, on the pasteboard of the app
      var ex=document.execCommand&&document.execCommand.bind(document);
      function fakeData(init){
        var store=init||{};
        return {types:Object.keys(store),files:[],items:[],
          getData:function(t){t=String(t).toLowerCase(); return store[t==='text'?'text/plain':t]||''},
          setData:function(t,v){t=String(t).toLowerCase(); store[t==='text'?'text/plain':t]=String(v); this.types=Object.keys(store)},
          clearData:function(){store={}; this.types=[]}, _store:function(){return store}};
      }
      function fire(name,dt,target){
        var ev=new Event(name,{bubbles:true,cancelable:true,composed:true});
        Object.defineProperty(ev,'clipboardData',{value:dt});
        return !target.dispatchEvent(ev);   // true: the page handled it
      }
      // the editor's hidden input (a textarea or a contenteditable, off screen): the copy / cut / paste events must reach it, and
      // after a tap on the app's menu or a button the focus may be somewhere else
      function editorInput(){
        return document.querySelector('[aria-label="문서 편집 입력"]')||document.querySelector('textarea[style*="-9999px"]');
      }
      function editable(el){ return !!(el&&el.matches&&el.matches('textarea, input, [contenteditable]')); }
      function pickTarget(){
        var ae=document.activeElement;
        if(editable(ae)) return ae;
        var ed=editorInput();
        if(ed){ try{ ed.focus({preventScroll:true}) }catch(e){} return ed; }
        return ae||document.body;
      }
      // keys for the editor (its word movement and selection are keyboard commands: on an iPad Option+Left/Right move by word, with
      // Shift they select; Command+A selects all). The editor has no double-click word selection and no touch selection.
      var suppressUntil=0;
      function keyNav(o){
        var t=pickTarget();
        ['keydown','keyup'].forEach(function(n){
          t.dispatchEvent(new KeyboardEvent(n,{key:o.key,code:o.code||('Key'+o.key.toUpperCase()),altKey:!!o.alt,shiftKey:!!o.shift,ctrlKey:!!o.ctrl,metaKey:!!o.meta,bubbles:true,cancelable:true,composed:true}));
        });
      }
      // the text the editor says is selected ('' when nothing is): the editor answers a copy event only when something is selected
      function selText(){ var dt=fakeData(), handled=fire('copy',dt,pickTarget()); return handled?(dt._store()['text/plain']||''):''; }
      // A word is selected with the editor's own keys (Option+Left to the start of the word, Shift+Option+Right to its end). When the
      // press was at the start of a paragraph, or on blank space, those keys run over the paragraph break: the selection then holds a
      // line break (and pasting over it removed the Enter, pulling the next lines up). Such a selection is not a word: it is undone,
      // and the caret is put back where the pen / finger was (x, y).
      window.__iosSelectWord=function(x,y){
        keyNav({key:'ArrowLeft',code:'ArrowLeft',alt:true}); keyNav({key:'ArrowRight',code:'ArrowRight',alt:true,shift:true});
        setTimeout(function(){
          var t=selText();
          if(/[\\r\\n\\u2028\\u2029]/.test(t)||(t.length>0&&!/\\S/.test(t))){
            var el=(typeof x==='number')?document.elementFromPoint(x,y):null;
            if(el&&typeof mouse==='function'){ mouse('mousedown',el,x,y,1,1); mouse('mouseup',el,x,y,0,1); }
            log('낱말 선택 취소: 줄바꿈이나 공백만 걸렸음 ('+JSON.stringify(t.slice(0,12))+'), 캐럿만 놓음');
          }
        },90);
      };
      window.__iosSelectAll=function(){ keyNav({key:'a',code:'KeyA',meta:true}); };
      // is something selected? the editor answers a copy event only when it is (the text is not kept anywhere): the length, or -1
      // the selection as the probe saw it: if the editor later says "nothing selected" right after a selection (a touch ended and
      // cleared it), this is what the person saw selected
      var snap=null;
      window.__iosProbe=function(){
        var dt=fakeData(), handled=fire('copy',dt,pickTarget()), st=dt._store();
        if(handled&&(st['text/plain']||st['text/html'])){ snap={text:st['text/plain']||'',html:st['text/html']||'',t:Date.now()}; return (st['text/plain']||'').length; }
        return -1;
      };
      // anything the person does after that (a tap elsewhere, typing) ends the snapshot; the app's own events are not trusted events
      ['mousedown','keydown'].forEach(function(n){ window.addEventListener(n,function(e){ if(e.isTrusted&&Date.now()>suppressUntil) snap=null },true) });
      document.execCommand=function(cmd,ui,val){
        var name=String(cmd).toLowerCase(), target=(name==='paste'||name==='copy'||name==='cut')?pickTarget():(document.activeElement||document.body);
        if(name==='paste'){
          ask({action:'paste'}).then(function(r){
            var text=(r&&r.text)||'', html=(r&&r.html)||'', st={};
            if(!text&&!html){ log('붙이기: 클립보드가 비어 있음'); return; }
            if(text) st['text/plain']=text; if(html) st['text/html']=html;
            var handled=fire('paste',fakeData(st),target);
            log('붙이기: 글 '+text.length+'자 '+JSON.stringify(text.slice(0,30))+(/[\\r\\n]/.test(text)?' [줄바꿈 있음]':'')+', 서식 '+html.length+'자, 대상 '+tag(target)+', 편집기가 처리함='+handled);
            if(!handled&&('value' in target)&&!target.readOnly&&!target.disabled&&ex) ex('insertText',false,text);
          },function(err){ log('붙이기 실패: '+err) });
          return true;
        }
        if(name==='copy'||name==='cut'){
          var dt=fakeData(), handled=fire(name,dt,target), st=dt._store();
          log(name+': 대상 '+tag(target)+', 편집기가 처리함='+handled+', 글 '+((st['text/plain']||'').length)+'자');
          if(handled&&(st['text/plain']||st['text/html'])){ post({action:'copy',text:st['text/plain']||'',html:st['text/html']||''}); return true; }
          if(snap&&Date.now()-snap.t<60000){   // the editor says nothing is selected, but something was, a moment ago
            log(name+': 편집기는 선택이 없다고 함 → 방금 선택한 글 '+snap.text.length+'자를 '+(name==='cut'?'복사(잘라내기는 지우지 않음)':'복사'));
            post({action:'copy',text:snap.text,html:snap.html}); return true;
          }
          return ex?ex(cmd,ui,val):false;
        }
        return ex?ex(cmd,ui,val):false;
      };

      // 2a. copy / cut / paste / select all for what is not the editor (a text field, text of the AI panel): after a Pencil press-and-hold
      //     the app's menu runs these (the editor's own are the execCommand ones above)
      function activeField(){
        var ae=document.activeElement;
        return (ae&&(ae.tagName==='TEXTAREA'||ae.tagName==='INPUT')&&typeof ae.selectionStart==='number')?ae:null;
      }
      function domSelectionText(){
        var f=activeField();
        if(f&&f.selectionStart!==f.selectionEnd) return f.value.slice(f.selectionStart,f.selectionEnd);
        var s=window.getSelection(); return s?String(s.toString()):'';
      }
      window.__iosDomCopy=function(cut){
        var t=domSelectionText();
        if(!t){ log('복사(글·입력창): 선택 없음'); return false; }
        post({action:'copy',text:t});
        log((cut?'잘라내기':'복사')+'(글·입력창): 글 '+t.length+'자');
        if(cut&&activeField()&&activeField().selectionStart!==activeField().selectionEnd&&ex) ex('delete');
        return true;
      };
      window.__iosDomPaste=function(){
        ask({action:'paste'}).then(function(r){
          var t=(r&&r.text)||''; if(!t){ log('붙이기(입력창): 클립보드가 비어 있음'); return; }
          var ae=document.activeElement;
          if(ae&&(ae.tagName==='TEXTAREA'||ae.tagName==='INPUT'||ae.isContentEditable)&&ex){ ex('insertText',false,t); log('붙이기(입력창): 글 '+t.length+'자 → '+tag(ae)); }
          else log('붙이기: 입력창이 아님 ('+tag(ae)+')');
        },function(err){ log('붙이기 실패: '+err) });
      };
      window.__iosDomSelectAll=function(){
        var f=activeField();
        if(f){ f.select(); return; }
        var s=window.getSelection(); if(s&&document.body) s.selectAllChildren(document.body);
      };

      // 2b. the ribbon's 복사 / 잘라내기 / 붙이기 buttons run their command on a mouse press, which a tap on an iPad did not
      //     reach (nothing of them came to 설정 › 진단). A tap on one of them is taken here and run on the same path as the app's menu;
      //     the editor's own handlers for that tap are stopped, so nothing runs twice. A real mouse is left alone.
      var rbNames={'edit:copy':'copy','edit:cut':'cut','edit:paste':'paste'}, rbDown=null, rbBlock=0, rbLast=0;
      // The toolbar's 오려두기 / 복사하기 / 붙이기 buttons have NO data-cmd and nothing in the editor wires them (index.html: plain
      // <button class="tb-btn" title="복사하기 (Ctrl+C)">): they never did anything. They are found by their icon; the menu items of the
      // same commands (data-cmd="edit:copy" …) are found by their attribute. Either way the command is run here.
      function rbCmd(el){
        var b=el&&el.closest?el.closest('[data-cmd="edit:copy"],[data-cmd="edit:cut"],[data-cmd="edit:paste"],.tb-btn'):null;
        if(!b) return null;
        var c=b.dataset&&b.dataset.cmd;
        if(c) return rbNames[c]?{b:b,name:rbNames[c]}:null;          // another command: the editor wires it itself
        if(b.querySelector){
          if(b.querySelector('.icon-copy')) return {b:b,name:'copy'};
          if(b.querySelector('.icon-cut')) return {b:b,name:'cut'};
          if(b.querySelector('.icon-paste')) return {b:b,name:'paste'};
        }
        return null;
      }
      function touchLike(e){ return e.pointerType!=='mouse'||e.__iosPen===true }
      function chrome(el){ return !!(el&&el.closest&&el.closest('#menu-bar, #icon-toolbar, #style-bar, #ae-ribbon')) }
      // the command of the button is run here, once per tap (the pointer path and the touch path below both lead here)
      function ribbonAct(hit,how){
        if(Date.now()-rbLast<600) return;
        rbLast=Date.now(); rbBlock=Date.now()+800;
        log('리본 '+hit.name+' → 앱이 직접 실행 ('+how+')');
        document.execCommand(hit.name);
      }
      window.addEventListener('pointerdown',function(e){
        var hit=rbCmd(e.target);
        if(!hit){ rbDown=null; return; }
        log('리본 눌림: '+hit.name+' ('+e.pointerType+(e.__iosPen?'/pen':'')+')'+(hit.b.classList&&hit.b.classList.contains('disabled')?' [비활성]':''));
        rbDown=touchLike(e)?{b:hit.b,hit:hit,x:e.clientX,y:e.clientY}:null;
      },true);
      window.addEventListener('pointerup',function(e){
        var hit=rbCmd(e.target); if(!hit||!rbDown||rbDown.b!==hit.b) return;
        var moved=Math.abs(e.clientX-rbDown.x)>12||Math.abs(e.clientY-rbDown.y)>12; rbDown=null;
        if(!moved) ribbonAct(hit,'포인터');
      },true);
      // the same by where the finger / pen touches the screen (not by what the event says it hit: something may lie over the button)
      var tDown=null;
      document.addEventListener('touchstart',function(e){
        var t=e.changedTouches[0]; if(!t||e.touches.length>1){ tDown=null; return; }
        var at=document.elementFromPoint(t.clientX,t.clientY), tg=e.target;
        tDown={x:t.clientX,y:t.clientY,hit:rbCmd(at)||rbCmd(tg),sb:(at&&at.closest)?at.closest('.sb-btn'):null};
        // 설정 › 진단: a press on the tool areas, and what lies there
        if(chrome(at)||chrome(tg)){
          var b=(at&&at.closest&&at.closest('button, [data-cmd], .md-item, .tb-btn'))||at;
          log('도구 모음 터치: 닿은 요소 '+tag(b)+((b&&b.dataset&&b.dataset.cmd)?' ['+b.dataset.cmd+']':'')+(b&&b.title?' "'+b.title+'"':'')+(tg!==at?' / 이벤트 대상 '+tag(tg):'')+' @'+Math.round(t.clientX)+','+Math.round(t.clientY)+(t.touchType==='stylus'?' (Pencil)':'')+(tDown.sb&&window.__iosProbe?' · 눌렀을 때 선택 글자수 '+window.__iosProbe():''));
        }
      },{capture:true,passive:true});
      document.addEventListener('touchend',function(e){
        var t=e.changedTouches[0], d=tDown; tDown=null;
        if(t&&d&&d.sb&&Math.abs(t.clientX-d.x)<=12&&Math.abs(t.clientY-d.y)<=12){
          var sb=d.sb;   // 설정 › 진단: did the editor take the press? (its state class / pressed flag change when a format is switched)
          setTimeout(function(){
            log('서식 단추 '+(sb.id||tag(sb))+' 눌린 뒤: 클래스 "'+String(sb.className)+'"'+(sb.getAttribute&&sb.getAttribute('aria-pressed')!==null?' aria-pressed='+sb.getAttribute('aria-pressed'):'')+(window.__iosProbe?' · 선택 글자수 '+window.__iosProbe():''));
          },350);
        }
        if(!t||!d||!d.hit) return;
        if(Math.abs(t.clientX-d.x)>12||Math.abs(t.clientY-d.y)>12) return;
        ribbonAct(d.hit,'터치');
      },{capture:true,passive:true});
      ['mousedown','mouseup','click'].forEach(function(n){
        window.addEventListener(n,function(e){ if(e.isTrusted&&Date.now()<rbBlock&&rbCmd(e.target)){ e.stopImmediatePropagation(); e.preventDefault(); } },true);
      });

      // 2c. any tap on the ribbon / toolbars / their menus: iOS does not always turn a tap into mouse events (it can take it for "the mouse
      //     arriving", when the page reacts to that, and send no press), and these buttons take their command from a mouse press. If no
      //     real mouse press came a moment after the finger was lifted, the press is sent from here (and the real one, if late, is stopped).
      var fbBlock=0, gotMouse=false, tapRec=null;
      function inChrome(el){ return !!(el&&el.closest&&el.closest('#menu-bar, #icon-toolbar, #style-bar, #ae-ribbon, .ae-sub-pop, .menu-dropdown')) }
      function nativeField(el){ return !!(el&&el.closest&&el.closest('input, textarea, select, [contenteditable]')) }
      window.addEventListener('mousedown',function(e){ if(e.isTrusted) gotMouse=true },true);
      document.addEventListener('touchstart',function(e){
        var t=e.changedTouches[0]; if(!t||e.touches.length>1){ tapRec=null; return; }
        var at=document.elementFromPoint(t.clientX,t.clientY); gotMouse=false;
        tapRec=(inChrome(at)&&!nativeField(at))?{x:t.clientX,y:t.clientY,t:Date.now(),el:at}:null;
      },{capture:true,passive:true});
      document.addEventListener('touchend',function(e){
        var t=e.changedTouches[0], r=tapRec; tapRec=null;
        if(!t||!r||Math.abs(t.clientX-r.x)>12||Math.abs(t.clientY-r.y)>12||Date.now()-r.t>600) return;
        setTimeout(function(){
          if(gotMouse||Date.now()<rbBlock) return;                      // iOS made its mouse press (or the copy / paste path ran)
          var el=document.elementFromPoint(r.x,r.y)||r.el; if(!inChrome(el)||nativeField(el)) return;
          fbBlock=Date.now()+800;
          log('도구 모음 탭이 마우스 눌림이 되지 않아 앱이 대신 보냄: '+tag(el)+((el.dataset&&el.dataset.cmd)?' ['+el.dataset.cmd+']':''));
          mouse('mousedown',el,r.x,r.y,1,1); mouse('mouseup',el,r.x,r.y,0,1); mouse('click',el,r.x,r.y,0,1);
        },260);
      },{capture:true,passive:true});
      ['mousedown','mouseup','click'].forEach(function(n){
        window.addEventListener(n,function(e){ if(e.isTrusted&&Date.now()<fbBlock&&inChrome(e.target)){ e.stopImmediatePropagation(); e.preventDefault(); } },true);
      });

      // 2d. a right click of a real mouse / trackpad on the page showed two menus (the system's and the editor's own) and neither worked:
      //     both are stopped and the app's menu (the one a long press shows, which works) is shown instead. Fingers and the Pencil do not
      //     make a contextmenu event on an iPad; other text and fields keep the system's menu.
      window.addEventListener('contextmenu',function(e){
        if(!e.isTrusted) return;
        var el=e.target; if(!(el&&el.closest&&el.closest('canvas, #scroll-container'))) return;
        e.preventDefault(); e.stopImmediatePropagation();
        var p=abs(e.clientX,e.clientY); post({action:'editmenu',x:p[0],y:p[1],ctx:'editor'});
        log('마우스 오른쪽 클릭: 앱 메뉴 '+Math.round(e.clientX)+','+Math.round(e.clientY));
      },true);

      // 3. a long press on the page: the editor has no touch selection, so the word under the finger is selected (the mouse's
      //    double click) and the app shows its copy / paste menu there (the system's callout does not come on a page it draws itself)
      var lp=null, sx=0, sy=0, lpFired=false;
      // lifting the finger after a long press must not become a tap (a mouse press that would put the caret there and clear the selection)
      ['mousedown','mouseup','click','dblclick'].forEach(function(n){
        window.addEventListener(n,function(e){
          if(e.isTrusted&&Date.now()<suppressUntil){ e.stopImmediatePropagation(); e.preventDefault(); log('길게 누른 뒤 손가락을 뗄 때의 '+n+'을 막음'); }
        },true);
      });
      function mouse(type,el,x,y,buttons,detail){
        el.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,screenX:x,screenY:y,button:0,buttons:buttons,detail:detail}));
      }
      function selectWordAt(x,y){
        var el=document.elementFromPoint(x,y); if(!el) return;
        mouse('mousedown',el,x,y,1,1); mouse('mouseup',el,x,y,0,1);     // the caret goes where the finger is
        setTimeout(function(){
          if(window.__iosSelectWord) window.__iosSelectWord(x,y);         // then the word is selected with the editor's own keys
          setTimeout(function(){ log('길게 누름: 낱말 선택 '+tag(el)+' '+Math.round(x)+','+Math.round(y)+' → 선택 글자수 '+window.__iosProbe()) },150);
        },60);
      }
      function abs(x,y){ var w=window; try{ while(w!==w.top&&w.frameElement){ var r=w.frameElement.getBoundingClientRect(); x+=r.left; y+=r.top; w=w.parent } }catch(e){} return [x,y]; }
      // 3. placing a picture / text box / shape with a finger: iOS does not always turn the tap into a mouse press on the page, and then the
      //    placement never happened (the log showed "배치 모드 켜짐" and nothing after). While the editor shows its crosshair the finger is
      //    a mouse: press at once (and drag to size), release on lift. The system's own touch-to-mouse step is stopped (preventDefault).
      var fp=null;
      function fitFinger(t){   // see fitDrag (pencil script): the picture keeps its proportions
        var r=window.__iosAspect; if(!r||!fp||!fp.moved) return {x:t.clientX,y:t.clientY};
        var dx=t.clientX-fp.x, dy=t.clientY-fp.y, W=Math.min(Math.abs(dx),Math.abs(dy)*r), H=W/r;
        return {x:fp.x+(dx<0?-W:W),y:fp.y+(dy<0?-H:H)};
      }
      function placingNow(){ var sc=document.getElementById('scroll-container'); return !!(sc&&sc.style&&sc.style.cursor==='crosshair') }
      document.addEventListener('touchstart',function(e){
        if(fp||e.touches.length!==1) return;
        var t=e.changedTouches[0]; if(!t||t.touchType==='stylus'||!placingNow()) return;
        var el=document.elementFromPoint(t.clientX,t.clientY);
        if(!el||!el.closest||!el.closest('canvas, #scroll-container')) return;
        e.preventDefault(); e.stopImmediatePropagation();
        fp={id:t.identifier,el:el,x:t.clientX,y:t.clientY,down:false,moved:false};
        log('손가락 눌림(배치 모드): '+tag(el)+' '+Math.round(t.clientX)+','+Math.round(t.clientY));
        mouse('mousedown',el,t.clientX,t.clientY,1,1); fp.down=true;
      },{capture:true,passive:false});
      document.addEventListener('touchmove',function(e){
        if(!fp) return; var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===fp.id) t=e.changedTouches[i];
        if(!t) return; e.preventDefault(); e.stopImmediatePropagation();
        if(!fp.moved){ if(Math.abs(t.clientX-fp.x)<24&&Math.abs(t.clientY-fp.y)<24) return; fp.moved=true; }   // a tremor is a tap: the editor takes any move as a drag and sizes the picture by it (10 px at least)
        var q=fitFinger(t); mouse('mousemove',document.elementFromPoint(t.clientX,t.clientY)||fp.el,q.x,q.y,1,0);
      },{capture:true,passive:false});
      ['touchend','touchcancel'].forEach(function(n){
        document.addEventListener(n,function(e){
          if(!fp) return; var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===fp.id) t=e.changedTouches[i];
          if(!t) return; e.preventDefault(); e.stopImmediatePropagation();
          var el=document.elementFromPoint(t.clientX,t.clientY)||fp.el;
          var q=fitFinger(t); mouse('mouseup',el,q.x,q.y,0,1);
          log('손가락 뗌(배치 모드): '+Math.round(t.clientX)+','+Math.round(t.clientY)); fp=null;
        },{capture:true,passive:false});
      });

      document.addEventListener('touchstart',function(e){
        clearTimeout(lp);
        if(e.touches.length!==1) return;
        var t=e.touches[0], el=e.target;
        if(t.touchType==='stylus'||!(el&&el.closest&&el.closest('canvas, #scroll-container'))) return;   // the pen draws (it is a mouse); text fields keep the system menu
        sx=t.clientX; sy=t.clientY;
        lp=setTimeout(function(){ lpFired=true; selectWordAt(sx,sy); var p=abs(sx,sy); post({action:'editmenu',x:p[0],y:p[1]}) },550);
      },{passive:true,capture:true});
      ['touchmove','touchend','touchcancel'].forEach(function(n){
        document.addEventListener(n,function(e){
          if(n==='touchmove'&&e.touches[0]&&Math.abs(e.touches[0].clientX-sx)<10&&Math.abs(e.touches[0].clientY-sy)<10) return;
          clearTimeout(lp);
          if(n!=='touchmove'&&lpFired){ lpFired=false; suppressUntil=Date.now()+900; try{ e.preventDefault() }catch(_){} }
        },{passive:false,capture:true});
      });
    })();
    """

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any] else { return }
        if (m["action"] as? String) == "log" { if let t = m["text"] as? String { DiagLog.shared.add(t) }; return }
        if (m["action"] as? String) == "generate" { onGenerate?(); return }
        if (m["action"] as? String) == "print" { printHtml((m["html"] as? String) ?? "", title: (m["title"] as? String) ?? "문서"); return }
        if (m["action"] as? String) == "copy" {
            // text and, when the editor gives it, the formatting (HTML). Writing both in one item can fail without a word, and then
            // the pasteboard keeps what was copied before: so what was written is read back, and the plain text alone is the fallback.
            let text = (m["text"] as? String) ?? "", html = (m["html"] as? String) ?? ""
            let pb = UIPasteboard.general
            let before = pb.changeCount
            var how = "글"
            if !html.isEmpty {
                var item: [String: Any] = ["public.html": html]
                if !text.isEmpty { item["public.utf8-plain-text"] = text }
                pb.setItems([item])
                how = "글+서식"
            } else if !text.isEmpty {
                pb.string = text
            }
            // a write that did not take leaves what was there before (that is what then gets pasted): so the pasteboard must have
            // changed and hold this text; if not, the plain text alone is written
            let trim = { (x: String) in x.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n") }
            if !text.isEmpty && (pb.changeCount == before || trim(pb.string ?? "") != trim(text)) {
                pb.string = text
                how = "글만(서식 쓰기가 안 먹어 대체)"
            }
            DiagLog.shared.add("클립보드에 씀(\(how)): 글 \(text.count)자, 서식 \(html.count)자 → 확인 \(pb.string?.count ?? 0)자")
            return
        }
        if (m["action"] as? String) == "editmenu" {
            // a long press on the page: the editor draws the page itself, so the system's copy/paste callout does not come;
            // the app shows its own edit menu there
            guard let x = (m["x"] as? NSNumber)?.doubleValue, let y = (m["y"] as? NSNumber)?.doubleValue else { return }
            menuFrame = message.frameInfo
            menuOnPage = ((m["ctx"] as? String) ?? "editor") != "dom"
            editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: x, y: y)))
            return
        }
        guard (m["action"] as? String) == "settings" else { return }
        let host = UIHostingController(rootView: SettingsView { [weak self] in self?.dismiss(animated: true) })
        top().present(host, animated: true)
    }

    /// the page asks for what is on the pasteboard (the editor's 붙이기 uses `execCommand("paste")`, which the web view refuses)
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let m = message.body as? [String: Any], (m["action"] as? String) == "paste" else { replyHandler(nil, "unknown call"); return }
        let pb = UIPasteboard.general
        var out: [String: Any] = ["text": pb.string ?? ""]
        if let d = pb.data(forPasteboardType: "public.html"), let h = String(data: d, encoding: .utf8) { out["html"] = h }
        DiagLog.shared.add("클립보드를 읽음: 글 \((out["text"] as? String)?.count ?? 0)자")
        replyHandler(out, nil)
    }

    // MARK: the edit menu of a long press on the page

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let hasText = UIPasteboard.general.hasStrings
        let onPage = menuOnPage       // the editor's own commands, or those for other text and fields (AI panel, inputs)
        func run(_ title: String, page: String, other: String) -> UIAction {
            UIAction(title: title) { [weak self] _ in
                DiagLog.shared.add("메뉴: \(title)" + (onPage ? "" : " (글·입력창)"))
                self?.runInPage(onPage ? page : other)
            }
        }
        if gate.readOnly && onPage {   // read-only view: only copy
            return UIMenu(children: [run("복사", page: "document.execCommand('copy')", other: "")])
        }
        var actions: [UIMenuElement] = [
            run("복사", page: "document.execCommand('copy')", other: "window.__iosDomCopy&&window.__iosDomCopy(false)"),
            run("잘라내기", page: "document.execCommand('cut')", other: "window.__iosDomCopy&&window.__iosDomCopy(true)"),
        ]
        if hasText { actions.append(run("붙이기", page: "document.execCommand('paste')", other: "window.__iosDomPaste&&window.__iosDomPaste()")) }
        actions.append(run("모두 선택", page: "window.__iosSelectAll&&window.__iosSelectAll()", other: "window.__iosDomSelectAll&&window.__iosDomSelectAll()"))
        return UIMenu(children: actions)
    }

    /// runs a script in the frame the long press came from (the editor may live in a frame of the page)
    private func runInPage(_ js: String) {
        if let f = menuFrame { webView.evaluateJavaScript(js, in: f, in: .page) { _ in } }
        else { webView.evaluateJavaScript(js, completionHandler: nil) }
    }

    // MARK: saving through the editor

    /// the editor saves the document in place (its own `__aeSave`; no import flag, so the same file); `done(false)` when it
    /// could not, or did not answer in time
    func saveNow(_ done: @escaping (Bool) -> Void) {
        if !gate.open { done(false); return }
        var finished = false
        func finish(_ ok: Bool) { if !finished { finished = true; done(ok) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish(false) }
        let js = "const f=window.__aeSave; if(typeof f!=='function') return false; try{ return (await f())===true }catch(e){ return false }"
        webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
            if case .success(let v) = result, let ok = v as? Bool { finish(ok) } else { finish(false) }
        }
    }

    @objc private func aiChanged() {
        webView.evaluateJavaScript("window.__iosAiEnabled&&window.__iosAiEnabled(\(AIStore.enabled));window.__iosInternetTools=\(AIStore.internetTools);window.__aeAiRefresh&&window.__aeAiRefresh()", completionHandler: nil)
    }
    /// the documents moved: the editor reads its folders again
    /// the app goes to the background or is switched away: let the editor write pending edits now, and keep the
    /// process alive a few seconds so the (asynchronous) save reaches the file.
    @objc private func leavingApp() {
        if !gate.open { return }
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "iosHWP.save") {
            UIApplication.shared.endBackgroundTask(task); task = .invalid
        }
        // the editor's own save, when there is something unsaved
        webView.evaluateJavaScript("(async function(){try{if(window.__aeDirty&&await window.__aeDirty()&&window.__aeSave) await window.__aeSave()}catch(e){}})();0", completionHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid }
        }
    }

    /// is there something in the editor that is not saved: `done(true)` when it is, or when the editor does not tell (the person is asked)
    func checkDirty(_ done: @escaping (Bool) -> Void) {
        if gate.lost { done(false); return }          // the page is gone: nothing to save from it
        var finished = false
        func finish(_ d: Bool) { if !finished { finished = true; DiagLog.shared.add("저장 안 한 변경: \(d ? "있음" : "없음")"); done(d) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(true) }
        let js = "if(typeof window.__aeDirty!=='function') return null; try{ return (await window.__aeDirty())===true }catch(e){ return null }"
        webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
            if case .success(let v) = result, let d = v as? Bool { finish(d) } else { finish(true) }
        }
    }

    @objc private func storageChanged() { webView.reload() }
    func hostAiChanged() { aiChanged() }
    @objc private func keyboardChanged(_ n: Notification) {
        guard isViewLoaded, view.window != nil else { return }
        var overlap: CGFloat = 0
        if n.name != UIResponder.keyboardWillHideNotification, let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            let f = view.convert(end, from: nil)
            // only a keyboard docked at the bottom shortens the page (a floating one covers a corner and is left)
            if f.minY < view.bounds.maxY, f.maxY >= view.bounds.maxY - 1, f.width >= view.bounds.width * 0.6 { overlap = view.bounds.maxY - f.minY }
        }
        keyboardUp = overlap > 0
        let dur = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        webBottom.constant = -overlap
        UIView.animate(withDuration: dur) { self.view.layoutIfNeeded() }
        if overlap == 0 { webView.scrollView.contentOffset = .zero }
    }

    func hostMayWrite() -> Bool { gate.open }
    func hostOpenDocument() -> String? { openPath }
    func hostDocumentMoved(to path: String) { onPathChange?(path) }

    // MARK: renaming the open document (the tab's long press)

    /// leaves the editor page: its own pagehide handlers write what it has to the file (best effort) while the file is
    /// still where it was
    func detach() { gate.left = false; leaving = true; webView.load(URLRequest(url: URL(string: "about:blank")!)) }
    private var leaving = false

    /// opens the (renamed) document in this editor again
    func reopen(path: String) {
        url = HwpWebController.makeURL(open: path)
        leaving = false; gate.left = false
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

    /// the page's process ended (memory, usually): what it held is gone. The files are not touched, nothing is reloaded by
    /// itself (a blank page that wrote would replace the document); the person reopens it from the file.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        DiagLog.shared.add("웹 화면 프로세스가 종료됨(메모리 부족 가능) → 저장을 막고 [다시 열기]를 보입니다")
        gate.lost = true
        showLost()
    }

    private func showLost() {
        guard lostView == nil else { return }
        let v = UIView(); v.backgroundColor = .systemBackground; v.translatesAutoresizingMaskIntoConstraints = false
        let t = UILabel(); t.numberOfLines = 0; t.textAlignment = .center; t.font = .preferredFont(forTextStyle: .title3)
        t.text = "편집 화면이 멈췄습니다.\n저장된 파일은 그대로입니다. 저장하지 않은 변경은 사라졌을 수 있습니다."
        var cfg = UIButton.Configuration.filled(); cfg.title = "다시 열기"
        let b = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in self?.reopenAfterLoss() })
        let st = UIStackView(arrangedSubviews: [t, b]); st.axis = .vertical; st.spacing = 20; st.alignment = .center; st.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(st); view.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: view.topAnchor), v.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor), v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            st.centerXAnchor.constraint(equalTo: v.centerXAnchor), st.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            st.leadingAnchor.constraint(greaterThanOrEqualTo: v.leadingAnchor, constant: 40), st.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -40)])
        lostView = v
    }

    private func reopenAfterLoss() {
        DiagLog.shared.add("다시 열기: 파일에서 문서를 새로 불러옴")
        lostView?.removeFromSuperview(); lostView = nil
        gate.lost = false
        webView.load(URLRequest(url: url))
    }

    // MARK: read-only view

    /// 보기 전용: nothing the person does changes the document (keys, paste, drops, taps in the text) and nothing is written
    func setReadOnly(_ on: Bool) {
        func apply() {
            gate.readOnly = on
            webView.evaluateJavaScript("window.__iosSetReadOnly&&window.__iosSetReadOnly(\(on))", completionHandler: nil)
            DiagLog.shared.add(on ? "읽기 전용 켜짐" : "읽기 전용 꺼짐")
            onReadOnlyChanged?(on)
        }
        if !on { apply(); return }
        // what was typed is written first (the gate is still open); if that does not work, the view stays editable
        saveNow { [weak self] ok in
            guard let self else { return }
            if ok { apply(); return }
            DiagLog.shared.add("읽기 전용을 켜지 못함: 먼저 저장하지 못했습니다")
            self.onReadOnlyChanged?(false)
            let a = UIAlertController(title: "읽기 전용을 켜지 못했습니다", message: "변경 내용을 먼저 저장하지 못했습니다. 저장한 뒤 다시 켜세요.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "확인", style: .default))
            self.top().present(a, animated: true)
        }
    }
    var isReadOnly: Bool { gate.readOnly }

    /// the page was left (about:blank is up): its own pagehide saves are done, so later bytes from it write nothing
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if leaving { gate.left = true }
        if gate.readOnly { webView.evaluateJavaScript("window.__iosSetReadOnly&&window.__iosSetReadOnly(true)", completionHandler: nil) }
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

    /// the document the menu's print command drew: shown in an off-screen web view and given to the iPad's print dialog
    private var printView: WKWebView?
    private func printHtml(_ html: String, title: String) {
        guard !html.isEmpty else { DiagLog.shared.add("인쇄: 내용이 비어 있음"); return }
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(scheme, forURLScheme: "office")
        cfg.setURLSchemeHandler(scheme, forURLScheme: "genoffice-app")
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 612, height: 792), configuration: cfg)
        wv.navigationDelegate = PrintLoader.shared
        PrintLoader.shared.onDone = { [weak self] ok in
            guard let self, let wv = self.printView else { return }
            DiagLog.shared.add("인쇄 문서 준비: \(ok ? "완료" : "실패")")
            let info = UIPrintInfo(dictionary: nil); info.outputType = .general; info.jobName = title
            let pc = UIPrintInteractionController.shared
            pc.printInfo = info
            pc.printFormatter = wv.viewPrintFormatter()
            pc.present(from: CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1), in: self.view, animated: true) { _, _, err in
                if let err { DiagLog.shared.add("인쇄 실패: \(err.localizedDescription)") }
                self.printView = nil
            }
        }
        printView = wv
        view.insertSubview(wv, at: 0); wv.isHidden = false; wv.alpha = 0.01
        wv.loadHTMLString(html, baseURL: URL(string: "office://localhost/hwp/"))
    }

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
    var onGenerate: (() -> Void)? = nil
    var tabID: UUID? = nil
    var onPathChange: ((String) -> Void)? = nil
    let onClose: () -> Void
    func makeUIViewController(context: Context) -> HwpWebController {
        let c = HwpWebController(open: open)
        if let tabID { EditorHub.shared.register(tabID, c) }
        c.onClose = onClose
        c.onGenerate = onGenerate
        c.onPathChange = onPathChange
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


/// tells when the print document has loaded
final class PrintLoader: NSObject, WKNavigationDelegate {
    static let shared = PrintLoader()
    var onDone: ((Bool) -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in onDone?(true); onDone = nil }   // a moment for the pictures
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onDone?(false); onDone = nil }
}
