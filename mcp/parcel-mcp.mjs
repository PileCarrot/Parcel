#!/usr/bin/env node
// Parcel read-only MCP server (stdio). Lets an assistant such as Claude or ChatGPT read your Parcel tasks,
// day, goals and focus history. It never writes. See mcp/README.md.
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
import { day, focusHistory, goals, listTasks, normalize, TAGS } from './data.mjs'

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
const VERSION = '0.1.0'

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
    const res = await fetch(`${BASE}/rest/v1/rpc/parcel_sync_v2`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${await accessToken()}`, 'Content-Type': 'application/json' },
      // Reading only: no payload. Meal and sleep records stay out (include_life false).
      body: JSON.stringify({ include_life: false }),
    })
    if (res.status === 401) { session = { ...session, expires_at: 0 }; throw new Error('登录已过期，请再问一次；仍然失败就重新运行 login。') }
    if (!res.ok) throw new Error(`读取云端数据失败（${res.status}）`)
    raw = await res.json()
  }
  cache = { at: Date.now(), data: normalize(raw) }
  return cache.data
}

// ---------- MCP ----------

const readOnly = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false }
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
]

const INSTRUCTIONS = `Parcel 是用户的时间管理 App。这些工具只读，不能改任何数据；用户想改的话，请他在手机上改。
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
        serverInfo: { name: 'parcel', title: 'Parcel（只读）', version: VERSION },
        instructions: INSTRUCTIONS,
      })
    case 'ping': return reply({})
    case 'tools/list':
      return reply({ tools: TOOLS.map(({ run, ...tool }) => tool) })
    case 'tools/call': {
      const tool = TOOLS.find(t => t.name === params.name)
      if (!tool) return { jsonrpc: '2.0', id, error: { code: -32602, message: `没有这个工具：${params.name}` } }
      try {
        const result = tool.run(await loadData(), params.arguments ?? {})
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
