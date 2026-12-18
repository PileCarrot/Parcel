import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
import {handle} from '../supabase/functions/parse/handler.js';
import {SYSTEM} from '../supabase/functions/parse/prompt.js';

test('migration: isolation, CAS, validation, grants and quota',async t=>{
  const db = new PGlite();
  t.after(()=>db.close());
  const a='00000000-0000-4000-8000-000000000001', b=a.slice(0,-1)+'2';
  await db.exec(`create role authenticated; create role anon; create schema auth;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql as $$ select current_setting('test.uid')::uuid $$;
    insert into auth.users values ('${a}'),('${b}');`);
  await db.exec(readFileSync('../supabase/migrations/20261218000100_parcel.sql','utf8'));
  await db.exec(`insert into parcel_private.accounts(uid,daily_limit) values ('${a}',1),('${b}',0);
    set role anon; set test.uid='${a}';`);
  const scalar=async expr=>(await db.query('select '+expr+' as value')).rows[0].value;
  const read=()=>scalar('parcel_sync_v1()'), reserve=()=>scalar('parcel_reserve_v1()');
  await assert.rejects(read,/permission denied/);
  await assert.rejects(reserve,/permission denied/);
  await db.exec('set role authenticated');
  await assert.rejects(db.query('select * from parcel_private.accounts'),/permission denied/);
  const payload={tasks:[{id:a,title:'example'}],nodes:[]};
  const write=(rev,p)=>db.query('select parcel_sync_v1($1,$2)',[rev,JSON.stringify(p)]);
  await assert.rejects(write(0,{...payload,records:[]}));
  await assert.rejects(write(0,{...payload,nodes:payload.tasks}));
  await write(0,payload);
  await assert.rejects(write(0,payload),{code:'PT409'});
  assert.deepEqual(await read(),{revision:1,payload});
  assert.equal(await reserve(),true);
  assert.equal(await reserve(),false);
  await db.exec(`set test.uid='${b}'`);
  assert.equal((await read()).revision,0);
  assert.equal(await reserve(),false);
  await db.exec(`set test.uid='${a}'`);
  await write(1,{tasks:[],nodes:[]});
  assert.equal((await read()).payload.tasks.length,0);
});

const env=k=>({SUPABASE_URL:'https://example.invalid',SUPABASE_ANON_KEY:'public',DEEPSEEK_API_KEY:'synthetic'})[k];
const input={now:'2026-12-18T00:00:00Z',text:'update',focusMinutes:25};
const request=(body,token='Bearer test')=>new Request('https://example.invalid',{method:'POST',headers:{authorization:token},body:JSON.stringify(body)});
test('reject invalid requests and deny unverified or over-budget users',async()=>{
  let calls=0;
  const invoke=(req,answer)=>handle(req,env,async()=>{calls++;return answer});
  assert.equal((await invoke(request(input,''))).status,401);
  assert.equal((await invoke(request({...input,text:'x'.repeat(70000)}))).status,413);
  assert.equal((await invoke(request({...input,recentConversation:[{role:'system',text:'x'}]}))).status,400);
  assert.equal(calls,0);
  assert.equal((await invoke(request(input),new Response(null,{status:401}))).status,401);
  assert.equal((await invoke(request(input),Response.json(false))).status,429);
  assert.equal(calls,2);
});
test('Python prompt and v2 context parity, scoped credentials',async()=>{
  assert.equal(SYSTEM,readFileSync('../backend/server.py','utf8').split('"""')[3]);
  const pendingTasks=[{title:'Test',estimateMinutes:60,kind:'output',energy:'low',optional:false}];
  const recentConversation=[{role:'user',text:'example'}];
  const res=await handle(request({...input,pendingTasks,recentConversation,records:['private'],lifeEvents:[{note:'private'}]}),env,async(url,opts)=>{
    if(url.endsWith('parcel_reserve_v1')){
      assert.equal(opts.headers.authorization,'Bearer test');
      return Response.json(true);
    }
    assert.equal(opts.headers.Authorization,'Bearer synthetic');
    const body=JSON.parse(JSON.parse(opts.body).messages[1].content);
    assert.deepEqual(body.pendingTasks,pendingTasks);
    assert.deepEqual(body.recentConversation,recentConversation);
    assert.equal(body.records,undefined);
    assert.equal(body.lifeEvents,undefined);
    return Response.json({choices:[{finish_reason:'stop',message:{content:JSON.stringify({tasks:pendingTasks,reply:'ok'})}}]});
  });
  assert.equal((await res.json()).contextVersion,2);
});
