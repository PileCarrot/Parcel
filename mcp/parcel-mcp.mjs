#!/usr/bin/env node
// Parcel MCP server (stdio). Lets an assistant such as Claude or ChatGPT read your Parcel tasks, day, goals and
// focus history, find free time, and add a task or a fixed event (marked as added by AI, and only those can be
// taken back here). It never edits or deletes what you made. See mcp/README.md.
//
//   node parcel-mcp.mjs login you@example.com   sign in once with a link sent by email
//   node parcel-mcp.mjs status | logout
//   node parcel-mcp.mjs                         run the server (what an MCP client starts)
//   PARCEL_FILE=/path/backup.json node parcel-mcp.mjs   read a local backup or state.json instead of the cloud

import { createHash, randomBytes } from 'node:crypto'
import { createServer } from 'node:http'
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises'
import { homedir, platform } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { createInterface } from 'node:readline'
import { day, focusHistory, goals, listTasks, localTime, normalize, TAGS } from './data.mjs'
import { addEvent, addTask, freeTime, removeAdded, writable } from './write.mjs'

// The same public project and publishable key the iOS app ships with.
const BASE = process.env.PARCEL_SUPABASE_URL ?? 'https://eqrwymylblbcehfeseka.supabase.co'
const KEY = process.env.PARCEL_SUPABASE_KEY ?? 'sb_publishable_Z9HemUNuJFZqxl_M-vWXiA_ccq3UOs7'
const PORT = Number(process.env.PARCEL_MCP_PORT ?? 8765)
const CALLBACK = `http://127.0.0.1:${PORT}/callback`
const DIR = platform() === 'darwin'
  ? join(homedir(), 'Library', 'Application Support', 'ParcelMCP')
  : join(process.env.XDG_CONFIG_HOME ?? join(homedir(), '.config'), 'parcel-mcp')
const SESSION = join(DIR, 'session.json')
const TZ = process.env.PARCEL_TZ ?? Intl.DateTimeFormat().resolvedOptions().timeZone
const VERSION = '0.2.0'

// ---------- Sign-in ----------

