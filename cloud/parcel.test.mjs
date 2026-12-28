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
  await db.exec(readFileSync('../supabase/migrations/20261220000300_snapshot_v2.sql','utf8'));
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
  const sync = async (life=false, rev=null, body=null) =>
    (await db.query('select parcel_sync_v2($1,$2,$3) as v',[life,rev,body])).rows[0].v;
  const empty = (await sync()).payload;
  assert.equal(empty.version,2);
  const stamp = '2026-12-20T14:00:00Z';
  const row = {id:a,createdAt:stamp,updatedAt:stamp,source:'user'};
  const task = {...row,title:'sample'};
  const batch = {...empty,tasks:[task]};
  await assert.rejects(sync(false,0,{...batch,version:3}));
  await assert.rejects(sync(false,0,{...batch,mealLogs:[]}));
  await assert.rejects(sync(false,0,{...batch,tasks:[task,task]}));
  await sync(true,0,{...batch,mealLogs:[],mealPlans:[],nights:[],wakes:[{...row,id:b}]});
  assert.deepEqual((await sync()).payload,batch);
  await assert.rejects(sync(false,0,batch),{code:'PT409'});
  await assert.rejects(sync(false,1,empty),{code:'PT409'});
  const deleted = {...empty,deletions:[{...row,group:'tasks',deletedAt:stamp}]};
  await sync(false,1,deleted);
  await assert.rejects(sync(false,2,batch),{code:'PT409'});
  assert.equal((await sync(true)).payload.wakes.length,1);
  assert.deepEqual((await sync()).payload,deleted);
  await db.exec(`set test.uid='${b}'`);
  assert.deepEqual((await sync()).payload,empty);
  await db.exec('set role anon');
  await assert.rejects(sync(),/permission denied/);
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

test('meal plan drafts: passed through, validated both ways',async()=>{
  const plan={date:'2026-12-19',meal:'午饭',dish:'番茄炒虾仁配饭',note:null};
  const mealContext={slots:['早饭','午饭','晚饭'],plans:[]};
  const answer=content=>async url=>url.endsWith('parcel_reserve_v1')?Response.json(true)
    :Response.json({choices:[{finish_reason:'stop',message:{content:JSON.stringify(content)}}]});
  let sent;
  const res=await handle(request({...input,mealContext,pendingMeals:[plan]}),env,async(url,opts)=>{
    if(!url.endsWith('parcel_reserve_v1')) sent=JSON.parse(JSON.parse(opts.body).messages[1].content);
    return answer({tasks:[],meals:[{...plan,dish:null}],reply:'ok'})(url);
  });
  assert.deepEqual(sent.mealContext,mealContext);
  assert.deepEqual(sent.pendingMeals,[plan]);
  assert.deepEqual((await res.json()).meals,[{...plan,dish:null}]);
  // No meals from the model means an empty list; a malformed one is refused.
  assert.deepEqual((await (await handle(request(input),env,answer({tasks:[],reply:'ok'}))).json()).meals,[]);
  assert.equal((await handle(request(input),env,answer({tasks:[],meals:[{date:'明天',meal:'午饭'}],reply:'ok'}))).status,502);
  assert.equal((await handle(request({...input,pendingMeals:[{...plan,dish:'x'.repeat(61)}]}),env,answer({}))).status,400);
});

import {systemFor, parcelTomorrow} from '../supabase/functions/parse/handler.js';
import {execFileSync} from 'node:child_process';

test('tone parity, allowlist and 04:00 local date rollover',()=>{
  const tones = [null, {style:'constructor',emoji:'off',nudge:'direct'},
    {style:['cat'],emoji:'off',nudge:'normal'}, {style:'cat',emoji:'override',nudge:'normal'}];
  for (const tone of tones) assert.equal(systemFor(tone),SYSTEM);
  for (const style of ['companion','cat','butler','secretary','mentor','standard'])
    for (const emoji of ['off','rare','moderate'])
      for (const nudge of ['gentle','normal','direct']) {
        const tone = {style,emoji,nudge};
        assert.notEqual(systemFor(tone),SYSTEM);
        tones.push(tone);
      }
  const times = ['2026-12-31T03:59:59+08:00','2026-12-31T04:00:00+08:00','2028-02-28T04:00:00-07:00'];
  assert.deepEqual(times.map(parcelTomorrow),['2026-12-31','2027-01-01','2028-02-29']);
  const py = execFileSync('python3',['-c',`
import json, sys, server
tones, times = json.load(sys.stdin)
print(json.dumps([[server.system_for(t) for t in tones], [server.parcel_tomorrow(t) for t in times]]))
`],{cwd:'../backend',input:JSON.stringify([tones,times])});
  assert.deepEqual(JSON.parse(py),[tones.map(systemFor),times.map(parcelTomorrow)]);
});

