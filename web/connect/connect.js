const AUTH = 'https://eqrwymylblbcehfeseka.supabase.co/auth/v1/'
const KEY = 'sb_publishable_Z9HemUNuJFZqxl_M-vWXiA_ccq3UOs7' // public, the same one the app ships with
const query = new URLSearchParams(location.search)
const request = query.get('authorization_id')
const VERIFIER = 'parcel.connect.verifier' // so that the link in the email only works in the browser that asked for it
const $ = id => document.getElementById(id)
let token, email

const show = id => { for (const part of ['mail', 'check', 'ask', 'grants']) $(part).hidden = part !== id }
const note = text => { $('note').textContent = text }

async function call(path, body, method = body ? 'POST' : 'GET') {
  const res = await fetch(AUTH + path, {
    method, referrerPolicy: 'no-referrer', body: body && JSON.stringify(body),
    headers: { apikey: KEY, 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
  })
  const text = await res.text()
  if (!res.ok) throw Object.assign(new Error(text), { status: res.status })
  return text ? JSON.parse(text) : {}
}

/** Runs one step with every button off, and says `failed` if it doesn't work. */
async function step(failed, work) {
  const buttons = [...document.querySelectorAll('button')]
  buttons.forEach(b => { b.disabled = true })
  note('')
  try { await work() } catch (e) {
    note(e.status === 429 ? '太频繁了，过一会儿再试。' : e.status ? failed : '连不上网络，再试一次。')
  } finally { buttons.forEach(b => { b.disabled = false }) }
}

/** Back to the assistant. Never a javascript: or data: address. */
function leave(address) {
  const url = new URL(address)
  if (url.protocol !== 'https:' && !['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)) throw new Error('address')
  show(); note('好了，正在回去…')
  location.assign(url.href)
}

const base64url = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=/g, '')

/** Signed in: ask, or show what is connected. */
async function enter() {
  try { await (request ? review() : list()) } catch {
    show(); note(request ? '这次连接已经过期。回到 AI 里重新点一次连接。' : '暂时读不到连接，刷新再试。')
  }
}

async function review() {
  const details = await call(`oauth/authorizations/${encodeURIComponent(request)}`)
  if (details.redirect_url) return leave(details.redirect_url) // allowed before
  // Anyone can register any name, so the address it goes back to is shown as well.
  $('title').textContent = `让「${details.client?.name || '未命名的 App'}」使用 Parcel？`
  $('host').textContent = new URL(details.redirect_uri).host
  show('ask')
}

async function list() {
  const grants = await call('user/oauth/grants')
  $('title').textContent = grants.length ? '已连接的 AI' : '还没有连接 AI'
  $('grants').replaceChildren(...grants.map(({ client }) => {
    const row = document.createElement('li'), button = document.createElement('button')
    button.textContent = '断开'
    button.onclick = () => step('没有断开，再试一次。', async () => {
      await call(`user/oauth/grants?client_id=${encodeURIComponent(client.id)}`, undefined, 'DELETE')
      await list()
    })
    row.append(client.name || '未命名的 App', button)
    return row
  }))
  show('grants')
}

$('mail').onsubmit = event => {
  event.preventDefault()
  step('没有发出去。检查一下邮箱，是不是 Parcel 里登录的那个。', async () => {
    email = $('email').value.trim()
    const verifier = base64url(crypto.getRandomValues(new Uint8Array(32)))
    localStorage.setItem(VERIFIER, verifier)
    const challenge = base64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)))
    const here = location.origin + location.pathname + (request ? `?authorization_id=${encodeURIComponent(request)}` : '')
    await call(`otp?redirect_to=${encodeURIComponent(here)}`, { email, create_user: false, code_challenge: challenge, code_challenge_method: 's256' })
    show('check'); $('code').focus()
    note('邮件里只有链接的话，在这个浏览器里打开它。')
  })
}
$('again').onclick = () => { $('code').value = ''; note(''); show('mail') }
$('check').onsubmit = event => {
  event.preventDefault()
  step('验证码不对，或者已经过期。', async () => {
    token = (await call('verify', { type: 'email', email, token: $('code').value.trim() })).access_token
    localStorage.removeItem(VERIFIER)
    await enter()
  })
}
const decide = action => step('没有成功。回到 AI 里重新点一次连接。', async () => {
  if (action === 'approve') {
    // The server has no clock of yours: 「今天」 and event times need your time zone. Not worth stopping for.
    await call('user', { data: { timezone: Intl.DateTimeFormat().resolvedOptions().timeZone } }, 'PUT').catch(() => {})
  }
  leave((await call(`oauth/authorizations/${encodeURIComponent(request)}/consent`, { action })).redirect_url)
})
$('allow').onclick = () => decide('approve')
$('deny').onclick = () => decide('deny')

// Inside someone else's page, a click could be tricked out of you.
if (window.top !== window.self) note('请在单独的页面里打开。')
else if (query.has('code')) {
  history.replaceState(null, '', location.pathname + (request ? `?authorization_id=${encodeURIComponent(request)}` : ''))
  show('mail')
  step('链接已经过期，或者不是在这个浏览器里要的。重新发一封。', async () => {
    const verifier = localStorage.getItem(VERIFIER) ?? ''
    localStorage.removeItem(VERIFIER)
    token = (await call('token?grant_type=pkce', { auth_code: query.get('code'), code_verifier: verifier })).access_token
    await enter()
  })
} else show('mail')
