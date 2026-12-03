import Foundation

/// 표 편집 시트 (touch): while the caret is in a table a "▦ 표" button shows; it opens a sheet of large buttons that run the editor's own
/// table commands (the same ones the menu has: add / delete rows and columns, merge, split, equal sizes, delete table) and a "범위 선택"
/// switch, with which a finger drag over the cells selects a block of cells (a finger scrolls otherwise; a mouse / Pencil already can).
enum TableSheet {
    static let script = #"""
(function(){
  if(window.__iosTableSheet) return; window.__iosTableSheet=1;
  function P(){ return window.rhwpStudio&&window.rhwpStudio.plugins }
  function log(m){ try{ window.webkit.messageHandlers.iosHWP.postMessage({action:'log',text:String(m)}) }catch(e){} }
  function en(id){ try{ return !!P().isEnabled(id) }catch(e){ return false } }
  function inTable(){ return en('table:insert-row-below')||en('table:cell-merge')||en('table:delete') }
  var css=document.createElement('style');
  css.textContent='#ios-tbl-chip{position:fixed;left:16px;bottom:22px;z-index:2147482900;padding:12px 18px;border-radius:24px;border:0;background:#34c759;color:#fff;font:600 16px -apple-system,sans-serif;box-shadow:0 4px 16px rgba(0,0,0,.35)}'
   +'#ios-tbl{position:fixed;left:0;right:0;bottom:0;z-index:2147483100;background:#2c2c2e;color:#fff;border-radius:16px 16px 0 0;padding:12px 14px 22px;font-family:-apple-system,sans-serif;box-shadow:0 -6px 24px rgba(0,0,0,.45);user-select:none;-webkit-user-select:none}'
   +'#ios-tbl .hd{display:flex;align-items:center;justify-content:space-between;margin-bottom:10px;font-weight:600;font-size:15px}'
   +'#ios-tbl .g{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}'
   +'#ios-tbl button{border:0;border-radius:10px;padding:13px 6px;font:600 14px -apple-system,sans-serif;background:#48484a;color:#fff}'
   +'#ios-tbl button:disabled{opacity:.35}'
   +'#ios-tbl button.on{background:#0a84ff}'
   +'#ios-tbl button.d{background:#8e2a2a}'
   +'#ios-tbl .sub{font-size:12px;opacity:.7;margin:10px 0 6px}';
  (document.head||document.documentElement).appendChild(css);

  var ITEMS=[
    ['위에 줄 추가','table:insert-row-above'],['아래에 줄 추가','table:insert-row-below'],['왼쪽에 칸 추가','table:insert-col-left'],['오른쪽에 칸 추가','table:insert-col-right'],
    ['줄 삭제','table:delete-row','d'],['칸 삭제','table:delete-col','d'],['셀 합치기','table:cell-merge'],['셀 나누기','table:cell-split'],
    ['너비 같게','table:cell-width-equal'],['높이 같게','table:cell-height-equal'],['셀 속성','table:cell-props'],['표 지우기','table:delete','d']
  ];
  var chip=null, sheet=null, rangeMode=false, armed=null, timer=null;
  function toast(t){ var d=document.createElement('div'); d.textContent=t; d.style.cssText='position:fixed;left:50%;bottom:90px;transform:translateX(-50%);z-index:2147483647;background:rgba(0,0,0,.85);color:#fff;padding:10px 18px;border-radius:14px;font:15px -apple-system,sans-serif'; document.body.appendChild(d); setTimeout(function(){ d.remove() },2200) }
  function refresh(){
    if(!sheet) return;
    sheet.querySelectorAll('button[data-c]').forEach(function(b){ b.disabled=!en(b.dataset.c) });
    var r=sheet.querySelector('button.rng'); if(r) r.className='rng'+(rangeMode?' on':'');
  }
  function run(id,label){
    if(id==='table:delete'){
      if(armed!==id){ armed=id; var b=sheet.querySelector('[data-c="'+id+'"]'); if(b){ b.textContent='한 번 더 누르면 삭제' } clearTimeout(timer); timer=setTimeout(function(){ armed=null; var b2=sheet&&sheet.querySelector('[data-c="'+id+'"]'); if(b2) b2.textContent=label },3000); return }
      armed=null; clearTimeout(timer);
    }
    try{
      var r=P().execute(id,undefined,{allowDialog:true});
      log('표 명령 '+id+' → '+JSON.stringify(r&&{ok:r.ok,reason:r.reason}));
      if(r&&r.ok===false&&r.reason) toast('실행하지 못했습니다 ('+r.reason+')');
    }catch(e){ log('표 명령 실패 '+id+': '+(e&&e.message||e)); toast('실행하지 못했습니다') }
    setTimeout(refresh,150);
  }
  function openSheet(){
    if(sheet) return;
    sheet=document.createElement('div'); sheet.id='ios-tbl';
    var h='<div class="hd"><span>▦ 표 편집</span><button class="x" style="padding:6px 14px">닫기</button></div><div class="g">';
    ITEMS.forEach(function(it){ h+='<button data-c="'+it[1]+'" data-l="'+it[0]+'" class="'+(it[2]||'')+'">'+it[0]+'</button>' });
    h+='</div><div class="sub">셀 여러 칸을 고르려면 켜고 손가락으로 끌어 보세요 (켠 동안은 화면이 스크롤되지 않습니다)</div><div class="g"><button class="rng" style="grid-column:span 4">범위 선택 켜기/끄기</button></div>';
    sheet.innerHTML=h; document.body.appendChild(sheet);
    sheet.addEventListener('pointerdown',function(e){ e.preventDefault() });   // the caret / selection stay where they are
    sheet.addEventListener('click',function(e){
      var b=e.target.closest&&e.target.closest('button'); if(!b) return;
      if(b.classList.contains('x')){ closeSheet(); return }
      if(b.classList.contains('rng')){ rangeMode=!rangeMode; toast(rangeMode?'범위 선택 켜짐: 셀 위를 끌어 보세요':'범위 선택 꺼짐'); refresh(); return }
      if(b.dataset.c) run(b.dataset.c,b.dataset.l);
    });
    refresh();
    window.__iosTblRefresh=setInterval(refresh,500);
  }
  function closeSheet(){ if(sheet){ sheet.remove(); sheet=null } clearInterval(window.__iosTblRefresh); rangeMode=false; armed=null }
  function showChip(on){
    if(on&&!chip&&!sheet){
      chip=document.createElement('button'); chip.id='ios-tbl-chip'; chip.textContent='▦ 표';
      chip.addEventListener('pointerdown',function(e){ e.preventDefault() });
      chip.addEventListener('click',function(e){ e.preventDefault(); chip.remove(); chip=null; openSheet() });
      document.body.appendChild(chip);
    } else if(!on&&chip){ chip.remove(); chip=null }
  }
  setInterval(function(){
    if(document.getElementById('ios-mask')){ showChip(false); return }
    var t=inTable(), dlg=!!document.querySelector('.modal-overlay, .dialog-wrap');
    if(!sheet) showChip(t&&!dlg);
    else if(!t&&!rangeMode){ /* left the table: the sheet goes */ setTimeout(function(){ if(!inTable()) closeSheet() },600) }
  },400);

  // 범위 선택: a finger drag over cells is a mouse drag
  var drag=null;
  function mev(type,x,y,btn){ var el=document.elementFromPoint(x,y)||document.body; el.dispatchEvent(new MouseEvent(type,{bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,button:0,buttons:btn,detail:1})) }
  document.addEventListener('touchstart',function(e){
    if(!rangeMode||drag||e.touches.length!==1) return;
    var t=e.changedTouches[0]; if(!t||t.touchType==='stylus') return;
    if(!e.target||!e.target.closest||!e.target.closest('canvas, #scroll-container')) return;
    drag={id:t.identifier,x:t.clientX,y:t.clientY,moved:false};
  },{capture:true,passive:true});
  document.addEventListener('touchmove',function(e){
    if(!drag) return;
    var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===drag.id) t=e.changedTouches[i];
    if(!t) return;
    if(!drag.moved){ if(Math.abs(t.clientX-drag.x)<8&&Math.abs(t.clientY-drag.y)<8) return; drag.moved=true; mev('mousedown',drag.x,drag.y,1); log('손가락으로 셀 범위 선택 시작') }
    e.preventDefault(); mev('mousemove',t.clientX,t.clientY,1);
  },{capture:true,passive:false});
  function end(e){
    if(!drag) return;
    var t=null; for(var i=0;i<e.changedTouches.length;i++) if(e.changedTouches[i].identifier===drag.id) t=e.changedTouches[i];
    if(!t) return; var d=drag; drag=null;
    if(d.moved){ mev('mouseup',t.clientX,t.clientY,0); log('셀 범위 선택 끝'); setTimeout(refresh,200) }
  }
  document.addEventListener('touchend',end,true); document.addEventListener('touchcancel',end,true);
})();
"""#
}
