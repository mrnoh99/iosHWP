import Foundation

/// 그림 마스크 (Keynote 방식): a rectangular frame over the picture. The picture keeps its original bytes; only the frame (the
/// picture's size) and the part of the picture that is shown (the HWP crop margins) change, so it can be moved / scaled / opened again.
///  · StudioPatch — the studio bundle keeps its engine inside a closure; while serving it one line is added that hands the engine
///    and the input handler to the page (window.__iosStudio). If the text to anchor on is not found nothing is changed.
///  · script — a "마스크" button that appears while a picture is selected, and the editor it opens.
enum StudioPatch {
    private static let lock = NSLock()
    private static var cache: [Int: Data] = [:]
    static let anchor = "window.rhwpStudio={notifySaved:o=>tI(o),"
    static let replacement = "window.__iosStudio={get wasm(){return M},get input(){return q},get bus(){return U}};window.rhwpStudio={notifySaved:o=>tI(o),"

    static func apply(_ data: Data) -> Data {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[data.count] { return c }
        guard let r = data.range(of: Data(anchor.utf8)) else { return data }
        var d = data
        d.replaceSubrange(r, with: Data(replacement.utf8))
        cache[data.count] = d
        return d
    }
}

enum PictureMask {
    static let script = #"""
(function(){
  if(window.__iosMaskUI) return; window.__iosMaskUI=1;
  function st(){ return window.__iosStudio }
  // after a change of a picture the pages are drawn again once more (a quick series of changes can leave an old drawing under the new one)
  var rfT=null;
  function redraw(){
    clearTimeout(rfT);
    rfT=setTimeout(function(){
      try{ var s=st(); if(s&&s.bus&&s.bus.emit) s.bus.emit('document-changed') }catch(e){}
      try{ var s2=st(); if(s2&&s2.input&&s2.input.renderPictureObjectSelection) s2.input.renderPictureObjectSelection() }catch(e){}
    },250);
  }
  var wrapBusy=0;
  function log(m){ try{ window.webkit.messageHandlers.iosHWP.postMessage({action:'log',text:String(m)}) }catch(e){} }
  function selRef(){ try{ var s=st(); if(!s||!s.input||!s.input.cursor) return null; var r=s.input.cursor.getSelectedPictureRef(); return (r&&r.type==='image')?r:null }catch(e){ return null } }
  var css=document.createElement('style');
  css.textContent='#ios-mask-chip{position:fixed;left:50%;bottom:22px;transform:translateX(-50%);z-index:2147483000;display:flex;gap:10px}'
   +'#ios-mask-chip button{padding:12px 22px;border-radius:24px;border:0;background:#0a84ff;color:#fff;font:600 16px -apple-system,sans-serif;box-shadow:0 4px 16px rgba(0,0,0,.35)}'
   +'#ios-wrap{position:fixed;left:50%;bottom:78px;transform:translateX(-50%);z-index:2147483001;background:#2c2c2e;border-radius:14px;padding:6px;display:flex;flex-direction:column;box-shadow:0 6px 24px rgba(0,0,0,.45)}'
   +'#ios-wrap button{border:0;background:transparent;color:#fff;font:600 16px -apple-system,sans-serif;padding:12px 22px;text-align:left}'
   +'#ios-wrap button.on{color:#0a84ff}'
   +'#ios-mask{position:fixed;inset:0;z-index:2147483600;background:#1c1c1e;display:flex;flex-direction:column;font-family:-apple-system,sans-serif;color:#fff;touch-action:none;user-select:none;-webkit-user-select:none}'
   +'#ios-mask .bar{display:flex;align-items:center;gap:10px;padding:12px 16px;background:#2c2c2e}'
   +'#ios-mask .bar b{flex:1;text-align:center;font-size:16px}'
   +'#ios-mask button{border:0;border-radius:8px;padding:9px 16px;font:600 15px -apple-system,sans-serif;background:#48484a;color:#fff}'
   +'#ios-mask button.ok{background:#0a84ff}'
   +'#ios-mask .stage{position:relative;flex:1;overflow:hidden;touch-action:none}'
   +'#ios-mask .stage img{position:absolute;pointer-events:none;max-width:none}'
   +'#ios-mask .frame{position:absolute;overflow:hidden;outline:2px solid #ffd60a;touch-action:none}'
   +'#ios-mask .frame img{position:absolute;pointer-events:none;max-width:none}'
   +'#ios-mask .h{position:absolute;width:26px;height:26px;margin:-13px 0 0 -13px;border-radius:50%;background:#ffd60a;border:2px solid #000;touch-action:none}'
   +'#ios-mask .foot{display:flex;align-items:center;gap:12px;padding:12px 18px;background:#2c2c2e;font-size:14px}'
   +'#ios-mask .foot input{flex:1}';
  (document.head||document.documentElement).appendChild(css);

  function toast(t){ var d=document.createElement('div'); d.textContent=t; d.style.cssText='position:fixed;left:50%;bottom:80px;transform:translateX(-50%);z-index:2147483647;background:rgba(0,0,0,.85);color:#fff;padding:10px 18px;border-radius:14px;font:15px -apple-system,sans-serif'; document.body.appendChild(d); setTimeout(function(){ d.remove() },2600) }

  // ---- 그림 옮기기: a finger (and a Pencil) drags a selected picture ---------------------------------------------------
  // The editor moves a picture only for a mouse press inside the selected picture, and not for one that is "treated as a character".
  // Fingers make no mouse events (they scroll): a drag that starts inside the selected picture is turned into mouse events here.
  function pic(x,y){
    try{
      var s=st(), ref=selRef(); if(!s||!ref) return null;
      var q=s.input, bb=q.findPictureBbox(ref); if(!bb) return null;
      var sc=q.container.querySelector('#scroll-content'); if(!sc) return null;
      var Z=q.viewportManager.getZoom(), C=sc.getBoundingClientRect(), cx=x-C.left, cy=y-C.top;
      var pg=q.virtualScroll.getPageAtPoint(cx,cy), off=q.virtualScroll.getPageOffset(pg), left=q.virtualScroll.getPageLeftResolved(pg,sc.clientWidth);
      var R=(cx-left)/Z, L=(cy-off)/Z;
      if(pg!==bb.pageIndex||R<bb.x||R>bb.x+bb.w||L<bb.y||L>bb.y+bb.h) return null;
      var props=null; try{ props=s.wasm.getPictureProperties(ref.sec,ref.ppi,ref.ci) }catch(e){}
      return {ref:ref,props:props};
    }catch(e){ return null }
  }
  function floatIt(h){
    // an inline picture ("글자처럼 취급") cannot be dragged: it is made a floating one (자리 차지), kept where it is in the text
    var s=st(), r=h.ref;
    try{
      s.input.executeOperation({kind:'snapshot',operationType:'objectProps',operation:function(){ s.wasm.setPictureProperties(r.sec,r.ppi,r.ci,{treatAsChar:false,textWrap:'TopAndBottom',vertRelTo:'Para',horzRelTo:'Para',vertAlign:'Top',horzAlign:'Left',vertOffset:0,horzOffset:0}); return s.input.getCursorPosition() }});
      try{ s.input.renderPictureObjectSelection() }catch(e){} redraw();
      log('그림을 글자처럼 취급 해제(끌 수 있게)');
    }catch(e){ log('글자처럼 취급 해제 실패: '+(e&&e.message||e)) }
  }
  function mev(type,el,x,y,btn){ el.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,button:0,buttons:btn,detail:1})) }
  var fdrag=null, lastSel='';
  setInterval(function(){   // 진단: what the selected picture is
    var r=selRef(), k=r?(r.sec+','+r.ppi+','+r.ci):''; if(k===lastSel) return; lastSel=k;
    if(r){ try{ var p=st().wasm.getPictureProperties(r.sec,r.ppi,r.ci); log('그림 선택: 글자처럼='+p.treatAsChar+' 배치='+p.textWrap+' 기준='+p.horzRelTo+'/'+p.vertRelTo+' 위치='+p.horzOffset+','+p.vertOffset+' 크기='+p.width+'x'+p.height) }catch(e){} }
  },500);
  document.addEventListener('touchstart',function(e){
    if(fdrag||document.getElementById('ios-mask')) return;
    var t=e.changedTouches[0]; if(!t||t.touchType==='stylus'||e.touches.length!==1) return;
    var sc=document.getElementById('scroll-container'); if(sc&&sc.style&&sc.style.cursor==='crosshair') return;   // placing: its own path
    var el=e.target; if(!el||!el.closest||!el.closest('canvas, #scroll-container')) return;
    var h=pic(t.clientX,t.clientY); if(!h) return;
    fdrag={id:t.identifier,x:t.clientX,y:t.clientY,h:h,moved:false};
  },{capture:true,passive:true});
  document.addEventListener('touchmove',function(e){
    if(!fdrag) return;
    var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===fdrag.id) t=e.changedTouches[i];
    if(!t) return;
    if(!fdrag.moved){
      if(Math.abs(t.clientX-fdrag.x)<10&&Math.abs(t.clientY-fdrag.y)<10) return;
      fdrag.moved=true;
      if(fdrag.h.props&&fdrag.h.props.treatAsChar){ floatIt(fdrag.h); toast('글자처럼 취급을 풀었습니다. 그림을 다시 끌어 옮기세요'); fdrag.dead=true; e.preventDefault(); return }
      fdrag.el=document.elementFromPoint(fdrag.x,fdrag.y)||document.body;
      mev('mousedown',fdrag.el,fdrag.x,fdrag.y,1);
      log('손가락으로 그림 옮기기 시작');
    }
    e.preventDefault();
    if(fdrag.dead) return;
    mev('mousemove',document.elementFromPoint(t.clientX,t.clientY)||document.body,t.clientX,t.clientY,1);
  },{capture:true,passive:false});
  function fend(e){
    if(!fdrag) return;
    var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===fdrag.id) t=e.changedTouches[i];
    if(!t) return;
    var d=fdrag; fdrag=null;
    if(d.moved&&!d.dead){ mev('mouseup',document.elementFromPoint(t.clientX,t.clientY)||document.body,t.clientX,t.clientY,0); log('손가락으로 그림 옮기기 끝') }
  }
  document.addEventListener('touchend',fend,true); document.addEventListener('touchcancel',fend,true);
  // a Pencil press on an inline picture: it is made movable first (the editor would ignore the drag)
  document.addEventListener('mousedown',function(e){
    if(e.isTrusted||e.button!==0||e.shiftKey||fdrag) return;
    var h=pic(e.clientX,e.clientY); if(!h||!h.props||!h.props.treatAsChar) return;
    e.stopImmediatePropagation(); e.preventDefault();
    floatIt(h); toast('글자처럼 취급을 풀었습니다. 그림을 다시 끌어 옮기세요');
  },true);

  var chip=null, wrapMenu=null;
  var WRAPS=[['어울림 (글자가 그림 옆을 감쌈)','Square'],['빽빽하게 (그림 모양 따라 감쌈)','Tight'],['자리 차지 (줄 단위, 그림 위·아래로 글자)','TopAndBottom'],['글 앞으로 (그림이 글자 위)','InFrontOfText'],['글 뒤로 (그림이 글자 뒤)','BehindText'],['글자처럼 취급','char']];
  function closeWrap(){ if(wrapMenu){ wrapMenu.remove(); wrapMenu=null } }
  function openWrap(){
    closeWrap(); var s=st(), r=selRef(); if(!s||!r) return;
    if(r.cellPath||r.headerFooter){ toast('표 안이나 머리글·바닥글의 그림은 여기서 배치를 바꿀 수 없습니다. 개체 속성을 쓰세요'); return }
    var P; try{ P=s.wasm.getPictureProperties(r.sec,r.ppi,r.ci) }catch(e){ return }
    var cur=P.treatAsChar?'char':P.textWrap;
    wrapMenu=document.createElement('div'); wrapMenu.id='ios-wrap';
    WRAPS.forEach(function(w){
      var b=document.createElement('button'); b.textContent=w[0]; if(w[1]===cur) b.className='on';
      b.addEventListener('pointerdown',function(e){ e.preventDefault() });
      b.addEventListener('click',function(){
        if(Date.now()<wrapBusy) return;   // one change at a time
        wrapBusy=Date.now()+600;
        var patch=w[1]==='char'?{treatAsChar:true}:{treatAsChar:false,textWrap:w[1]};
        try{
          s.input.executeOperation({kind:'snapshot',operationType:'objectProps',operation:function(){ s.wasm.setPictureProperties(r.sec,r.ppi,r.ci,patch); return s.input.getCursorPosition() }});
          try{ s.input.renderPictureObjectSelection() }catch(e){} redraw();
          log('그림 배치: '+w[0]);
        }catch(e){ log('그림 배치 실패: '+(e&&e.message||e)); toast('배치를 바꾸지 못했습니다') }
        closeWrap();
      });
      wrapMenu.appendChild(b);
    });
    document.body.appendChild(wrapMenu);
  }
  function showChip(on){
    if(on&&!chip){
      chip=document.createElement('div'); chip.id='ios-mask-chip';
      var w=document.createElement('button'); w.textContent='⇆ 배치'; var m=document.createElement('button'); m.textContent='▭ 마스크';
      [w,m].forEach(function(b){ b.addEventListener('pointerdown',function(e){ e.preventDefault() }) });
      w.addEventListener('click',function(e){ e.preventDefault(); if(wrapMenu) closeWrap(); else openWrap() });
      m.addEventListener('click',function(e){ e.preventDefault(); closeWrap(); openEditor() });
      chip.appendChild(w); chip.appendChild(m);
      document.body.appendChild(chip);
    } else if(!on&&chip){ chip.remove(); chip=null; closeWrap() }
  }
  // 새 그림의 기본 배치: 글자가 그림 옆을 감싸는 "어울림" (줄 단위로 비켜 가려면 ⇆ 배치에서 "자리 차지")
  function defaultWrap(){
    var t=window.__iosPlacedAt; if(!t) return;
    if(Date.now()-t>8000){ window.__iosPlacedAt=0; return }
    var r=selRef(), s=st(); if(!r||!s||r.cellPath||r.headerFooter) return;
    window.__iosPlacedAt=0;
    try{
      s.input.executeOperation({kind:'snapshot',operationType:'objectProps',operation:function(){ s.wasm.setPictureProperties(r.sec,r.ppi,r.ci,{textWrap:'Square'}); return s.input.getCursorPosition() }});
      try{ s.input.renderPictureObjectSelection() }catch(e){} redraw();
      log('새 그림 기본 배치: 어울림');
    }catch(e){ log('기본 배치 지정 실패: '+(e&&e.message||e)) }
  }
  function dialogOpen(){ return !!document.querySelector('.modal-overlay, .dialog-wrap') }
  setInterval(function(){ if(document.getElementById('ios-mask')) return; defaultWrap(); showChip(!!selRef()&&!dialogOpen()) },400);

  function openEditor(){
    var s=st(), ref=selRef(); if(!s||!ref) return;
    if(ref.cellPath||ref.headerFooter){ toast('표 안이나 머리글·바닥글의 그림은 마스크를 지원하지 않습니다'); return }
    var P; try{ P=s.wasm.getPictureProperties(ref.sec,ref.ppi,ref.ci) }catch(e){ toast('그림 정보를 읽지 못했습니다'); log('마스크: 속성 읽기 실패 '+e); return }
    var bytes, mime;
    try{ bytes=s.wasm.getControlImageData(ref.sec,ref.ppi,ref.ci,'[]'); mime=s.wasm.getControlImageMime(ref.sec,ref.ppi,ref.ci,'[]')||'image/png' }catch(e){ toast('원본 그림을 읽지 못했습니다'); log('마스크: 원본 읽기 실패 '+e); return }
    var url=URL.createObjectURL(new Blob([bytes],{type:mime}));
    var Ew=P.cropExtentWidth||P.originalWidth||P.width, Eh=P.cropExtentHeight||P.originalHeight||P.height;
    var cL=P.cropLeft||0,cR=P.cropRight||0,cT=P.cropTop||0,cB=P.cropBottom||0;
    var visW=Math.max(1,Ew-cL-cR), visH=Math.max(1,Eh-cT-cB);
    var sx=P.width/visW, sy=P.height/visH;          // document units per picture unit (kept as it is)
    showChip(false);
    var ov=document.createElement('div'); ov.id='ios-mask';
    ov.innerHTML='<div class="bar"><button class="x">취소</button><b>마스크 — 사진을 끌어 위치, 두 손가락(또는 아래 막대)으로 크기, 노란 점으로 틀 조절</b><button class="r">원래대로</button><button class="ok">완료</button></div>'
      +'<div class="stage"><img class="bg"><div class="frame"><img class="fg"></div></div>'
      +'<div class="foot"><span>사진 크기</span><input type="range" min="100" max="500" value="100"><span class="pct">100%</span></div>';
    document.body.appendChild(ov);
    var stage=ov.querySelector('.stage'), bg=ov.querySelector('.bg'), fg=ov.querySelector('.fg'), fr=ov.querySelector('.frame'), rng=ov.querySelector('input'), pct=ov.querySelector('.pct');
    var HN=['nw','n','ne','e','se','s','sw','w'], hs={};
    HN.forEach(function(n){ var h=document.createElement('div'); h.className='h'; h.dataset.n=n; stage.appendChild(h); hs[n]=h });
    var ix,iy,iw,ih, fx,fy,fw,fh, minIw=0;
    function layout(){
      var SW=stage.clientWidth, SH=stage.clientHeight, pad=40, k=Math.min((SW-pad*2)/Ew,(SH-pad*2)/Eh);
      return {SW:SW,SH:SH,k:k};
    }
    function init(){
      var L=layout(); iw=Ew*L.k; ih=Eh*L.k; ix=(L.SW-iw)/2; iy=(L.SH-ih)/2;
      fx=ix+cL/Ew*iw; fy=iy+cT/Eh*ih; fw=visW/Ew*iw; fh=visH/Eh*ih;
      minIw=iw; zoom0=iw; draw();
    }
    var zoom0=1;
    function clampImage(){   // the picture always covers the frame
      var minW=Math.max(fw, fh*Ew/Eh); if(iw<minW){ iw=minW; ih=iw*Eh/Ew; }
      if(ix>fx) ix=fx; if(iy>fy) iy=fy;
      if(ix+iw<fx+fw) ix=fx+fw-iw; if(iy+ih<fy+fh) iy=fy+fh-ih;
    }
    function draw(){
      clampImage();
      bg.src=url; fg.src=url;
      [bg,fg].forEach(function(im){ im.style.width=iw+'px'; im.style.height=ih+'px' });
      bg.style.left=ix+'px'; bg.style.top=iy+'px'; bg.style.opacity='.35';
      fr.style.left=fx+'px'; fr.style.top=fy+'px'; fr.style.width=fw+'px'; fr.style.height=fh+'px';
      fg.style.left=(ix-fx)+'px'; fg.style.top=(iy-fy)+'px';
      var pos={nw:[fx,fy],n:[fx+fw/2,fy],ne:[fx+fw,fy],e:[fx+fw,fy+fh/2],se:[fx+fw,fy+fh],s:[fx+fw/2,fy+fh],sw:[fx,fy+fh],w:[fx,fy+fh/2]};
      HN.forEach(function(n){ hs[n].style.left=pos[n][0]+'px'; hs[n].style.top=pos[n][1]+'px' });
      var z=Math.round(iw/zoom0*100); pct.textContent=z+'%'; if(+rng.value!==z) rng.value=Math.max(100,Math.min(500,z));
    }
    var imgNW=1; bg.onload=function(){ imgNW=bg.naturalWidth||1 };
    bg.onerror=function(){ toast('이 그림 형식은 마스크 편집 화면에서 열 수 없습니다'); close() };
    function close(){ try{ URL.revokeObjectURL(url) }catch(e){} ov.remove() }
    function scaleAbout(f,cx,cy){   // scale the picture about a stage point
      var niw=Math.max(Math.max(fw,fh*Ew/Eh),Math.min(zoom0*5,iw*f)), r=niw/iw;
      ix=cx-(cx-ix)*r; iy=cy-(cy-iy)*r; iw=niw; ih=iw*Eh/Ew;
    }
    rng.addEventListener('input',function(){ scaleAbout(+rng.value/100*zoom0/iw, fx+fw/2, fy+fh/2); draw() });

    // pointers: one finger/pencil drags the picture inside the frame (or a handle resizes the frame), two fingers scale it
    var ptrs=new Map(), mode=null, st0=null;
    stage.addEventListener('pointerdown',function(e){
      try{ stage.setPointerCapture(e.pointerId) }catch(x){}
      ptrs.set(e.pointerId,{x:e.clientX,y:e.clientY});
      var rc=stage.getBoundingClientRect();
      if(ptrs.size===1){
        var hn=e.target&&e.target.dataset&&e.target.dataset.n;
        mode=hn?{t:'h',n:hn}:{t:'pan'};
        st0={x:e.clientX,y:e.clientY,ix:ix,iy:iy,fx:fx,fy:fy,fw:fw,fh:fh};
      } else if(ptrs.size===2){
        var a=Array.from(ptrs.values()); mode={t:'pinch'};
        st0={d:Math.hypot(a[0].x-a[1].x,a[0].y-a[1].y),iw:iw,iw0:iw,mx:(a[0].x+a[1].x)/2-rc.left,my:(a[0].y+a[1].y)/2-rc.top,ix:ix,iy:iy};
      }
      e.preventDefault();
    });
    stage.addEventListener('pointermove',function(e){
      if(!ptrs.has(e.pointerId)) return; ptrs.set(e.pointerId,{x:e.clientX,y:e.clientY});
      if(!mode) return;
      if(mode.t==='pan'){ ix=st0.ix+(e.clientX-st0.x); iy=st0.iy+(e.clientY-st0.y); draw() }
      else if(mode.t==='pinch'&&ptrs.size>=2){
        var a=Array.from(ptrs.values()), d=Math.hypot(a[0].x-a[1].x,a[0].y-a[1].y);
        iw=st0.iw0; ix=st0.ix; iy=st0.iy; ih=iw*Eh/Ew; scaleAbout(d/st0.d,st0.mx,st0.my); draw();
      } else if(mode.t==='h'){
        var dx=e.clientX-st0.x, dy=e.clientY-st0.y, n=mode.n, l=st0.fx, t=st0.fy, r=st0.fx+st0.fw, b=st0.fy+st0.fh, mn=40;
        if(n.indexOf('w')>=0) l=Math.min(r-mn,Math.max(ix,st0.fx+dx));
        if(n.indexOf('e')>=0) r=Math.max(l+mn,Math.min(ix+iw,st0.fx+st0.fw+dx));
        if(n.indexOf('n')>=0) t=Math.min(b-mn,Math.max(iy,st0.fy+dy));
        if(n.indexOf('s')>=0) b=Math.max(t+mn,Math.min(iy+ih,st0.fy+st0.fh+dy));
        fx=l; fy=t; fw=r-l; fh=b-t; draw();
      }
      e.preventDefault();
    });
    function up(e){ ptrs.delete(e.pointerId); if(ptrs.size===0){ mode=null } else if(ptrs.size===1){ mode={t:'pan'}; var p=Array.from(ptrs.values())[0]; st0={x:p.x,y:p.y,ix:ix,iy:iy} } }
    stage.addEventListener('pointerup',up); stage.addEventListener('pointercancel',up);

    ov.querySelector('.x').addEventListener('click',close);
    ov.querySelector('.r').addEventListener('click',function(){   // show the whole picture again
      var L=layout(); iw=Ew*L.k; ih=Eh*L.k; ix=(L.SW-iw)/2; iy=(L.SH-ih)/2; fx=ix; fy=iy; fw=iw; fh=ih; zoom0=iw; draw();
    });
    ov.querySelector('.ok').addEventListener('click',function(){
      var kx=Ew/iw, ky=Eh/ih;
      var nL=Math.max(0,Math.round((fx-ix)*kx)), nT=Math.max(0,Math.round((fy-iy)*ky));
      var nR=Math.max(0,Math.round((ix+iw-(fx+fw))*kx)), nB=Math.max(0,Math.round((iy+ih-(fy+fh))*ky));
      var patch={cropLeft:nL,cropTop:nT,cropRight:nR,cropBottom:nB,
                 width:Math.max(100,Math.round((Ew-nL-nR)*sx)), height:Math.max(100,Math.round((Eh-nT-nB)*sy))};
      try{
        s.input.executeOperation({kind:'snapshot',operationType:'objectProps',operation:function(){ s.wasm.setPictureProperties(ref.sec,ref.ppi,ref.ci,patch); return s.input.getCursorPosition() }});
        try{ s.input.renderPictureObjectSelection() }catch(e){} redraw();
        log('마스크 적용: '+JSON.stringify(patch));
        close();
      }catch(e){ log('마스크 적용 실패: '+(e&&e.message||e)); toast('마스크를 적용하지 못했습니다') }
    });
    // wait for the picture to know its size before the first draw
    bg.src=url; fg.src=url; setTimeout(init,0);
    window.addEventListener('resize',function(){ if(document.getElementById('ios-mask')) init() });
  }
})();
"""#
}
