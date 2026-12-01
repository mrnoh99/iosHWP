import Foundation

/// The native side of "AI on a document" (the role ieumoffice's mobile app plays around the editor's AI):
///  · AI is OFF until the person turns it on (설정): while off no key reaches the page and the AI panel is hidden;
///  · before the page sends document content to an AI service, the person is asked once per service (per opening),
///    in a native dialog (the page's confirm() shows as one).
/// The AI itself — the panel and the document tools (`ieum-agent`) — is in the editor bundle (office/hwp) and is not
/// touched. Injected into every frame of the editor's web view at document start.
enum AIGuard {
    /// service hosts → the name shown in the dialog
    static let hostNames: [String: String] = [
        "generativelanguage.googleapis.com": "Google Gemini", "api.openai.com": "OpenAI", "api.anthropic.com": "Anthropic Claude",
        "openrouter.ai": "OpenRouter", "api.deepseek.com": "DeepSeek", "api.x.ai": "xAI Grok", "api.mistral.ai": "Mistral",
        "api.moonshot.ai": "Kimi", "open.bigmodel.cn": "GLM", "dashscope.aliyuncs.com": "Qwen", "api.upstage.ai": "Upstage Solar",
        "api.exaone.ai": "EXAONE", "factchat-cloud.mindlogic.ai": "BAZE",
    ]

    static func source(enabled: Bool, internet: Bool) -> String {
        let names = (try? JSONSerialization.data(withJSONObject: hostNames)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        (function(){
          // AI on/off: the panel and its entry points are hidden while off
          var css=document.createElement('style'); css.id='ios-ai-off';
          css.textContent='.ai-dock,aside.copilot,button.ai-entry,#ae-ai-toggle{display:none!important}';
          window.__iosAiEnabled=function(on){
            if(on){ if(css.parentNode) css.parentNode.removeChild(css); }
            else if(!css.parentNode){ (document.head||document.documentElement).appendChild(css); }
          };
          window.__iosAiEnabled(\(enabled ? "true" : "false"));
          // internet tools for the AI (the editor bundle asks the app: see BundlePatch)
          window.__iosInternetTools=\(internet ? "true" : "false");
          window.__iosConfirmAddresses=function(tool,addresses){
            var list=(addresses||[]).join('\\n');
            return window.confirm('AI가 인터넷 주소의 내용을 가져오려 합니다.\\n\\n'+list+'\\n\\n허용할까요?');
          };
          // outbound content: ask once per service before a request with a body goes to an https service
          if(window.__iosFetchGuard) return; window.__iosFetchGuard=true;
          var of=window.fetch; if(!of) return;
          var names=\(names), ok={};
          // other https sites (web search, pages the AI reads) cannot be reached from the page (CORS): the app fetches them
          function viaApp(u,input,init){
            var h={}, src=(init&&init.headers)||(input&&input.headers)||{};
            if(src.forEach&&typeof src.forEach==='function'&&!Array.isArray(src)){ src.forEach(function(v,k){h[k]=v}); }
            else if(Array.isArray(src)){ src.forEach(function(p){h[p[0]]=p[1]}); }
            else { for(var k in src) h[k]=src[k]; }
            var body=(init&&init.body);
            if(body!==undefined&&body!==null&&typeof body!=='string') return null;
            var m=String((init&&init.method)||(input&&input.method)||'GET').toUpperCase();
            return of.call(window,'office://localhost/__ae/AEHttp/fetch',{method:'POST',signal:init&&init.signal,
              body:JSON.stringify({url:u.href,method:m,headers:h,body:body===undefined?null:body})});
          }
          window.fetch=function(input,init){
            try{
              var url=typeof input==='string'?input:((input&&input.url)||String(input));
              var u=new URL(url,location.href);
              var method=String((init&&init.method)||(input&&input.method)||'GET').toUpperCase();
              if(u.protocol==='https:'&&method!=='GET'&&method!=='HEAD'&&!ok[u.host]){
                var n=names[u.host]||u.host;
                var known=!!names[u.host];
                if(!window.confirm(known?('편집 중인 문서의 내용이 AI 서비스('+n+')로 전송됩니다.\\n계속할까요?'):('AI가 인터넷 서비스('+n+')로 요청을 보내려 합니다.\\n계속할까요?'))){
                  return Promise.reject(new DOMException('사용자가 전송을 취소했습니다.','AbortError'));
                }
                ok[u.host]=1;
              }
              if(u.protocol==='https:'&&!names[u.host]&&window.__iosInternetTools===true){
                var r=viaApp(u,input,init); if(r) return r;
              }
            }catch(e){}
            return of.apply(this,arguments);
          };
        })();
        """
    }
}
