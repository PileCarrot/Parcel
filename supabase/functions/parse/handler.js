import { SYSTEM, TASK_SYSTEM, PLAN_SYSTEM, MANUAL_SYSTEM, LIST_SYSTEM, TRIP_SYSTEM, STYLES, EMOJI, NUDGE } from "./prompt.js";

export function systemFor(tone) {
  const {style, emoji, nudge} = tone ?? {};
  if (![[style, STYLES], [emoji, EMOJI], [nudge, NUDGE]].every(
    ([key, table]) => typeof key === "string" && Object.hasOwn(table, key))) return SYSTEM;
  return SYSTEM + "\nreply only: " + STYLES[style] + EMOJI[emoji] + NUDGE[nudge];
}

export function parcelTomorrow(now) {
  // Use the wall clock supplied by the device, never the server timezone.
  const day = new Date(now.slice(0, 10) + "T00:00:00Z");
  if (Number(now.slice(11, 13)) >= 4) day.setUTCDate(day.getUTCDate() + 1);
  return day.toISOString().slice(0, 10);
}

const string = (s, max) => typeof s === "string" && [...s].length <= max;
const between = (n, max) => Number.isInteger(n) && n >= 1 && n <= max;
const date = s => string(s, 50) && /(Z|[+-]\d\d:\d\d)$/.test(s) && Number.isFinite(Date.parse(s));

function drafts(items) {
  if (!Array.isArray(items) || items.length > 8) throw Error();
  return items.map(({title, estimateMinutes, due, energy, kind, optional}) => {
    if (!string(title,160) || !title.trim() || !between(estimateMinutes,10100) ||
        (due != null && !date(due)) || typeof optional !== "boolean" ||
        !["low","medium","high"].includes(energy) || !["input","output","other","chore"].includes(kind)) throw Error();
    return {title, estimateMinutes, due, energy, kind, optional};
  });
}

// Only names provided in the conversation cross this boundary. IDs are device-local.
const TAGS = ["vibeCoding","commute","tokenHeavy","home","school"];
function taskDrafts(items) {
  if (!Array.isArray(items) || items.length > 8) throw Error();
  const name = s => string(s, 200) && !!s.trim();
  const checks = {
    title: s => name(s) && string(s,160), edit:name, category:name, project:name, parent:name,
    notes:s=>string(s,2000), estimateMinutes:n=>between(n,10100), priority:n=>between(n,3),
    due:date, earliest:date, unfamiliar:b=>typeof b==="boolean", optional:b=>typeof b==="boolean",
    energy:s=>["low","medium","high"].includes(s), kind:s=>["input","output","other","chore"].includes(s),
    status:s=>["pending","active","done"].includes(s),
    dependencies:a=>Array.isArray(a) && a.length<=64 && a.every(name),
    removeDependencies:a=>Array.isArray(a) && a.length<=64 && a.every(name),
    tags:a=>Array.isArray(a) && a.length<=5 && a.every(t=>TAGS.includes(t)) && a.filter(t=>t==="home"||t==="school").length<=1,
    removeTags:a=>Array.isArray(a) && a.length<=5 && a.every(t=>TAGS.includes(t)),
    clear:a=>Array.isArray(a) && a.length<=6 && a.every(k=>["due","earliest","parent","project","notes","dependencies"].includes(k))
  };
  return items.map(item=>{
    const out = {};
    for (const [k,v] of Object.entries(item)) {
      if (v == null) continue;
      if (!Object.hasOwn(checks,k) || !checks[k](v)) throw Error();
      out[k]=v;
    }
    if (!out.title || (!out.edit && ["estimateMinutes","kind","energy","optional"].some(k=>out[k]===undefined))) throw Error();
    return out;
  });
}

function mealDrafts(items, max) {
  if (!Array.isArray(items) || items.length > max) throw Error();
  return items.map(item => {
    if (item === null || typeof item !== "object") throw Error();
    const {date, meal, dish = null, note = null} = item;
    if (!string(date,10) || !/^\d{4}-\d\d-\d\d$/.test(date) || !string(meal,20) || !meal.trim() ||
        (dish !== null && (!string(dish,60) || !dish.trim())) || (note !== null && !string(note,100))) throw Error();
    return {date, meal, dish, note};
  });
}

