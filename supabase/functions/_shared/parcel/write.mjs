// Changes an assistant may make through the MCP: add a task, add a fixed event, find free time, and take back
// something it added. Rows follow docs/DATA_MODEL.md and match what the iOS app encodes (WorkTask, FixedEvent,
// BranchNode), so the app reads them as its own. Everything added is marked source "ai".

import { randomUUID } from 'node:crypto'
import { appDay, instant, localTime, parts } from './data.mjs'

export const GROUPS = ['tasks', 'nodes', 'events', 'records', 'planItems']
const UNSORTED = '待分类'
const POMODORO = 25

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

const id = () => randomUUID().toUpperCase()
const meta = now => ({ id: id(), createdAt: now.toISOString(), updatedAt: now.toISOString(), source: 'ai' })
const text = (value, limit) => {
  const s = String(value ?? '').trim()
  return s ? s.slice(0, limit) : null
}

/** A WorkTask with its branch node, appended to payload. Returns the task. */
export function addTask(payload, args, now, timeZone) {
  const title = text(args.title, 100)
  if (!title) throw new Error('任务需要标题')
  const pomodoros = Math.min(Math.max(Math.round(args.pomodoros ?? 1), 1), 20)
  const task = {
    ...meta(now), title, category: text(args.category, 30) ?? UNSORTED, status: '未开始',
    estimate: pomodoros * POMODORO, segment: 30, priority: 2, energy: '中', kind: args.chore ? '生活' : '其他',
    dependencies: [], notes: text(args.notes, 500) ?? '',
  }
  if (args.due) {
    const due = /^\d{4}-\d{2}-\d{2}$/.test(args.due) ? fromLocal(`${args.due} 23:59`, timeZone) : fromLocal(args.due, timeZone)
    task.due = due.toISOString()
  }
  if (args.earliest) task.earliest = fromLocal(args.earliest, timeZone).toISOString()
  if (args.wish) task.isOptional = true
  const index = payload.nodes.length
  payload.tasks.push(task)
  payload.nodes.push({ ...meta(now), title, taskID: task.id, x: 100 + (index % 3) * 170, y: 60 + Math.floor(index / 3) * 100, collapsed: false })
  return task
}

/** A FixedEvent appended to payload. Returns it. */
export function addEvent(payload, args, now, timeZone) {
  const title = text(args.title, 100)
  if (!title) throw new Error('固定事件需要标题')
  const start = fromLocal(args.start, timeZone)
  const end = args.end ? fromLocal(args.end, timeZone) : new Date(start.getTime() + (args.minutes ?? 60) * 60e3)
  if (!(end > start)) throw new Error('结束时间要晚于开始时间')
  if (end - start > 24 * 3600e3) throw new Error('固定事件最长 24 小时')
  const event = { ...meta(now), title, start: start.toISOString(), end: end.toISOString() }
  if (Array.isArray(args.reminders)) {
    event.reminders = [...new Set(args.reminders.map(Math.round).filter(m => m >= 0 && m <= 10080))].sort((a, b) => b - a)
  }
  if (args.alarm) event.alarm = true
  const location = text(args.location, 100)
  if (location) event.location = location
  const notes = text(args.notes, 500)
  if (notes) event.notes = notes
  payload.events.push(event)
  return event
}

/** Takes back a task (with its steps and nodes) or an event the assistant added and nobody changed since. */
export function removeAdded(payload, rowID, now) {
  const stamp = now.toISOString()
  const untouched = row => row.source === 'ai' && row.createdAt === row.updatedAt
  const gone = []
  const drop = (group, row) => {
    payload[group] = payload[group].filter(r => r.id !== row.id)
    payload.deletions.push({ group, id: row.id, createdAt: row.createdAt, updatedAt: stamp, deletedAt: stamp, source: 'ai' })
    gone.push(row.title)
  }
  const event = payload.events.find(e => e.id === rowID)
  const task = payload.tasks.find(t => t.id === rowID)
  const row = event ?? task
  if (!row) throw new Error('没找到这一项，可能已经删掉了')
  if (!untouched(row)) throw new Error('这一项不是助手加的，或者加了之后在 App 里改过，所以不撤。请在手机上改。')
  if (event) { drop('events', event); return gone }
  const steps = payload.tasks.filter(t => t.parentTaskID === task.id)
  if (steps.some(s => !untouched(s))) throw new Error('这个任务下有你自己的步骤，所以不撤。请在手机上改。')
  for (const t of [...steps, task]) {
    drop('tasks', t)
    for (const node of payload.nodes.filter(n => n.taskID === t.id)) {
      payload.nodes = payload.nodes.filter(n => n.id !== node.id)
      payload.deletions.push({ group: 'nodes', id: node.id, createdAt: node.createdAt, updatedAt: stamp, deletedAt: stamp, source: 'ai' })
    }
  }
  return gone
}

/** Gaps of at least `minutes` between fixed events on one day, within from–until (local HH:mm). */
export function freeTime(data, { date, minutes = 30, from = '09:00', until = '22:00' }, timeZone, now = new Date()) {
  const label = date ?? appDay(now, timeZone)
  const open = fromLocal(`${label} ${from}`, timeZone)
  const close = fromLocal(`${label} ${until}`, timeZone)
  if (!(close > open)) throw new Error('until 要晚于 from')
  // Never offer time already past; round up to the next 5 minutes.
  let cursor = new Date(Math.max(open, Math.ceil(now.getTime() / 300e3) * 300e3))
  const busy = data.events
    .map(e => ({ title: e.title, start: instant(e.start), end: instant(e.end) }))
    .filter(e => e.start && e.end && e.end > open && e.start < close)
    .sort((a, b) => a.start - b.start)
  const gaps = []
  for (const e of [...busy, { start: close, end: close }]) {
    if (e.start - cursor >= minutes * 60e3) {
      gaps.push({ start: localTime(cursor, timeZone), end: localTime(e.start, timeZone), minutes: Math.round((e.start - cursor) / 60e3) })
    }
    if (e.end > cursor) cursor = e.end
  }
  return {
    date: label, window: `${from}–${until}`,
    busy: busy.map(e => ({ title: e.title, start: localTime(e.start, timeZone), end: localTime(e.end, timeZone) })),
    free: gaps,
    note: '只看了固定事件。自动排程的任务块不在云端，挑时间时可以留点余量。',
  }
}

/** The part of an RPC reply that may be sent back: version, the five groups and deletions. */
export function writable(payload) {
  const out = { version: 2, deletions: Array.isArray(payload.deletions) ? payload.deletions : [] }
  for (const g of GROUPS) out[g] = Array.isArray(payload[g]) ? payload[g] : []
  return out
}
