import { SYSTEM, STYLES, EMOJI, NUDGE } from "./prompt.js";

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

function context({text, now, focusMinutes, recentConversation = [], pendingTasks = [], mealContext: meals = null, pendingMeals = []}) {
  if (!string(text,2000) || !text.trim() || !date(now) || !between(focusMinutes,180) ||
      !Array.isArray(recentConversation) || recentConversation.length > 12) throw Error();
  let remaining = 6000;
  const history = recentConversation.map(({role,text}) => {
    if (!["user","assistant"].includes(role) || !string(text,2000) || (remaining -= [...text].length) < 0) throw Error();
    return {role,text};
  });
  return {text,localTime:now,parcelTomorrow:parcelTomorrow(now),focusMinutes,recentConversation:history,pendingTasks:drafts(pendingTasks),
    mealContext:mealContext(meals),pendingMeals:mealDrafts(pendingMeals,8)};
}

const reply = (status, data = {error:status}) => Response.json(data, {status, headers:{"Cache-Control":"no-store"}});

export async function handle(req, env, send = fetch) {
  if (req.method !== "POST") return reply(405);
  const authorization = req.headers.get("authorization") || "";
  if (!/^Bearer [^\s]+$/i.test(authorization)) return reply(401);
  let input, system;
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
    input = context(payload);
    system = systemFor(payload.tone);
  } catch { return reply(400); }
  const key = env("DEEPSEEK_API_KEY");
  if (!key) return reply(503);
  try {
    // PostgREST checks the caller's JWT and the RPC binds usage to auth.uid().
    const quota = await send(env("SUPABASE_URL") + "/rest/v1/rpc/parcel_reserve_v1", {
      method:"POST", headers:{authorization, apikey:env("SUPABASE_ANON_KEY"), "Content-Type":"application/json"},
      body:"{}", signal:AbortSignal.timeout(5000), redirect:"error"
    });
    if (!quota.ok) return reply([401,403].includes(quota.status) ? 401 : 503);
    if (await quota.json() !== true) return reply(429);
    const response = await send("https://api.deepseek.com/chat/completions", {
      method:"POST", headers:{Authorization:"Bearer "+key,"Content-Type":"application/json"},
      signal:AbortSignal.timeout(45000), redirect:"error",
      body:JSON.stringify({model:env("DEEPSEEK_MODEL") || "deepseek-flash",
        messages:[{role:"system",content:system},{role:"user",content:JSON.stringify(input)}],
        response_format:{type:"json_object"},max_tokens:1500,stream:false,thinking:{type:"disabled"}})
    });
    if (!response.ok) return reply(502);
    const choice = (await response.json()).choices[0];
    if (choice.finish_reason !== "stop") return reply(502);
    const {tasks,meals=[],reply:message,needsClarification=false} = JSON.parse(choice.message.content);
    if (!string(message,2000) || typeof needsClarification !== "boolean") return reply(502);
    return reply(200,{tasks:drafts(tasks),meals:mealDrafts(meals ?? [],8),reply:message,needsClarification,contextVersion:2});
  } catch { return reply(502); }
}