function mealContext(value) {
  if (value == null) return null;
  if (typeof value !== "object" || !Array.isArray(value.slots) || value.slots.length > 8 ||
      !value.slots.every(name => string(name,20) && name.length > 0)) throw Error();
  return {slots: value.slots, plans: mealDrafts(value.plans ?? [], 21)};
}

const scopes = ["week", "month", "year", "longTerm"];
function planText(text) {
  if (!string(text,60) || !text.trim() || /[\r\n\v\f\x1c-\x1e\x85\u2028\u2029]/u.test(text)) throw Error();
  return text.trim();
}

function planDrafts(items) {
  if (!Array.isArray(items) || items.length > 30) throw Error();
  return items.map(({scope,text}) => {
    if (!scopes.includes(scope)) throw Error();
    return {scope,text:planText(text)};
  });
}

function planContext(goals = {}, pending = []) {
  if (!goals || typeof goals !== "object" || Array.isArray(goals)) throw Error();
  let count = 0;
  const goalContext = {};
  for (const [key,lines] of Object.entries(goals)) {
    if (!scopes.includes(key) || !Array.isArray(lines) || (count += lines.length) > 30) throw Error();
    goalContext[key] = lines.map(planText);
  }
  return {pendingPlans:planDrafts(pending), ...(count ? {goalContext} : {})};
}

// 我的说明书, only sent when the user allows it.
function manualContext(value) {
  if (value == null) return {};
  if (!string(value,2000)) throw Error();
  const userManual = value.trim();
  return userManual ? {userManual} : {};
}

function context({userManual,taskVersion,utcOffsetMinutes,goalContext,pendingPlans,text, now, focusMinutes, recentConversation = [], pendingTasks = [], mealContext: meals = null, pendingMeals = []}) {
  if (!string(text,2000) || !text.trim() || !date(now) || !between(focusMinutes,180) ||
      !Array.isArray(recentConversation) || recentConversation.length > 12) throw Error();
  if (taskVersion === 4 && utcOffsetMinutes !== undefined) {
    const n = Math.abs(utcOffsetMinutes);
    if (!Number.isInteger(utcOffsetMinutes) || n > 840 || !now.endsWith("Z")) throw Error();
    const pad = value => String(value).padStart(2,"0");
    const offset = (utcOffsetMinutes < 0 ? "-" : "+") + pad(Math.floor(n/60)) + ":" + pad(n%60);
    now = new Date(Date.parse(now) + utcOffsetMinutes*60000).toISOString().slice(0,19) + offset;
  }
  let remaining = 6000;
  const history = recentConversation.map(({role,text}) => {
    if (!["user","assistant"].includes(role) || !string(text,2000) || (remaining -= [...text].length) < 0) throw Error();
    return {role,text};
  });
  return {...(taskVersion===4 ? {...planContext(goalContext,pendingPlans),...manualContext(userManual)} : {}),text,localTime:now,parcelTomorrow:parcelTomorrow(now),focusMinutes,recentConversation:history,pendingTasks:[3,4].includes(taskVersion) ? taskDrafts(pendingTasks) : drafts(pendingTasks),
    mealContext:mealContext(meals),pendingMeals:mealDrafts(pendingMeals,8)};
}

// 临时列表: what was said, as things to do. Nothing but the words is sent.
function listContext({text}) {
  if (!string(text,2000) || !text.trim()) throw Error();
  return {text};
}

function listItems(items) {
  if (!Array.isArray(items) || items.length > 30 || !items.every(i => string(i,200) && i.trim())) throw Error();
  return items.map(i => i.trim());
}

// 行程单: a day out, said or pasted, as stops. Nothing but the text is sent.
function tripContext({text}) {
  if (!string(text,6000) || !text.trim()) throw Error();
  return {text};
}

function tripStops(stops) {
  if (!Array.isArray(stops) || stops.length > 30) throw Error();
  return stops.map(({title,minutes,at,note}) => {
    if (!string(title,100) || !title.trim() || !between(minutes,1440) ||
        (at != null && !(typeof at === "string" && /^([01]\d|2[0-3]):[0-5]\d$/.test(at))) || (note != null && !string(note,500))) throw Error();
    return {title:title.trim(),minutes,...(at ? {at} : {}),...(note?.trim() ? {note:note.trim()} : {})};
  });
}

