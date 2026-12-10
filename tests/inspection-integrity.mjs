import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const {PGlite}=await import(process.env.PGLITE_MODULE||'@electric-sql/pglite');
const db=new PGlite(),id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0'),T=id(1),A=id(2),B=id(3);
await db.exec(`
create schema fleet;
create table fleet.inspection(inspection_id uuid primary key,tenant_id uuid,vehicle_id uuid,template_id uuid,inspection_type text,inspection_date date default current_date, completed_at timestamptz,updated_at timestamptz,overall_result text check(overall_result in ('pass','pass_with_defects','fail_oos')),driver_signature_name text,signature_blob text,notes text,superseded boolean default false);
create table fleet.inspection_item(item_id uuid primary key,template_id uuid,code text,label_en text,label_es text,sort_order int,is_critical boolean,applies_to_pretrip boolean,applies_to_posttrip boolean);
create table fleet.inspection_result(result_id uuid default gen_random_uuid(),inspection_id uuid,item_id uuid,status text check(status in ('ok','na','defect_minor','defect_major')),defect_note text,photo_url text,unique(inspection_id,item_id));
create table fleet.inspection_defect(tenant_id uuid,vehicle_id uuid,first_reported_inspection_id uuid,item_id uuid,severity text,description text,status text,maintenance_event_id uuid);
create table fleet.maintenance_event(maintenance_id uuid default gen_random_uuid(),tenant_id uuid,vehicle_id uuid,event_date date,event_type text,service_category text,description text,result_status text);
insert into fleet.inspection_item values ('${A}','${T}','B','Brake','Freno',1,true,true,true),('${B}','${T}','M','Mirror','Espejo',2,false,true,true);
`);
await db.exec(fs.readFileSync(new URL('../supabase/migrations/20261210_field_inspection_integrity.sql',import.meta.url),'utf8'));
const ok=k=>({id:k,status:'ok',note:''}), defect=(k,major=false)=>({id:k,status:major?'defect_major':'defect_minor',note:'test defect'});
const send=(i,safe,items,sign='Test')=>db.query('select * from public.driver_complete_inspection($1,null,$2,$3)',[i,sign,JSON.stringify({format:'dvir-v2',safe,items})]);
for(const [j,safe,items,outcome,sev] of [
 [1,true,[ok(A),ok(B)],'pass',null],
 [2,true,[ok(A),defect(B)],'pass_with_defects','minor'],
 [3,true,[defect(A,true),ok(B)],'fail_oos','oos'],
 [4,false,[ok(A),defect(B)],'fail_oos','oos']
]){
  const i=id(20+j),v=id(40+j);
  await db.query("insert into fleet.inspection(inspection_id,tenant_id,vehicle_id,template_id,inspection_type) values($1,$2,$3,$4,'pretrip')",[i,id(10),v,T]);
  for(const args of [[true,[ok(A)]],[null,items],[true,[ok(A),ok(A)]],[false,[ok(A),ok(B)]],[true,[ok(A),{...defect(B),note:''}]],[true,items,' '],[true,[ok(A),ok(id(99))]]]){
    await assert.rejects(send(i,...args));
  }
  assert.equal((await db.query('select count(*)::int n from fleet.inspection_result where inspection_id=$1',[i])).rows[0].n,0);
  await assert.rejects(db.query("select * from public.driver_complete_inspection($1,null,'Test',null)",[i]),/Refresh/);
  for(let k=0;k<2;k++){
    let row=(await send(i,safe,items)).rows[0];assert.equal(row.out_inspection_id,i);assert.equal(row.out_overall_result,outcome);assert.ok(row.out_completed_at);
  }
  const defects=(await db.query('select * from fleet.inspection_defect where first_reported_inspection_id=$1',[i])).rows;
  assert.equal(defects.length,sev?1:0);if(sev){assert.equal(defects[0].severity,sev);assert.equal(Boolean(defects[0].maintenance_event_id),sev==='oos');}
  assert.equal((await db.query('select * from public.driver_last_defects($1)',[v])).rows.length,defects.length);
  await assert.rejects(db.query("select public.driver_save_inspection_result($1,$2,'ok')",[i,A]),/signed/);
}
const html=fs.readFileSync(new URL('../index.html',import.meta.url),'utf8');
for(const m of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)){if(!/type="(?:application\/json|importmap)"/.test(m[1]))new vm.Script(m[2]);}
const complete=html.slice(html.indexOf('  async function completeInspection(){'),html.indexOf('  WIRE.pretrip '));
for(const result of ['error','wrong ref','pass','fail_oos']){
  let notice='',advanced=false;const btn={isConnected:true},sig={value:'Test'};
  const ctx={window:{CHOFER_LANG:'en'},C:{state:{inspectionId:'X',inspectionType:'pretrip',safeFlag:false,items:[{item_id:A}],results:{[A]:defect(A,true)}},showTab(){advanced=true;}},
    $:key=>key==='choferComplete'?btn:key==='choferSig'?sig:{querySelectorAll:()=>[btn]},note:v=>{notice=v;},t:v=>v,lset(){},
    rpc:async()=>{if(result==='error')throw Error();return [{out_inspection_id:result==='wrong ref'?'Y':'X',out_completed_at:'now',out_overall_result:result}];}};
  vm.runInNewContext(complete,ctx);await ctx.completeInspection();assert.equal(advanced,false);
  assert.match(notice,result==='fail_oos'?/OUT OF SERVICE/:/Not confirmed/);
}
console.log('PASS: clean, minor, critical and explicitly unsafe; repair queue and linked service; incomplete/invalid/unsigned rejection; rollback; retry; phone form receipt and OOS handling.');
await db.close();
