// node --test mcp/   (no network)
import assert from 'node:assert/strict'
import test from 'node:test'
import { normalize } from '../supabase/functions/_shared/parcel/data.mjs'
import { addEvent, addTask, freeTime, fromLocal, removeAdded, writable } from '../supabase/functions/_shared/parcel/write.mjs'

const TZ = 'Europe/London'
const now = new Date('2026-12-21T10:02:00Z')
const meta = { createdAt: '2026-12-01T00:00:00Z', updatedAt: '2026-12-01T00:00:00Z', source: 'user' }
const base = () => writable({
  version: 2, tasks: [], nodes: [], records: [], planItems: [], deletions: [], extra: 'dropped',
  events: [{ ...meta, id: 'E1', title: '上课', start: '2026-12-21T13:00:00Z', end: '2026-12-21T15:00:00Z' }],
})

test('local times, summer and winter', () => {
  assert.equal(fromLocal('2026-12-22 15:00', TZ).toISOString(), '2026-12-22T15:00:00.000Z')
  assert.equal(fromLocal('2026-07-01 09:00', TZ).toISOString(), '2026-07-01T08:00:00.000Z')
  assert.equal(fromLocal('2026-12-22 15:00', 'Asia/Shanghai').toISOString(), '2026-12-22T07:00:00.000Z')
  assert.throws(() => fromLocal('明天下午', TZ))
})

test('only the groups the RPC accepts are sent back', () => {
  assert.deepEqual(Object.keys(base()).sort(), ['deletions', 'events', 'nodes', 'planItems', 'records', 'tasks', 'version'])
})

test('free time skips the past and fixed events', () => {
  const free = freeTime(normalize(base()), { date: '2026-12-21', minutes: 60 }, TZ, now)
  assert.deepEqual(free.free.map(g => [g.start, g.end]), [['2026-12-21 10:05', '2026-12-21 13:00'], ['2026-12-21 15:00', '2026-12-21 22:00']])
  assert.equal(free.busy[0].title, '上课')
  assert.equal(freeTime(normalize(base()), { date: '2026-12-21', minutes: 600 }, TZ, now).free.length, 0)
})

test('an added task and event look like the app\'s own rows', () => {
  const payload = base()
  const task = addTask(payload, { title: ' 整理冰箱 ', pomodoros: 2, due: '2026-12-23', chore: true }, now, TZ)
  assert.equal(task.title, '整理冰箱')
  assert.equal(task.category, '待分类')
  assert.equal(task.estimate, 50)
  assert.equal(task.kind, '生活')
  assert.equal(task.due, '2026-12-23T23:59:00.000Z')
  assert.equal(task.source, 'ai')
  assert.match(task.id, /^[0-9A-F-]{36}$/)
  for (const key of ['status', 'segment', 'priority', 'energy', 'dependencies', 'notes', 'createdAt', 'updatedAt']) assert.ok(key in task, key)
  assert.equal(payload.nodes[0].taskID, task.id)
  const event = addEvent(payload, { title: '整理冰箱', start: '2026-12-22 18:00', minutes: 30, reminders: [5, 15, 5], location: ' 家 ' }, now, TZ)
  assert.equal(event.end, '2026-12-22T18:30:00.000Z')
  assert.deepEqual(event.reminders, [15, 5])
  assert.equal(event.location, '家')
  assert.ok(!('alarm' in event))
  assert.throws(() => addEvent(payload, { title: 'x', start: '2026-12-22 18:00', end: '2026-12-22 17:00' }, now, TZ))
  assert.throws(() => addTask(payload, { title: '  ' }, now, TZ))
})

test('only untouched rows the assistant added can be taken back', () => {
  const payload = base()
  const task = addTask(payload, { title: '买牛奶' }, now, TZ)
  const later = new Date(now.getTime() + 60e3)
  assert.throws(() => removeAdded(payload, 'E1', later), /不是助手加的/)
  assert.throws(() => removeAdded(payload, 'nope', later), /没找到/)
  assert.deepEqual(removeAdded(payload, task.id, later), ['买牛奶'])
  assert.equal(payload.tasks.length, 0)
  assert.equal(payload.nodes.length, 0)
  assert.deepEqual(payload.deletions.map(d => d.group).sort(), ['nodes', 'tasks'])
  assert.ok(payload.deletions.every(d => d.deletedAt === d.updatedAt && d.updatedAt === later.toISOString() && !('archived' in d)))
  // Changed on the phone since: stays.
  const event = addEvent(payload, { title: '看牙', start: '2026-12-22 09:00' }, now, TZ)
  event.updatedAt = later.toISOString(); event.source = 'user'
  assert.throws(() => removeAdded(payload, event.id, later))
})