const reply = (status, data = {error:status}) => Response.json(data, {status, headers:{"Cache-Control":"no-store"}});

export async function handle(req, env, send = fetch) {
  if (req.method !== "POST") return reply(405);
  const authorization = req.headers.get("authorization") || "";
  if (!/^Bearer [^\s]+$/i.test(authorization)) return reply(401);
  let input, system, extended, version, list, trip;
  try {
    let size = 0;
    const reader = req.body.getReader();
    const decoder = new TextDecoder("utf-8",{fatal:true});
    let raw = "";
    while (true) {
      const {done,value} = await reader.read();
      if (done) break;
      if ((size += value.length) > 65536) { await reader.cancel(); return reply(413); }
      raw += decoder.decode(value,{stream:true});
    }
    const payload = JSON.parse(raw + decoder.decode());
    list = payload.mode === "list";
    trip = payload.mode === "trip";
    if (list) {
      input = listContext(payload);
      system = LIST_SYSTEM;
    } else if (trip) {
      input = tripContext(payload);
      system = TRIP_SYSTEM;
    } else {
      input = context(payload);
      version = payload.taskVersion;
      extended = [3,4].includes(version);
      system = systemFor(payload.tone);
      if (extended) system = TASK_SYSTEM + system.slice(SYSTEM.length);
      if (version === 4) system += PLAN_SYSTEM;
      if (input.userManual) system += MANUAL_SYSTEM;
    }
  } catch { return reply(400); }
  const key = env("DEEPSEEK_API_KEY");
  if (!key) return reply(503);
  let stage = "quota";
  const failure = (status, code) => {
    console.warn("parse failure", code);
    return reply(status,{error:status,code});
  };
  try {
    // PostgREST checks the caller's JWT and the RPC binds usage to auth.uid().
    const quota = await send(env("SUPABASE_URL") + "/rest/v1/rpc/parcel_reserve_v1", {
      method:"POST", headers:{authorization, apikey:env("SUPABASE_ANON_KEY"), "Content-Type":"application/json"},
      body:"{}", signal:AbortSignal.timeout(5000), redirect:"error"
    });
    if (!quota.ok) return reply([401,403].includes(quota.status) ? 401 : 503);
    if (await quota.json() !== true) return reply(429);
    stage = "provider";
    const response = await send("https://api.deepseek.com/chat/completions", {
      method:"POST", headers:{Authorization:"Bearer "+key,"Content-Type":"application/json"},
      signal:AbortSignal.timeout(45000), redirect:"error",
      body:JSON.stringify({model:env("DEEPSEEK_MODEL") || "deepseek-flash",
        messages:[{role:"system",content:system},{role:"user",content:JSON.stringify(input)}],
        response_format:{type:"json_object"},max_tokens:extended || trip ? 3500 : 1500,stream:false,thinking:{type:"disabled"}})
    });
    if (!response.ok) return failure(502,"provider");
    stage = "invalid_output";
    const choice = (await response.json()).choices[0];
    if (choice.finish_reason !== "stop") return failure(502,stage);
    const answer = JSON.parse(choice.message.content);
    if (list) return reply(200,{items:listItems(answer.items)});
    if (trip) return reply(200,{stops:tripStops(answer.stops)});
    const {tasks,meals=[],plans=[],reply:message,needsClarification=false} = answer;
    if (!string(message,2000) || typeof needsClarification !== "boolean") return failure(502,stage);
    const validated = extended ? taskDrafts(tasks) : drafts(tasks);
    if (version === 4) {
      for (const task of validated) {
        for (const key of ["earliest","due"]) {
          if (task[key] != null) task[key] = new Date(task[key]).toISOString();
        }
      }
    }
    return reply(200,{...(version===4 ? {plans:planDrafts(plans)} : {}),...(extended ? {taskVersion:version} : {}),tasks:validated,meals:mealDrafts(meals ?? [],8),reply:message,needsClarification,contextVersion:2});
  } catch (error) {
    if (error?.name==="TimeoutError") return failure(504,"timeout");
    return failure(stage==="quota" ? 503 : 502,stage);
  }
}
