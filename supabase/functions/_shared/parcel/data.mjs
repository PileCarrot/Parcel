// Turns Parcel data (a cloud v2 snapshot, a backup or the app's state.json) into short answers for an assistant.
// Read-only: nothing here writes back. Formats follow docs/DATA_MODEL.md.

const SWIFT_EPOCH = 978307200 // seconds from 1970-01-01 to 2001-01-01, how v1 files store dates
const DAY_START_HOURS = 4 // the app's day turns over at 04:00 (Meals.dayStart)

export const STATUS = { pending: '未开始', active: '进行中', done: '已完成' }
export const TAGS = { vibeCoding: 'Vibe coding 时可做', commute: '通勤可做', tokenHeavy: 'Token 消耗大', home: '在家做', school: '在学校做' }
const SCOPES = { week: '周计划', month: '月计划', year: '年度目标', longTerm: '三到五年目标' }

/** An instant: ISO 8601 text, or seconds since 2001 in v1 files. */
export function instant(value) {
  if (value == null) return null
  const date = typeof value === 'number' ? new Date((value + SWIFT_EPOCH) * 1000) : new Date(value)
  return Number.isNaN(date.getTime()) ? null : date
}

export function parts(date, timeZone) {
  const f = new Intl.DateTimeFormat('en-CA', {
    timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  })
  return Object.fromEntries(f.formatToParts(date).map(p => [p.type, p.value]))
}

/** yyyy-MM-dd of an instant on the local calendar. */
export function localDate(date, timeZone) {
  const p = parts(date, timeZone)
  return `${p.year}-${p.month}-${p.day}`
}

