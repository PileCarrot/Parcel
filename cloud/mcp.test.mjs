import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
import {handle} from '../supabase/functions/mcp/handler.js';

const BASE='https://example.invalid', MCP=BASE+'/functions/v1/mcp';
const env=k=>({SUPABASE_URL:BASE,SUPABASE_ANON_KEY:'public'})[k];
const empty={version:2,tasks:[],nodes:[],events:[],records:[],planItems:[],deletions:[]};
const post=(body,token='Bearer good')=>new Request(MCP,{method:'POST',headers:{authorization:token},
  body:typeof body==='string'?body:JSON.stringify(body)});
const call=(name,args={},_meta)=>({jsonrpc:'2.0',id:1,method:'tools/call',params:{name,arguments:args,_meta}});

/** A stand-in for Supabase: one user, one snapshot. */
function cloud({timezone='Asia/Shanghai',conflicts=0}={}) {
  const state={revision:0,payload:empty,calls:[]};
  state.send=async(url,opts)=>{
    state.calls.push(url);
    const token=opts.headers.authorization??opts.headers.Authorization;
    if(url===BASE+'/auth/v1/user') return token==='Bearer good'
      ? Response.json({id:'u',user_metadata:{timezone}}) : new Response('{}',{status:token==='Bearer down'?500:403});
    assert.equal(url,BASE+'/rest/v1/rpc/parcel_sync_v2');
    assert.equal(token,'Bearer good');
    const body=JSON.parse(opts.body);
    assert.equal(body.include_life,false);
    if(body.payload){
      if(conflicts-->0) return Response.json({code:'PT409'},{status:409});
      assert.equal(body.expected,state.revision);
      state.payload=body.payload; state.revision++;
    }
    return Response.json({revision:state.revision,payload:state.payload});
  };
  return state;
}

test('remote MCP: discovery and refusals',async()=>{
  const c=cloud(), ask=req=>handle(req,env,c.send);
  const meta=await ask(new Request(MCP+'/.well-known/oauth-protected-resource'));
  assert.equal(meta.status,200);
  const found=await meta.json();
  assert.equal(found.resource,MCP);
  assert.equal(found.resource_name,'Parcel Planner');
  assert.deepEqual(found.authorization_servers,[BASE+'/auth/v1']);
  for(const req of [post(call('get_day'),''),new Request(MCP)]) {
    const res=await ask(req);
    assert.equal(res.status,401);
    assert.ok(res.headers.get('www-authenticate').includes(`resource_metadata="${MCP}/.well-known/oauth-protected-resource"`));
  }
  assert.equal(c.calls.length,0);
  const bad=await ask(post(call('get_day'),'Bearer bad'));
  assert.equal(bad.status,401);
  assert.ok(bad.headers.get('www-authenticate'));
  assert.equal((await ask(post(call('get_day'),'Bearer down'))).status,503);
  assert.equal((await ask(new Request(MCP,{headers:{authorization:'Bearer good'}}))).status,405);
  assert.equal((await ask(post('{'))).status,400);
  assert.equal((await ask(post([]))).status,400);
  assert.equal((await ask(post('null'))).status,400);
  assert.equal((await ask(post({x:'x'.repeat(70000)}))).status,413);
  assert.ok(c.calls.every(u=>u.endsWith('/user')));
});

test('remote MCP: protocol, time zone, add and undo',async()=>{
  const c=cloud({conflicts:1}), ask=async m=>(await handle(post(m),env,c.send)).json();
  const init=await ask({jsonrpc:'2.0',id:1,method:'initialize',params:{protocolVersion:'2025-06-18'}});
  assert.equal(init.result.serverInfo.title,'Parcel Planner');
  assert.ok(init.result.instructions.includes('Asia/Shanghai'));
  assert.equal((await handle(post({jsonrpc:'2.0',method:'notifications/initialized'}),env,c.send)).status,202);
  const {tools}=(await ask({jsonrpc:'2.0',id:2,method:'tools/list'})).result;
  assert.equal(tools.length,9);
  assert.ok(tools.every(t=>t.securitySchemes[0].type==='oauth2'));
  const added=await ask(call('add_event',{title:'整理冰箱',start:'2027-01-05 10:00',minutes:30}));
  assert.equal(added.result.isError,undefined);
  assert.equal(new Date(c.payload.events[0].start).toISOString(),'2027-01-05T02:00:00.000Z');
  assert.equal(c.payload.events[0].source,'ai');
  // Where ChatGPT says you are wins over what the account remembers; nonsense is passed over.
  // 02:00 in London still belongs to the 4th.
  const there=await ask(call('get_day',{date:'2027-01-04'},{'openai/userLocation':{timezone:'Europe/London'}}));
  assert.ok(JSON.stringify(there.result.structuredContent.events).includes('02:00'));
  const odd=await ask(call('get_day',{date:'2027-01-05'},{'openai/userLocation':{timezone:'Mars/Base'}}));
  assert.ok(JSON.stringify(odd.result.structuredContent.events).includes('10:00'));
  await ask(call('undo_added',{id:added.result.structuredContent.id}));
  assert.equal(c.payload.events.length,0);
  assert.equal(c.payload.deletions.length,1);
});

test('migration: an assistant token reaches tasks only',async t=>{
  const db=new PGlite();
  t.after(()=>db.close());
  const a='00000000-0000-4000-8000-000000000001';
  await db.exec(`create role authenticated; create role anon; create schema auth;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql as $$ select current_setting('test.uid')::uuid $$;
    create function auth.jwt() returns jsonb language sql as $$ select current_setting('test.jwt')::jsonb $$;
    insert into auth.users values ('${a}');`);
  const run=f=>db.exec(readFileSync('../supabase/migrations/'+f,'utf8'));
  await run('20261218000100_parcel.sql');
  await run('20261220000300_snapshot_v2.sql');
  await db.exec(`insert into parcel_private.accounts(uid,daily_limit) values ('${a}',5); set test.uid='${a}'; set test.jwt='{}';`);
  // What is there before stays there.
  await db.query('select parcel_sync_v1($1,$2)',[0,JSON.stringify({tasks:[{id:a,title:'old'}],nodes:[]})]);
  await run('20261227000100_assistant_tokens.sql');
  await db.exec('set role authenticated');
  const v=async e=>(await db.query('select '+e+' as value')).rows[0].value;
  assert.equal((await v('parcel_sync_v1()')).payload.tasks[0].title,'old');
  assert.equal(await v('parcel_reserve_v1()'),true);
  assert.equal((await v('parcel_sync_v2(include_life => true)')).revision,0);
  await assert.rejects(v('parcel_sync_v2(include_life => null)'));
  const write=()=>db.query('select parcel_sync_v2($1,$2,$3)',[false,0,JSON.stringify(empty)]);
  await write();
  await assert.rejects(write(),{code:'PT409'});
  await assert.rejects(v('parcel_private.parcel_sync_v2(true)'),/permission denied/);
  await db.exec(`set test.jwt='{"client_id":"chatgpt"}'`);
  assert.equal((await v('parcel_sync_v2()')).revision,1);
  await assert.rejects(v('parcel_sync_v2(include_life => true)'),{code:'42501'});
  await assert.rejects(v('parcel_sync_v1()'),{code:'42501'});
  await assert.rejects(v('parcel_reserve_v1()'),{code:'42501'});
  await db.exec('set role anon');
  await assert.rejects(v('parcel_sync_v2()'),/permission denied/);
});