test('tone changes only system guidance, quota remains mandatory',async()=>{
  const tone={style:'companion',emoji:'moderate',nudge:'gentle',name:'TEST_NICK_72'};
  const calls=[];
  const res=await handle(request({...input,tone}),env,async(url,opts)=>{
    calls.push(url);
    if(url.endsWith('parcel_reserve_v1')) return Response.json(true);
    const messages=JSON.parse(opts.body).messages;
    assert.equal(messages[0].content,systemFor(tone));
    assert.equal(JSON.parse(messages[1].content).parcelTomorrow,'2026-12-18');
    assert.ok(!opts.body.includes('TEST_NICK_72'));
    return Response.json({choices:[{finish_reason:'stop',message:{content:'{"tasks":[],"reply":"ok"}'}}]});
  });
  assert.equal(res.status,200);
  assert.equal(calls.length,2);
  assert.ok(calls[0].endsWith('parcel_reserve_v1'));
});

test('v3 task fields, sparse edits, privacy and legacy isolation', async () => {
  const {TASK_SYSTEM} = await import('../supabase/functions/parse/prompt.js');
  assert.equal(TASK_SYSTEM,readFileSync('../backend/server.py','utf8').split('"""')[5]);
  const pendingTasks=[
    {title:'测试',estimateMinutes:60,energy:'medium',kind:'output',optional:false,
     dependencies:['完善app'],category:'开发',priority:3,parent:'发布',project:'移动端',
     earliest:'2027-01-02T12:00:00Z',status:'active',unfamiliar:true,notes:'真机',tags:['commute','home']},
    {edit:'写报告',title:'写报告',removeDependencies:['实验'],clear:['due'],priority:1,removeTags:['tokenHeavy']}
  ];
  const payload={...input,taskVersion:3,pendingTasks,savedTasks:['private']};
  const send=async(url,opts)=>{
    if(url.endsWith('parcel_reserve_v1'))return Response.json(true);
    const [sys,user]=JSON.parse(opts.body).messages;
    assert.equal(sys.content,TASK_SYSTEM);
    assert.deepEqual(JSON.parse(user.content).pendingTasks,pendingTasks);
    assert.ok(!user.content.includes('private'));
    return Response.json({choices:[{finish_reason:'stop',message:{content:JSON.stringify({tasks:pendingTasks,reply:'ok'})}}]});
  };
  const res=await (await handle(request(payload),env,send)).json();
  assert.equal(res.taskVersion,3);
  assert.deepEqual(res.tasks,pendingTasks);
  for(const patch of [{dependencies:'x'},{dependencies:['']},{priority:0},{status:'deleted'},{clear:['id']},{id:'private'},{earliest:'today'},{tags:['gym']},{tags:['home','school']},{tags:'commute'}]){
    assert.equal((await handle(request({...payload,pendingTasks:[{...pendingTasks[0],...patch}]}),env,send)).status,400);
  }
});
test('provider errors are distinguishable without returning private data',async()=>{
  for(const [mock,code] of [[new Response('secret',{status:503}),'provider'],[Response.json({choices:[]}), 'invalid_output']]){
    const res=await handle(request({...input,taskVersion:3}),env,async url=>url.endsWith('parcel_reserve_v1') ? Response.json(true) : mock);
    assert.deepEqual(await res.json(),{error:502,code});
  }
});

test('v4 goals, follow-ups, limits and legacy isolation', async () => {
  const plans = [{scope:'longTerm',text:'学习'}];
  const goals = {week:Array(10).fill('🌱'.repeat(60)), month:Array(10).fill('读书'),
    year:Array(5).fill('设计'),longTerm:Array(5).fill('写作')};
  let sent, output = plans;
  const send = async (url,opts) => {
    if (url.endsWith('parcel_reserve_v1')) return Response.json(true);
    sent = JSON.parse(JSON.parse(opts.body).messages[1].content);
    return Response.json({choices:[{finish_reason:'stop',message:{
      content:JSON.stringify({tasks:[],plans:output,reply:'确认'})}}]});
  };
  const run = fields => handle(request({...input,taskVersion:4,pendingPlans:plans,...fields}),env,send);
  const result = await (await run({goalContext:goals})).json();
  assert.equal(result.taskVersion,4);
  assert.deepEqual(result.plans,plans);
  assert.deepEqual(sent.goalContext,goals);
  assert.deepEqual(sent.pendingPlans,plans);
  await run({goalContext:{week:[]},utcOffsetMinutes:480});
  assert.equal(sent.localTime,'2026-12-18T08:00:00+08:00');
  assert.equal((await run({utcOffsetMinutes:841})).status,400);
  assert.ok(!('goalContext' in sent));
  for (const goalContext of [null,[],{x:[]},{year:[' ']},{month:['x'.repeat(61)]},
    {...goals,year:[...goals.year,'extra']}]) {
    assert.equal((await run({goalContext})).status,400);
  }
  assert.ok(!('plans' in await (await run({taskVersion:3})).json()));
  assert.ok(!('pendingPlans' in sent));
  output = [{scope:'tomorrow',text:'x'}];
  assert.equal((await run({})).status,502);
  assert.equal((await run({pendingPlans:output})).status,400);
});