async function auth(path, body) {
  const res = await fetch(`${BASE}/auth/v1/${path}`, {
    method: 'POST', headers: { apikey: KEY, 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  })
  const text = await res.text()
  if (!res.ok) {
    if (res.status === 429) throw new Error('发信太频繁或项目本小时额度已用完，请稍后再试。')
    if (path.startsWith('token?grant_type=refresh_token')) throw new Error('登录已失效，请重新运行 login。')
    throw new Error(`登录失败（${res.status}）：${text.slice(0, 200)}`)
  }
  return text ? JSON.parse(text) : {}
}

async function saveSession(s) {
  await mkdir(DIR, { recursive: true, mode: 0o700 })
  const record = { refresh_token: s.refresh_token, access_token: s.access_token, expires_at: Date.now() + (s.expires_in - 60) * 1000, email: s.user?.email }
  await writeFile(SESSION, JSON.stringify(record), { mode: 0o600 })
  return record
}

async function loadSession() {
  try { return JSON.parse(await readFile(SESSION, 'utf8')) } catch { return null }
}

let session
async function accessToken() {
  session ??= await loadSession()
  if (!session) throw new Error('还没有登录。在终端运行：node mcp/parcel-mcp.mjs login 你的邮箱')
  if (session.access_token && session.expires_at > Date.now()) return session.access_token
  // Refresh tokens rotate: keep the new one at once.
  const fresh = await auth('token?grant_type=refresh_token', { refresh_token: session.refresh_token })
  session = await saveSession({ ...fresh, user: fresh.user ?? { email: session.email } })
  return session.access_token
}

async function login(email) {
  if (!email || !email.includes('@')) throw new Error('用法：node mcp/parcel-mcp.mjs login 你的邮箱')
  const verifier = randomBytes(32).toString('base64url')
  const challenge = createHash('sha256').update(verifier).digest('base64url')
  let finish
  const done = new Promise((resolve, reject) => { finish = { resolve, reject } })
  const server = createServer(async (req, res) => {
    const url = new URL(req.url, CALLBACK)
    if (url.pathname !== '/callback') { res.writeHead(404).end(); return }
    const page = (text) => {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
      res.end(`<!doctype html><meta charset="utf-8"><title>Parcel</title><p style="font:16px system-ui;margin:3em">${text}</p>`)
    }
    const code = url.searchParams.get('code')
    if (!code) {
      page('登录没有完成：' + (url.searchParams.get('error_description') ?? '链接里没有登录码，可能已经过期。'))
      finish.reject(new Error('登录链接无效或已过期'))
      return
    }
    try {
      const s = await auth('token?grant_type=pkce', { auth_code: code, code_verifier: verifier })
      await saveSession(s)
      page('已登录 Parcel MCP，可以关掉这个页面。')
      finish.resolve(s.user?.email ?? email)
    } catch (e) { page('登录失败：' + e.message); finish.reject(e) }
  })
  await new Promise((resolve, reject) => server.once('error', reject).listen(PORT, '127.0.0.1', resolve))
  try {
    await auth(`otp?redirect_to=${encodeURIComponent(CALLBACK)}`, {
      email: email.trim(), create_user: false, code_challenge: challenge, code_challenge_method: 's256',
    })
    console.error(`登录邮件已发到 ${email}。请在这台电脑上打开邮件里的链接（10 分钟内有效）……`)
    const timer = setTimeout(() => finish.reject(new Error('10 分钟内没有打开链接，请重新运行 login')), 10 * 60e3)
    const who = await done.finally(() => clearTimeout(timer))
    console.error(`已登录：${who}。登录信息存在 ${SESSION}（只有你的账户能读）。`)
  } finally { server.close() }
}

// ---------- Data ----------

let cache = { at: 0, data: null }
async function loadData() {
  if (cache.data && Date.now() - cache.at < 30e3) return cache.data
  let raw
  if (process.env.PARCEL_FILE) {
    raw = JSON.parse(await readFile(process.env.PARCEL_FILE, 'utf8'))
  } else {
    // No payload: a read. Meal and sleep records stay out (include_life false).
    raw = await rpc({ include_life: false })
  }
  cache = { at: Date.now(), data: normalize(raw) }
  return cache.data
}

// Read, change, write back with the revision just read. The RPC refuses a write that drops rows it holds or
// that comes after someone else's, so a phone syncing at the same moment is never overwritten: read again.
async function mutate(change) {
  if (process.env.PARCEL_FILE) throw new Error('读本地文件时不能修改。要改的话，去掉 PARCEL_FILE 用云端模式。')
  for (let attempt = 0; attempt < 3; attempt++) {
    const read = await rpc({ include_life: false })
    const payload = writable(read.payload)
    const result = change(payload, new Date())
    const res = await fetch(`${BASE}/rest/v1/rpc/parcel_sync_v2`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${await accessToken()}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ include_life: false, expected: read.revision, payload }),
    })
    if (res.ok) { cache = { at: 0, data: null }; return result }
    const body = await res.text()
    if (res.status === 409 || body.includes('PT409')) continue
    throw new Error(`写入云端失败（${res.status}）`)
  }
  throw new Error('手机正在同步，写了三次都冲突了。过一会儿再试。')
}

