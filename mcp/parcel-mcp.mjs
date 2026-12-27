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
import { cloudStore } from '../supabase/functions/_shared/parcel/cloud.mjs'
import { normalize } from '../supabase/functions/_shared/parcel/data.mjs'
import { handle as respond } from '../supabase/functions/_shared/parcel/tools.mjs'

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

const cloud = cloudStore({
  base: BASE, key: KEY, token: accessToken, expired: () => { session = { ...session, expires_at: 0 } },
})

let cache = { at: 0, data: null }
async function load() {
  if (cache.data && Date.now() - cache.at < 30e3) return cache.data
  const data = process.env.PARCEL_FILE ? normalize(JSON.parse(await readFile(process.env.PARCEL_FILE, 'utf8'))) : await cloud.load()
  cache = { at: Date.now(), data }
  return data
}

async function mutate(change) {
  if (process.env.PARCEL_FILE) throw new Error('读本地文件时不能修改。要改的话，去掉 PARCEL_FILE 用云端模式。')
  const result = await cloud.mutate(change)
  cache = { at: 0, data: null }
  return result
}

// ---------- MCP ----------

export const handle = message => respond(message, { tz: TZ, load, mutate })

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
