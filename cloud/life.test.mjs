import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,readdirSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';

test('life events on the task schema', async t=>{
  const db=new PGlite();
  t.after(()=>db.close());
  const a='00000000-0000-4000-8000-000000000001', b=a.slice(0,-1)+'2';
  const sql=async (query,params=[]) => (await db.query(query,params)).rows;
  const scalar=async expr=>(await sql('select '+expr+' as x'))[0].x;
  const as=uid=>db.exec("set role authenticated; set test.uid='"+uid+"'");
  const range="'2020-01-02T00:00Z','2020-01-03T00:00Z'";
  const list=()=>sql('select * from parcel_life_list_v1('+range+')');
  const schedule=()=>sql('select * from parcel_life_schedule_v1('+range+')');
  await db.exec(`create role authenticated; create role anon; create role service_role;
    create schema auth; create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql as $$ select current_setting('test.uid')::uuid $$;
    create function auth.jwt() returns jsonb language sql as $$ select '{}'::jsonb $$;
    insert into auth.users values ('${a}'),('${b}');`);
  const dir='../supabase/migrations/';
  for(const file of readdirSync(dir).filter(f=>f.endsWith('.sql')).sort())
    await db.exec(readFileSync(dir+file,'utf8'));
  await db.exec(`insert into parcel_private.accounts(uid) values ('${a}'),('${b}'); set role anon;`);
  await t.test('no implicit grants or direct reads',async()=>{
    await assert.rejects(list,/permission denied/);
    for (const role of ['anon','service_role','authenticated']){
      const rows=await sql(`select has_function_privilege('${role}',oid,'execute') as ok from pg_proc where proname like 'parcel_life_%'`);
      assert.equal(rows.length,7);
      assert.ok(rows.every(r=>r.ok===(role==='authenticated')));
    }
    await as(a);
    await assert.rejects(sql('select * from parcel_private.life_events'),/permission denied/);
  });
  await t.test('actual times, bounded attributes, no future or duplicate writes',async()=>{
    await as(a);
    await scalar(`parcel_life_add_v1('${a}','sleep','2020-01-02T00:30+01','2020-01-02T07:00Z','private','{"nested":{"v":1}}','ai_confirmed')`);
    for(const args of ["'sleep',now()+interval '1 day'","'wake',now(),now()-interval '1 day'",
       "'water',now(),null,null,'[]'","'meal',now(),null,null,jsonb_build_object('x',repeat('z',9000))",
       "'',now()","'water',now(),null,repeat('x',2001)","'meal',now(),null,null,'{}','unconfirmed'"])
      await assert.rejects(scalar(`parcel_life_add_v1('${b}',${args})`));
    await assert.rejects(scalar(`parcel_life_add_v1('${a}','meal',now())`),{code:'23505'});
    assert.deepEqual(Object.keys((await list())[0]).sort(),['category','ended_at','id','occurred_at']);
    const [event]=await sql('select * from parcel_life_detail_v1($1)',[a]);
    assert.equal(event.note,'private');
    assert.equal(event.attributes.nested.v,1);
    assert.equal(event.uid,undefined);
    assert.deepEqual((await scalar('parcel_sync_v1()')).payload,{tasks:[],nodes:[]});
  });
  await t.test('consent is scoped, revocable and excludes free text',async()=>{
    assert.deepEqual(await schedule(),[]);
    await scalar("parcel_life_consent_v1('sleep',true)");
    assert.deepEqual(Object.keys((await schedule())[0]).sort(),['category','ended_at','occurred_at']);
    await as(b);
    assert.deepEqual(await list(),[]);
    assert.deepEqual(await sql('select * from parcel_life_detail_v1($1)',[a]),[]);
    assert.equal(await scalar(`parcel_life_delete_v1('${a}')`),false);
    await scalar(`parcel_life_add_v1('${a}','sleep','2020-01-02T00:00Z')`);
    assert.deepEqual(await schedule(),[]);
    await as(a);
    await scalar("parcel_life_consent_v1('sleep',false)");
    assert.deepEqual(await schedule(),[]);
    assert.equal(await scalar(`parcel_life_delete_v1('${a}')`),true);
    assert.deepEqual(await list(),[]);
  });
  await t.test('stable pagination, half-open range and scoped erasure',async()=>{
    await db.exec(`select parcel_life_add_v1(gen_random_uuid(),'water','2020-01-02T00:00Z') from generate_series(1,201);
      select parcel_life_add_v1(gen_random_uuid(),'rest','2020-01-03T00:00Z');
      select parcel_life_add_v1(gen_random_uuid(),'rest','2020-01-01T23:00Z','2020-01-02T00:00Z');`);
    const page=await list();
    assert.equal(page.length,200);
    const next=await sql('select * from parcel_life_list_v1('+range+',$1,$2)',[page.at(-1).occurred_at,page.at(-1).id]);
    assert.equal(next.length,1);
    assert.ok(!page.some(x=>x.id===next[0].id));
    await scalar("parcel_life_consent_v1('water',true)");
    await assert.rejects(scalar('parcel_life_erase_v1(null)'));
    await assert.rejects(scalar('parcel_life_erase_v1(false)'));
    assert.equal(Number(await scalar('parcel_life_erase_v1(true)')),203);
    assert.deepEqual(await list(),[]);
    await scalar(`parcel_life_add_v1('${b}','water','2020-01-02T04:00Z')`);
    assert.deepEqual(await schedule(),[]);
    await as(b);
    assert.equal((await list()).length,1);
    await db.exec(`reset role; delete from auth.users where id='${b}'`);
    assert.equal(Number(await scalar(`(select count(*) from parcel_private.life_events where uid='${b}')`)),0);
  });
});