/** "yyyy-MM-dd HH:mm" local time, or null. */
export function localTime(value, timeZone) {
  const date = instant(value)
  if (!date) return null
  const p = parts(date, timeZone)
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`
}

/** The app day an instant belongs to: 01:30 still counts as the day before. */
export function appDay(value, timeZone) {
  const date = instant(value)
  return date ? localDate(new Date(date.getTime() - DAY_START_HOURS * 3600e3), timeZone) : null
}

/** A Day field: yyyy-MM-dd text in v2, a local midnight in v1. */
export function dayLabel(value, timeZone) {
  if (value == null) return null
  if (typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value)) return value
  const date = instant(value)
  return date ? localDate(new Date(date.getTime() + 12 * 3600e3), timeZone) : null
}

/** "yyyy-MM-dd HH:mm" on the local clock of timeZone, as an instant. */
export function fromLocal(text, timeZone) {
  const m = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})$/.exec(String(text ?? '').trim())
  if (!m) throw new Error(`时间要写成 yyyy-MM-dd HH:mm，比如 2026-12-22 15:00：${text}`)
  const wall = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5])
  const offset = t => {
    const p = parts(new Date(t), timeZone)
    return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute) - Math.floor(t / 60e3) * 60e3
  }
  let t = wall - offset(wall)
  t = wall - offset(t)
  return new Date(t)
}

/** Minutes since midnight of "HH:mm", or null. */
export function minutesOf(text) {
  const m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(String(text))
  return m ? +m[1] * 60 + +m[2] : null
}

export const clock = minutes => `${String(Math.floor(minutes / 60) % 24).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`

/** The stops of a 行程单 with the times they get, in minutes since midnight. The same rule as Trip.rows in the app. */
export function tripRows(trip) {
  let now = trip.start
  return trip.stops.map(stop => {
    const from = Math.max(now, stop.at ?? now)
    const row = { stop, from, to: from + Math.max(1, stop.minutes), late: Math.max(0, now - (stop.at ?? now)) }
    now = row.to
    return row
  })
}

/** Trips that have a day, as the fixed events they amount to. */
export function tripEvents(data, timeZone) {
  return data.tasks.flatMap(task => {
    const label = task.trip?.stops?.length ? dayLabel(task.trip.day, timeZone) : null
    if (!label) return []
    const start = fromLocal(`${label} ${clock(task.trip.start)}`, timeZone)
    return [{ id: task.id, title: task.title, start, end: new Date(start.getTime() + (tripRows(task.trip).at(-1).to - task.trip.start) * 60e3) }]
  })
}

function addDays(label, days) {
  const d = new Date(`${label}T12:00:00Z`)
  d.setUTCDate(d.getUTCDate() + days)
  return d.toISOString().slice(0, 10)
}

/** Accepts the RPC reply, a snapshot, a backup or state.json; keeps only live rows. */
export function normalize(raw) {
  const data = raw && raw.payload && !raw.tasks ? raw.payload : raw
  if (!data || typeof data !== 'object' || !Array.isArray(data.tasks)) throw new Error('不是 Parcel 的数据文件')
  if (data.version > 2) throw new Error('数据来自更新版本的 Parcel，请先更新这个 MCP')
  const live = rows => (Array.isArray(rows) ? rows : []).filter(r => r && !r.deletedAt)
  return {
    version: data.version ?? 1,
    tasks: live(data.tasks), events: live(data.events), records: live(data.records),
    planItems: live(data.planItems), plan: Array.isArray(data.plan) ? data.plan : null,
  }
}

function focusedMinutes(data, ids) {
  const set = new Set(ids)
  return Math.round(data.records.filter(r => set.has(r.taskID)).reduce((s, r) => s + (r.seconds || 0), 0) / 60)
}

function stepsOf(data, task) { return data.tasks.filter(t => t.parentTaskID === task.id) }

export function isDone(data, task) {
  const steps = stepsOf(data, task)
  return task.status === STATUS.done || (steps.length > 0 && steps.every(s => s.status === STATUS.done))
}

function taskView(data, task, tz) {
  const titles = new Map(data.tasks.map(t => [t.id, t.title]))
  const steps = stepsOf(data, task)
  const view = {
    title: task.title,
    category: task.category ?? null,
    status: isDone(data, task) ? STATUS.done : task.status,
    list: task.isOptional ? '想做' : '必须做',
    due: localTime(task.due, tz),
    earliestStart: localTime(task.earliest, tz),
    estimateMinutes: task.estimate,
    focusedMinutes: focusedMinutes(data, [task.id, ...steps.map(s => s.id)]),
    priority: task.priority,
    energy: task.energy,
    kind: task.kind,
  }
  if (task.unfamiliar) view.firstTime = true
  const tags = (task.tags ?? []).map(t => TAGS[t] ?? t)
  if (tags.length) view.tags = tags
  const waits = (task.dependencies ?? []).map(id => titles.get(id)).filter(Boolean)
  if (waits.length) view.waitsFor = waits
  if (task.nextStep) view.noteForNextTime = task.nextStep
  if (task.notes) view.notes = task.notes
  if (task.trip) {
    // Its time is the stops'; the task's own fields say nothing about it.
    for (const key of ['due', 'earliestStart', 'focusedMinutes', 'priority', 'energy', 'kind']) delete view[key]
    const byID = new Map(data.tasks.map(t => [t.id, t]))
    view.trip = {
      date: dayLabel(task.trip.day, tz) ?? '日期待定',
      stops: tripRows(task.trip).map(({ stop, from, to }) => ({
        title: stop.title, start: clock(from), end: clock(to),
        done: byID.has(stop.taskID) ? isDone(data, byID.get(stop.taskID)) : !!stop.doneAt,
        ...(stop.notes ? { notes: stop.notes } : {}),
      })),
    }
  }
  if (steps.length) view.steps = steps.map(s => taskView(data, s, tz))
  return view
}

function byDue(a, b) {
  const x = instant(a.due)?.getTime() ?? Infinity, y = instant(b.due)?.getTime() ?? Infinity
  return x - y || (b.priority ?? 2) - (a.priority ?? 2) || String(a.title).localeCompare(String(b.title))
}

/** Top-level tasks with their steps; open ones by default. */
export function listTasks(data, { list = 'must', includeDone = false, category, tag } = {}, tz) {
  const matches = t => (list === 'all' || (list === 'wish') === !!t.isOptional)
    && (!category || t.category === category)
    && (!tag || (t.tags ?? []).includes(tag) || stepsOf(data, t).some(s => (s.tags ?? []).includes(tag)))
    && (includeDone || !isDone(data, t))
  const tasks = data.tasks.filter(t => !t.parentTaskID && matches(t)).sort(byDue).map(t => taskView(data, t, tz))
  if (!includeDone) {
    for (const t of tasks) if (t.steps) t.steps = t.steps.filter(s => s.status !== STATUS.done)
  }
  return { count: tasks.length, tasks }
}

/** What one app day holds: fixed events, what is due, what was focused on and, from a local file, the plan. */
export function day(data, label, tz, now = new Date()) {
  const date = label ?? appDay(now, tz)
  const within = (start, end) => {
    const a = appDay(start, tz), b = appDay(new Date(instant(end).getTime() - 1), tz)
    return a <= date && date <= b
  }
  const events = [...data.events, ...tripEvents(data, tz)].filter(e => instant(e.start) && instant(e.end) && within(e.start, e.end))
    .sort((a, b) => instant(a.start) - instant(b.start))
    .map(e => ({ title: e.title, start: localTime(e.start, tz), end: localTime(e.end, tz) }))
  const due = data.tasks.filter(t => t.due && appDay(t.due, tz) === date)
    .sort(byDue).map(t => ({ title: t.title, due: localTime(t.due, tz), done: isDone(data, t), list: t.isOptional ? '想做' : '必须做' }))
  const focus = data.records.filter(r => appDay(r.date, tz) === date)
    .sort((a, b) => instant(a.date) - instant(b.date))
    .map(r => ({ title: r.title, start: localTime(r.date, tz), minutes: Math.round((r.seconds || 0) / 60) }))
  const result = {
    date, dayStartsAt: '04:00', events, due,
    focus: { minutes: focus.reduce((s, r) => s + r.minutes, 0), sessions: focus },
  }
  if (data.plan) {
    const titles = new Map(data.tasks.map(t => [t.id, t.title]))
    result.plan = data.plan.filter(b => appDay(b.start, tz) === date)
      .sort((a, b) => instant(a.start) - instant(b.start))
      .map(b => ({ title: titles.get(b.taskID) ?? '（已删除的任务）', start: localTime(b.start, tz), end: localTime(b.end, tz) }))
  } else {
    result.planNote = '云端不保存排程结果。具体几点做什么要在手机上看；这里可以按截止日期和固定事件判断。'
  }
  return result
}

/** Plans and goals for the periods that contain the given day. */
export function goals(data, { includeDone = false, date } = {}, tz, now = new Date()) {
  const today = date ?? appDay(now, tz)
  const current = item => {
    const p = dayLabel(item.period, tz)
    switch (item.scope) {
      case 'week': return p && p <= today && today < addDays(p, 7)
      case 'month': return p && p.slice(0, 7) === today.slice(0, 7)
      case 'year': return p && p.slice(0, 4) === today.slice(0, 4)
      default: return true
    }
  }
  const result = {}
  for (const [scope, label] of Object.entries(SCOPES)) {
    result[label] = data.planItems.filter(i => i.scope === scope && current(i) && (includeDone || !i.done))
      .sort((a, b) => (instant(a.created) ?? 0) - (instant(b.created) ?? 0))
      .map(i => (includeDone ? { text: i.text, done: !!i.done } : i.text))
  }
  return { date: today, ...result }
}

/** Focus minutes per day and per top-level task over the last days. */
export function focusHistory(data, { days = 7 } = {}, tz, now = new Date()) {
  const n = Math.max(1, Math.min(90, Math.round(days)))
  const last = appDay(now, tz), first = addDays(last, -(n - 1))
  const byId = new Map(data.tasks.map(t => [t.id, t]))
  const perDay = {}, perTask = {}
  for (const r of data.records) {
    const d = appDay(r.date, tz)
    if (!d || d < first || d > last) continue
    const minutes = (r.seconds || 0) / 60
    perDay[d] = (perDay[d] ?? 0) + minutes
    const task = byId.get(r.taskID)
    const top = task?.parentTaskID ? byId.get(task.parentTaskID) ?? task : task
    const name = top?.title ?? r.title ?? '自由专注'
    perTask[name] = (perTask[name] ?? 0) + minutes
  }
  const round = o => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, Math.round(v)]))
  const days_ = []
  for (let d = first; d <= last; d = addDays(d, 1)) days_.push({ date: d, minutes: Math.round(perDay[d] ?? 0) })
  return {
    from: first, to: last,
    totalMinutes: Math.round(Object.values(perDay).reduce((s, v) => s + v, 0)),
    perDay: days_,
    perTask: round(Object.fromEntries(Object.entries(perTask).sort((a, b) => b[1] - a[1]))),
  }
}
