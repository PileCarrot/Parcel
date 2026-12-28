// node --test mcp/   (no network: reads a fixture through PARCEL_FILE)
import assert from 'node:assert/strict'
import { mkdtemp, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { appDay, day, dayLabel, focusHistory, goals, instant, listTasks, normalize } from '../supabase/functions/_shared/parcel/data.mjs'

const TZ = 'Asia/Shanghai'
const now = new Date('2026-12-20T06:00:00Z') // 14:00 in Shanghai
const meta = { createdAt: '2026-12-01T00:00:00Z', updatedAt: '2026-12-01T00:00:00Z', source: 'user' }
const T = (id, extra) => ({ ...meta, id, title: id, category: '课程作业', status: '未开始', estimate: 60, segment: 25, priority: 2,
  energy: '中', kind: '输出', dependencies: [], notes: '', ...extra })
const snapshot = {
  revision: 3,
  payload: {
    version: 2,
    tasks: [
      T('报告', { due: '2026-12-20T15:00:00Z', nextStep: '从第二节开始', tags: ['home'] }),
      T('写引言', { parentTaskID: '报告', status: '已完成' }),
      T('画图', { parentTaskID: '报告', dependencies: ['写引言'] }),
      T('看电影', { isOptional: true, kind: '输入' }),
      T('旧任务', { status: '已完成' }),
    ],
    nodes: [],
    events: [{ ...meta, id: 'e1', title: '上课', start: '2026-12-20T01:00:00Z', end: '2026-12-20T03:00:00Z' },
             { ...meta, id: 'e2', title: '明天的课', start: '2026-12-21T01:00:00Z', end: '2026-12-21T02:00:00Z' }],
    records: [{ ...meta, id: 'r1', taskID: '写引言', title: '写引言', date: '2026-12-20T02:00:00Z', seconds: 1500 },
              { ...meta, id: 'r2', taskID: '报告', title: '报告', date: '2026-12-19T18:30:00Z', seconds: 600 }, // 02:30 local: still the 19th
              { ...meta, id: 'r3', title: '删掉的', date: '2026-12-20T02:00:00Z', seconds: 900, deletedAt: '2026-12-20T03:00:00Z' }],
    planItems: [{ ...meta, id: 'p1', scope: 'week', period: '2026-12-14', text: '交报告', done: false, created: '2026-12-14T01:00:00Z' },
                { ...meta, id: 'p2', scope: 'week', period: '2026-12-07', text: '上周的', done: false, created: '2026-12-07T01:00:00Z' },
                { ...meta, id: 'p3', scope: 'year', period: '2026-01-01', text: '拿到实习', done: false, created: '2026-01-01T01:00:00Z' },
                { ...meta, id: 'p4', scope: 'longTerm', text: '自己的工作室', done: true, created: '2026-01-01T01:00:00Z' }],
    deletions: [],
  },
}

test('dates: ISO, v1 numbers and the 04:00 day turnover', () => {
  assert.equal(instant(0).toISOString(), '2001-01-01T00:00:00.000Z')
  assert.equal(appDay('2026-12-19T18:30:00Z', TZ), '2026-12-19')
  assert.equal(appDay('2026-12-19T20:30:00Z', TZ), '2026-12-20')
  assert.equal(dayLabel('2026-12-14', TZ), '2026-12-14')
  const midnight = (new Date('2026-12-13T16:00:00Z').getTime() / 1000) - 978307200 // Shanghai midnight, v1 style
  assert.equal(dayLabel(midnight, TZ), '2026-12-14')
})

test('tasks: open must-do with open steps, focus summed over steps', () => {
  const data = normalize(snapshot)
  const { tasks } = listTasks(data, {}, TZ)
  assert.deepEqual(tasks.map(t => t.title), ['报告'])
  assert.equal(tasks[0].due, '2026-12-20 23:00')
  assert.equal(tasks[0].focusedMinutes, 35)
  assert.deepEqual(tasks[0].steps.map(s => s.title), ['画图'])
  assert.deepEqual(tasks[0].steps[0].waitsFor, ['写引言'])
  assert.deepEqual(tasks[0].tags, ['在家做'])
  assert.equal(listTasks(data, { list: 'wish' }, TZ).tasks[0].title, '看电影')
  assert.equal(listTasks(data, { list: 'all', includeDone: true }, TZ).count, 3)
  assert.equal(listTasks(data, { tag: 'home' }, TZ).count, 1)
  assert.equal(listTasks(data, { tag: 'commute' }, TZ).count, 0)
})

test('day, goals and focus history', () => {
  const data = normalize(snapshot)
  const today = day(data, undefined, TZ, now)
  assert.equal(today.date, '2026-12-20')
  assert.deepEqual(today.events.map(e => e.title), ['上课'])
  assert.deepEqual(today.due.map(t => t.title), ['报告'])
  assert.equal(today.focus.minutes, 25)
  assert.ok(today.planNote && !today.plan)
  const g = goals(data, {}, TZ, now)
  assert.deepEqual(g['周计划'], ['交报告'])
  assert.deepEqual(g['年度目标'], ['拿到实习'])
  assert.deepEqual(g['三到五年目标'], [])
  assert.equal(goals(data, { includeDone: true }, TZ, now)['三到五年目标'][0].done, true)
  const h = focusHistory(data, { days: 2 }, TZ, now)
  assert.deepEqual(h.perDay, [{ date: '2026-12-19', minutes: 10 }, { date: '2026-12-20', minutes: 25 }])
  assert.deepEqual(h.perTask, { 报告: 35 })
})

test('refuses newer data and non-Parcel files', () => {
  assert.throws(() => normalize({ version: 3, tasks: [] }), /更新/)
  assert.throws(() => normalize({ hello: 1 }), /不是 Parcel/)
})

test('MCP protocol over a local file', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'parcel-mcp-'))
  const file = join(dir, 'backup.json')
  await writeFile(file, JSON.stringify({ ...snapshot.payload, plan: [{ id: 'b1', taskID: '画图', start: '2026-12-20T07:00:00Z', end: '2026-12-20T07:25:00Z' }] }))
  process.env.PARCEL_FILE = file
  const { handle } = await import('./parcel-mcp.mjs')
  const init = await handle({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18' } })
  assert.equal(init.result.protocolVersion, '2025-06-18')
  assert.equal(await handle({ jsonrpc: '2.0', method: 'notifications/initialized' }), null)
  const list = await handle({ jsonrpc: '2.0', id: 2, method: 'tools/list' })
  assert.deepEqual(list.result.tools.map(t => t.name),
    ['list_tasks', 'get_day', 'get_goals', 'get_focus_history', 'find_free_time', 'add_event', 'add_task', 'add_trip', 'undo_added'])
  assert.ok(list.result.tools.every(t => !('run' in t) && !('write' in t)))
  assert.deepEqual(list.result.tools.filter(t => !t.annotations.readOnlyHint).map(t => t.name), ['add_event', 'add_task', 'add_trip', 'undo_added'])
  const call = await handle({ jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'get_day', arguments: { date: '2026-12-20' } } })
  assert.equal(call.result.structuredContent.plan[0].title, '画图')
  assert.equal(JSON.parse(call.result.content[0].text).date, '2026-12-20')
  // A local file is never written.
  const write = await handle({ jsonrpc: '2.0', id: 6, method: 'tools/call', params: { name: 'add_task', arguments: { title: '整理冰箱' } } })
  assert.ok(write.result.isError && write.result.content[0].text.includes('本地文件'))
  const missing = await handle({ jsonrpc: '2.0', id: 4, method: 'tools/call', params: { name: 'delete_everything' } })
  assert.equal(missing.error.code, -32602)
  assert.equal((await handle({ jsonrpc: '2.0', id: 5, method: 'resources/list' })).error.code, -32601)
})