test('v4 user manual: only when sent, bounded, never in older protocols', async () => {
  const {MANUAL_SYSTEM} = await import('../supabase/functions/parse/prompt.js');
  assert.equal(MANUAL_SYSTEM,readFileSync('../backend/server.py','utf8').split('"""')[9]);
  let system, user;
  const run = fields => handle(request({...input,taskVersion:4,...fields}),env,async (url,opts) => {
    if (url.endsWith('parcel_reserve_v1')) return Response.json(true);
    const messages = JSON.parse(opts.body).messages;
    system = messages[0].content;
    user = JSON.parse(messages[1].content);
    return Response.json({choices:[{finish_reason:'stop',message:{content:'{"tasks":[],"reply":"ok"}'}}]});
  });
  assert.equal((await run({userManual:' 累的时候先吃饭 '})).status,200);
  assert.equal(user.userManual,'累的时候先吃饭');
  assert.ok(system.endsWith(MANUAL_SYSTEM));
  for (const fields of [{},{userManual:null},{userManual:' '},{userManual:'x',taskVersion:3}]) {
    assert.equal((await run(fields)).status,200);
    assert.ok(!('userManual' in user) && !system.includes('userManual'));
  }
  assert.equal((await run({userManual:'👩‍💻'.repeat(666)})).status,200);
  for (const userManual of [['x'],{a:1},'x'.repeat(2001)]) assert.equal((await run({userManual})).status,400);
});

test('list mode: only the words are sent, items checked, quota kept', async () => {
  const {LIST_SYSTEM} = await import('../supabase/functions/parse/prompt.js');
  assert.equal(LIST_SYSTEM,readFileSync('../backend/server.py','utf8').split('"""')[11]);
  let messages, items = [' 整理桌子 ','洗衣服'], calls = 0;
  const run = (fields,quota = true) => handle(request({mode:'list',text:'呃，第一个是整理桌子',...fields}),env,async (url,opts) => {
    calls++;
    if (url.endsWith('parcel_reserve_v1')) return Response.json(quota);
    messages = JSON.parse(opts.body).messages;
    return Response.json({choices:[{finish_reason:'stop',message:{content:JSON.stringify({items})}}]});
  });
  const res = await run({userManual:'private',recentConversation:[{role:'user',text:'private'}]});
  assert.deepEqual(await res.json(),{items:['整理桌子','洗衣服']});
  assert.equal(messages[0].content,LIST_SYSTEM);
  assert.deepEqual(JSON.parse(messages[1].content),{text:'呃，第一个是整理桌子'});
  assert.equal((await run({},false)).status,429);
  calls = 0;
  for (const text of ['',' ',null,['x'],'x'.repeat(2001)]) assert.equal((await run({text})).status,400);
  assert.equal(calls,0);
  items = [];
  assert.deepEqual(await (await run({})).json(),{items:[]});
  for (items of [undefined,'x',[1],[''],['x'.repeat(201)],Array(31).fill('x')]) assert.equal((await run({})).status,502);
});

test('trip mode: only the text is sent, stops checked', async () => {
  const {TRIP_SYSTEM} = await import('../supabase/functions/parse/prompt.js');
  assert.ok(readFileSync('../backend/server.py','utf8').includes('TRIP_SYSTEM = """' + TRIP_SYSTEM + '"""'));
  let messages, stops = [{title:' 博物馆 ',minutes:120,at:null},{title:'午饭',minutes:60,at:'12:30',note:' 订了位 '}], calls = 0;
  const run = fields => handle(request({mode:'trip',text:'先去博物馆',...fields}),env,async (url,opts) => {
    calls++;
    if (url.endsWith('parcel_reserve_v1')) return Response.json(true);
    messages = JSON.parse(opts.body).messages;
    return Response.json({choices:[{finish_reason:'stop',message:{content:JSON.stringify({stops})}}]});
  });
  assert.deepEqual(await (await run({userManual:'private'})).json(),{stops:[{title:'博物馆',minutes:120},{title:'午饭',minutes:60,at:'12:30',note:'订了位'}]});
  assert.equal(messages[0].content,TRIP_SYSTEM);
  assert.deepEqual(JSON.parse(messages[1].content),{text:'先去博物馆'});
  calls = 0;
  for (const text of ['',null,'x'.repeat(6001)]) assert.equal((await run({text})).status,400);
  assert.equal(calls,0);
  const ok = {title:'x',minutes:5};
  for (stops of [undefined,[{...ok,minutes:0}],[{...ok,minutes:'5'}],[{...ok,at:'24:00'}],[{...ok,title:' '}],[null],Array(31).fill(ok)]) assert.equal((await run({})).status,502);
});
