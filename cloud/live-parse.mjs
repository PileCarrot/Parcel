// Explicit opt-in. Three parse requests, no sync writes. Never print headers or responses.
import assert from 'node:assert/strict';
const token = process.env.PARCEL_TEST_JWT;
const key = process.env.PARCEL_PUBLISHABLE_KEY;
if (!token || !key) {
  console.error('Set PARCEL_TEST_JWT and PARCEL_PUBLISHABLE_KEY for the invited test account.');
  process.exit(2);
}
const endpoint = 'https://eqrwymylblbcehfeseka.supabase.co/functions/v1/parse';
async function parse(payload) {
  const response = await fetch(endpoint, {
    method:'POST', redirect:'error', signal:AbortSignal.timeout(55000),
    headers:{Authorization:'Bearer '+token,apikey:key,'Content-Type':'application/json'},
    body:JSON.stringify(payload)
  });
  if (!response.ok) throw new Error('parse HTTP '+response.status);
  const result = await response.json();
  assert.ok(!result.needsClarification && result.contextVersion === 2);
  return result;
}
const base = {now:'2026-12-18T03:59:00+08:00',focusMinutes:25};
const mealContext = {slots:['早饭','午饭','晚饭'],plans:[]};
const tone = {style:'companion',emoji:'moderate',nudge:'gentle'};
const first = await parse({...base,mealContext,tone,text:'明天午饭吃豆腐饭'});
function verifyMeal(result,dish) {
  assert.ok(result.tasks.length === 0 && result.meals?.length === 1);
  const meal = result.meals[0];
  assert.ok(meal.date === '2026-12-18' && meal.meal === '午饭' && meal.dish.includes(dish));
}
verifyMeal(first,'豆腐');
const updated = await parse({...base,mealContext:{...mealContext,plans:first.meals},tone,
  text:'明天午饭改成南瓜汤'});
verifyMeal(updated,'南瓜');
const legacy = await parse({...base,text:'添加任务画海报，预计两个番茄，无截止日期'});
assert.ok(legacy.tasks.length === 1 && legacy.tasks[0].estimateMinutes === 50 &&
  legacy.tasks[0].title.includes('海报') && !legacy.tasks[0].due && !legacy.meals?.length);
console.log('Meal create, revision, early date and legacy task passed.');