async function rpc(body) {
  const res = await fetch(`${BASE}/rest/v1/rpc/parcel_sync_v2`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${await accessToken()}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  if (res.status === 401) { session = { ...session, expires_at: 0 }; throw new Error('登录已过期，请再问一次；仍然失败就重新运行 login。') }
  if (!res.ok) throw new Error(`读取云端数据失败（${res.status}）`)
  return res.json()
}

// ---------- MCP ----------

const readOnly = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false }
const adds = { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false }
const TIME = { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}$', description: '本地时间 yyyy-MM-dd HH:mm' }
const summary = (kind, row) => ({
  added: kind, id: row.id, title: row.title,
  ...(row.start ? { start: localTime(row.start, TZ), end: localTime(row.end, TZ) } : {}),
  ...(row.due ? { due: localTime(row.due, TZ) } : {}),
  note: '已写到云端，手机打开 Parcel 同步后就能看到。想撤回就用 undo_added 和这个 id。',
})
const DATE = { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$', description: '日期 yyyy-MM-dd。不填就是今天（凌晨 4 点前算前一天）。' }

const TOOLS = [
  {
    name: 'list_tasks',
    title: '任务列表',
    description: '列出 Parcel 里的任务（一级任务和它的步骤），按截止时间排序。每项有截止、预估分钟、已专注分钟、精力、类型、标签和「给下一次的自己」的留言。默认只列没做完的「必须做」。',
    inputSchema: {
      type: 'object', additionalProperties: false,
      properties: {
        list: { type: 'string', enum: ['must', 'wish', 'all'], description: 'must 必须做（默认），wish 想做，all 全部' },
        include_done: { type: 'boolean', description: '包括已完成的任务，默认否' },
        category: { type: 'string', description: '只看这个大类，比如「课程作业」' },
        tag: { type: 'string', enum: Object.keys(TAGS), description: `只看有这个标签的任务：${Object.entries(TAGS).map(([k, v]) => `${k}=${v}`).join('，')}` },
      },
    },
    annotations: { title: '任务列表', ...readOnly },
    run: (data, a) => listTasks(data, { list: a.list, includeDone: a.include_done, category: a.category, tag: a.tag }, TZ),
  },
  {
    name: 'get_day',
    title: '某一天',
    description: '某一天的固定事件、当天截止的任务和已经做的专注记录。Parcel 的一天从凌晨 4 点开始。云端不保存自动排程结果，所以没有「几点做什么」，除非读的是本地文件。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { date: DATE } },
    annotations: { title: '某一天', ...readOnly },
    run: (data, a) => day(data, a.date, TZ),
  },
  {
    name: 'get_goals',
    title: '计划和目标',
    description: '用户自己写的本周计划、本月计划、年度目标和三到五年目标（含指定日期所在的周、月、年）。这些是用户的方向，用来参考，不要拿来批评用户。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { date: DATE, include_done: { type: 'boolean', description: '包括已打勾的条目，默认否' } } },
    annotations: { title: '计划和目标', ...readOnly },
    run: (data, a) => goals(data, { includeDone: a.include_done, date: a.date }, TZ),
  },
  {
    name: 'get_focus_history',
    title: '专注记录',
    description: '最近几天每天专注了多少分钟，以及按一级任务合计的分钟数。',
    inputSchema: { type: 'object', additionalProperties: false, properties: { days: { type: 'integer', minimum: 1, maximum: 90, description: '最近几天，默认 7' } } },
    annotations: { title: '专注记录', ...readOnly },
    run: (data, a) => focusHistory(data, { days: a.days ?? 7 }, TZ),
  },
  {
    name: 'find_free_time',
    title: '找空闲时间',
    description: '某一天在固定事件之间的空档（默认 9:00–22:00，至少 30 分钟），已经过去的时间不算。用来给新的固定事件挑时间。自动排程的任务块不在云端，挑的时候留点余量。',
    inputSchema: {
      type: 'object', additionalProperties: false,
      properties: {
        date: DATE,
        minutes: { type: 'integer', minimum: 5, maximum: 720, description: '至少要多长，分钟，默认 30' },
        from: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '从几点开始找，HH:mm，默认 09:00' },
        until: { type: 'string', pattern: '^\\d{2}:\\d{2}$', description: '找到几点，HH:mm，默认 22:00' },
      },
    },
    annotations: { title: '找空闲时间', ...readOnly },
    run: (data, a) => freeTime(data, a, TZ),
  },
  {
    name: 'add_event',
    title: '加固定事件',
    description: '在 Parcel 里加一个固定事件（有确定时间的事，比如整理冰箱、看牙、开会）。默认提前 15 和 5 分钟提醒。加之前先跟用户确认时间；不确定什么时候有空，先用 find_free_time。',
    inputSchema: {
      type: 'object', additionalProperties: false, required: ['title', 'start'],
      properties: {
        title: { type: 'string', description: '名称，最多 100 字' },
        start: TIME,
        end: { ...TIME, description: '结束，本地时间 yyyy-MM-dd HH:mm。不填就用 minutes' },
        minutes: { type: 'integer', minimum: 5, maximum: 1440, description: '时长，分钟，默认 60（不填 end 时用）' },
        reminders: { type: 'array', items: { type: 'integer', minimum: 0, maximum: 10080 }, description: '提前几分钟提醒，比如 [15, 5]；[] 不提醒；不填用默认 15 和 5' },
        alarm: { type: 'boolean', description: '开始时响闹钟' },
        location: { type: 'string' },
        notes: { type: 'string' },
      },
    },
    annotations: { title: '加固定事件', ...adds },
    write: (payload, a, now) => summary('固定事件', addEvent(payload, a, now, TZ)),
  },
  {
    name: 'add_task',
    title: '加任务',
    description: '在 Parcel 里加一个待办任务（没有固定时间、让 App 自动排程的事）。有固定时间的用 add_event。',
    inputSchema: {
      type: 'object', additionalProperties: false, required: ['title'],
      properties: {
        title: { type: 'string', description: '标题，最多 100 字' },
        category: { type: 'string', description: '大类，比如「生活」「课程作业」。不填就是「待分类」' },
        pomodoros: { type: 'integer', minimum: 1, maximum: 20, description: '大概几个番茄（每个 25 分钟），默认 1' },
        due: { type: 'string', description: '截止：yyyy-MM-dd（那天 23:59）或 yyyy-MM-dd HH:mm' },
        earliest: { ...TIME, description: '最早什么时候开始，本地时间 yyyy-MM-dd HH:mm' },
        wish: { type: 'boolean', description: '放进「想做」而不是「必须做」' },
        chore: { type: 'boolean', description: '生活类杂事（打扫、买东西）' },
        notes: { type: 'string' },
      },
    },
    annotations: { title: '加任务', ...adds },
    write: (payload, a, now) => summary('任务', addTask(payload, a, now, TZ)),
  },
  {
    name: 'undo_added',
    title: '撤回助手加的内容',
    description: '撤回用 add_task 或 add_event 加的一项（用加的时候返回的 id）。用户自己建的、或加了之后在手机上改过的，不能在这里删。',
    inputSchema: { type: 'object', additionalProperties: false, required: ['id'], properties: { id: { type: 'string' } } },
    annotations: { title: '撤回助手加的内容', readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
    write: (payload, a, now) => ({ removed: removeAdded(payload, a.id, now) }),
  },
]

const INSTRUCTIONS = `Parcel 是用户的时间管理 App。可以读任务、某一天、目标和专注记录，可以加任务（add_task）和固定事件（add_event），
加之前先跟用户确认内容和时间。不能改或删用户自己建的东西，只能用 undo_added 撤回助手加的；用户想改别的，请他在手机上改。
时间都是本地时间（${TZ}）。计划没完成不算失败：回答时不要列「逾期」清单、不要批评，给一个现在能做的最小下一步。
饮食和睡眠记录不会通过这里提供。`

const PROTOCOLS = ['2025-06-18', '2025-03-26', '2024-11-05']

export async function handle(message) {
  const { id, method, params = {} } = message
  const reply = result => ({ jsonrpc: '2.0', id, result })
  switch (method) {
    case 'initialize':
      return reply({
        protocolVersion: PROTOCOLS.includes(params.protocolVersion) ? params.protocolVersion : PROTOCOLS[0],
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'parcel', title: 'Parcel', version: VERSION },
        instructions: INSTRUCTIONS,
      })
    case 'ping': return reply({})
    case 'tools/list':
      return reply({ tools: TOOLS.map(({ run, write, ...tool }) => tool) })
    case 'tools/call': {
      const tool = TOOLS.find(t => t.name === params.name)
      if (!tool) return { jsonrpc: '2.0', id, error: { code: -32602, message: `没有这个工具：${params.name}` } }
      try {
        const args = params.arguments ?? {}
        const result = tool.write ? await mutate((payload, now) => tool.write(payload, args, now)) : tool.run(await loadData(), args)
        return reply({ content: [{ type: 'text', text: JSON.stringify(result, null, 1) }], structuredContent: result })
      } catch (e) {
        return reply({ content: [{ type: 'text', text: e.message }], isError: true })
      }
    }
    default:
      if (id === undefined) return null // notifications such as notifications/initialized
      return { jsonrpc: '2.0', id, error: { code: -32601, message: `不支持：${method}` } }
  }
}

function serve() {
  const lines = createInterface({ input: process.stdin })
  lines.on('line', async line => {
    if (!line.trim()) return
    let message
    try { message = JSON.parse(line) } catch {
      process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Parse error' } }) + '\n')
      return
    }
    const answer = await handle(message)
    if (answer) process.stdout.write(JSON.stringify(answer) + '\n')
  })
}

// ---------- Command line ----------

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, arg] = process.argv.slice(2)
  try {
    if (command === 'login') await login(arg)
    else if (command === 'logout') { await rm(SESSION, { force: true }); console.error('已退出，删除了本机的登录信息。') }
    else if (command === 'status') {
      const s = await loadSession()
      console.error(process.env.PARCEL_FILE ? `读本地文件：${process.env.PARCEL_FILE}` : s ? `已登录：${s.email ?? '（未知邮箱）'}` : '未登录')
    } else if (!command) serve()
    else throw new Error(`不认识的命令：${command}。可用：login 邮箱、status、logout，或不带参数运行服务。`)
  } catch (e) { console.error(e.message); process.exit(1) }
}
