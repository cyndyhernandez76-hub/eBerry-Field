import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
const html=fs.readFileSync(new URL('../index.html',import.meta.url),'utf8');
const code=html.slice(html.indexOf('  function confirmedMaintenance('),html.indexOf('  RENDER.maint ='));
for(const role of ['chofer','hauler']){
  assert.ok(html.includes("wireMaintenance('"+role+"'"));
  const store=new Map(), controls={}, sent=[]; let status, mode='offline', seq=0;
  const ctx={document:{createElement:()=>({setAttribute(){}})},window:{CHOFER_LANG:'en'},
    $:id=>controls[id], k:s=>'driver1:'+s, t:s=>s, uuid:()=>String(++seq),
    localStorage:{getItem:k=>store.get(k),setItem:(k,v)=>store.set(k,v),removeItem:k=>store.delete(k)},
    C:{state:{driver:{driver_id:'driver1'},vehicleId:'truck1',vehicleLabel:'Truck 1'}},
    rpc:async(name,b)=>{assert.equal(name,'submit_maintenance_event');sent.push({...b});
      if(mode==='offline'||mode==='rejected') throw Error(mode);
      if(mode==='empty') return [];
      return [{out_maintenance_id:mode==='mismatch'?'wrong':b.p_maintenance_id,out_was_insert:false,out_synced_at:'2026-12-10T12:00:00Z'}];}};
  vm.runInNewContext(code,ctx);
  function open(){const btn=controls[role+'MaintSubmit']={parentNode:{insertBefore:n=>{if(!n.type)status=n;}}};
    controls[role+'MaintType']={value:'bulb'};controls[role+'MaintNotes']={value:'changed bulb'};
    ctx.wireMaintenance(role,()=>'truck1');return btn;}
  let btn=open();
  for(mode of ['offline','rejected','empty','mismatch']){
    await btn.onclick();assert.match(status.textContent,/Not confirmed/);assert.equal(store.size,1);btn=open();
  }
  mode='success';await btn.onclick();assert.match(status.textContent,/Saved in ERP/);assert.equal(store.size,0);
  assert.equal(new Set(sent.map(b=>b.p_maintenance_id)).size,1);
}
console.log('Both forms: no success on rejection, offline, missing or wrong receipt; retry after reload uses one ID.');
const {PGlite}=await import(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const db=new PGlite(), id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const tenant='00000000-0000-0000-0000-000000000001';
await db.exec(`create schema fleet;
create table fleet.driver(driver_id uuid primary key,tenant_id uuid, full_name text,is_active boolean);
create table fleet.vehicle(vehicle_id uuid primary key,tenant_id uuid);
create table fleet.maintenance_event(maintenance_id uuid primary key,tenant_id uuid,vehicle_id uuid,event_date date,
event_type text check(event_type in ('electrical','other')),service_category text check(service_category in ('corrective','preventive','inspection','accident','recall')),
description text,vendor_name_raw text,technician_name text,odometer_reading numeric,parts_cost numeric,total_cost numeric,result_status text,notes text);
insert into fleet.driver values ('${id(1)}','${tenant}','Test driver',true);
insert into fleet.vehicle values ('${id(2)}','${tenant}');`);
await db.exec(fs.readFileSync(new URL('../supabase/migrations/20261210_confirm_field_maintenance.sql',import.meta.url),'utf8'));
for(const [j,kind] of ['bulb','fluids','other'].entries()){
  const ref=id(3+j), send=desc=>db.query('select * from public.submit_maintenance_event($1,$2,$3,current_date,$4,$5)',[ref,id(1),id(2),kind,desc]);
  const first=(await send(null)).rows[0];assert.equal(first.out_maintenance_id,ref);assert.equal(first.out_was_insert,true);
  assert.equal((await send(null)).rows[0].out_was_insert,false);await assert.rejects(send('different entry'),/conflicts/);
}
assert.equal((await db.query('select count(*)::int as n from fleet.maintenance_event')).rows[0].n,3);
console.log('Database: three valid service entries, matching receipts, no duplicates on retry, conflicting payload rejected.');
await db.close();
