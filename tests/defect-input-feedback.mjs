import assert from 'node:assert/strict';
import fs from 'node:fs';
const {JSDOM}=await import(process.env.JSDOM_MODULE||'jsdom');
const dom=new JSDOM('<main id="choferChecklist"></main>',{runScripts:'outside-only'}), w=dom.window;
const labels=['Tires','Coolant level','First aid kit',...Array.from({length:20},(_,i)=>'Item '+(i+4))];
const items=labels.map((label,i)=>({item_id:'item'+i,label_en:label,category:'Test',is_critical:i===0}));
let signed=[];
Object.assign(w,{C:{state:{items,inspectionId:'inspection',results:{},inspectionType:'pretrip'}},CHOFER_LANG:'en',
  $:id=>w.document.getElementById(id), t:x=>x,L:i=>i.label_en,field:(_,inner)=>inner,inputStyle:()=>'',bigBtn:()=>'',
  esc:s=>String(s??''),note(){},lset(){},rpc:async(name,args)=>{
    if(name==='driver_save_inspection_result')return 'draft';
    signed.push(JSON.parse(args.p_notes));return [{out_inspection_id:'inspection',out_completed_at:'now',out_overall_result:'fail_oos'}];
  }});
const html=fs.readFileSync(new URL('../index.html',import.meta.url),'utf8');
w.eval(html.slice(html.indexOf('  function renderChecklist(){'),html.indexOf('  WIRE.pretrip '))+';renderChecklist();');
const rows=[...w.document.querySelectorAll('[data-item]')];rows.forEach((row,i)=>row.querySelector(i<3?'.choferDef':'.choferOk').click());
w.$('choferSig').value='Tester';w.$('choferSafeNo').click();await w.$('choferComplete').onclick();
assert.match(w.$('choferCompleteFeedback').textContent,/Defect selected.*Tires; Coolant level; First aid kit/);assert.equal(signed.length,0);
for(const [i,row] of rows.slice(0,3).entries()){
  row.querySelector('.choferDefInput').value='Observed '+labels[i]; // No input or blur event.
  row.querySelector('.choferDef').click();assert.equal(row.querySelector('.choferDefInput').value,'Observed '+labels[i]);
}
await w.$('choferComplete').onclick();assert.equal(signed.length,1);
assert.equal(signed[0].items.filter(i=>i.status.startsWith('defect')).length,3);
assert.equal(signed[0].items.filter(i=>i.status==='ok').length,20);
assert.match(w.$('choferCompleteFeedback').textContent,/OUT OF SERVICE/);
console.log('PASS: 23-item form, 3 selected defects named and not counted as skipped; repeat taps retain notes; submit captures unblurred mobile text and preserves unsafe result.');
