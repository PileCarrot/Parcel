// Reads and changes one user's cloud snapshot, as that user. Meal and sleep records stay out (include_life false).
import { normalize } from './data.mjs'
import { writable } from './write.mjs'

/** `token()`: the user's access token. `expired()`: called when the cloud no longer takes it. */
export function cloudStore({ base, key, token, expired = () => {}, send = fetch }) {
  const rpc = async body => send(`${base}/rest/v1/rpc/parcel_sync_v2`, {
    method: 'POST',
    headers: { apikey: key, Authorization: `Bearer ${await token()}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ include_life: false, ...body }),
  })
  // No payload: a read.
  const read = async () => {
    const res = await rpc({})
    if (res.status === 401) { expired(); throw new Error('登录已过期，请再问一次；仍然失败就重新登录。') }
    if (!res.ok) throw new Error(`读取云端数据失败（${res.status}）`)
    return res.json()
  }
  return {
    load: async () => normalize(await read()),
    // Write back with the revision just read. The RPC refuses a write that drops rows it holds or that comes
    // after someone else's, so a phone syncing at the same moment is never overwritten: read again.
    async mutate(change) {
      for (let attempt = 0; attempt < 3; attempt++) {
        const { revision, payload: stored } = await read()
        const payload = writable(stored)
        const result = change(payload, new Date())
        const res = await rpc({ expected: revision, payload })
        if (res.ok) return result
        const body = await res.text()
        if (res.status === 409 || body.includes('PT409')) continue
        throw new Error(`写入云端失败（${res.status}）`)
      }
      throw new Error('手机正在同步，写了三次都冲突了。过一会儿再试。')
    },
  }
}
