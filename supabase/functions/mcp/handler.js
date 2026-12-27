// The Parcel MCP server in the cloud (Streamable HTTP, no sessions), for assistants that can't start a program on
// your computer: ChatGPT and Claude on the web and on a phone. Sign-in is Supabase Auth's OAuth 2.1 server; the page
// where you allow it is web/connect. Everything is read and written as the signed-in user. See mcp/README.md.
import { cloudStore } from "../_shared/parcel/cloud.mjs";
import { handle as respond } from "../_shared/parcel/tools.mjs";

const METADATA = "/.well-known/oauth-protected-resource";
const LIMIT = 65536;

const json = (status, data, headers = {}) =>
  Response.json(data, { status, headers: { "Cache-Control": "no-store", ...headers } });
const rpcError = (status, code, message) => json(status, { jsonrpc: "2.0", id: null, error: { code, message } });

/** The first of these that is a real time zone. ChatGPT sends one; web/connect saves the browser's on the account. */
function timeZone(...candidates) {
  for (const zone of candidates) {
    if (typeof zone !== "string" || !zone) continue;
    try { return new Intl.DateTimeFormat("en", { timeZone: zone }).resolvedOptions().timeZone; } catch { /* next */ }
  }
  return "Europe/London";
}

async function text(req) {
  let size = 0, raw = "";
  const decoder = new TextDecoder("utf-8", { fatal: true });
  for await (const chunk of req.body ?? []) {
    if ((size += chunk.length) > LIMIT) return null;
    raw += decoder.decode(chunk, { stream: true });
  }
  return raw + decoder.decode();
}

export async function handle(req, env, send = fetch) {
  const base = env("SUPABASE_URL"), key = env("SUPABASE_ANON_KEY");
  const resource = `${base}/functions/v1/mcp`;
  if (req.method === "GET" && new URL(req.url).pathname.endsWith(METADATA)) {
    return json(200, {
      resource, resource_name: "Parcel Planner", authorization_servers: [`${base}/auth/v1`],
      scopes_supported: ["email", "offline_access"], bearer_methods_supported: ["header"],
    });
  }

  const challenge = () => json(401, { error: "unauthorized" }, {
    "WWW-Authenticate": `Bearer resource_metadata="${resource}${METADATA}", scope="email offline_access"`,
  });
  const authorization = req.headers.get("authorization") ?? "";
  if (!/^Bearer [^\s]+$/i.test(authorization)) return challenge();
  // No server-sent stream and no session to end.
  if (req.method !== "POST") return json(405, { error: "method not allowed" }, { Allow: "POST" });

  // Auth checks the signature, the expiry and that the sign-in hasn't been taken back.
  let user;
  try {
    const res = await send(`${base}/auth/v1/user`, {
      headers: { authorization, apikey: key }, signal: AbortSignal.timeout(5000), redirect: "error",
    });
    if ([401, 403].includes(res.status)) return challenge();
    if (!res.ok) return json(503, { error: "sign-in check unavailable" });
    user = await res.json();
  } catch { return json(503, { error: "sign-in check unavailable" }); }

  let message;
  try {
    const raw = await text(req);
    if (raw === null) return rpcError(413, -32600, "Request too large");
    message = JSON.parse(raw);
  } catch { return rpcError(400, -32700, "Parse error"); }
  if (!message || typeof message !== "object" || Array.isArray(message)) return rpcError(400, -32600, "Invalid Request");
  if (typeof message.method !== "string") return new Response(null, { status: 202 }); // a reply; nothing was asked

  const token = authorization.slice(7);
  const tz = timeZone(message.params?._meta?.["openai/userLocation"]?.timezone, user.user_metadata?.timezone);
  const answer = await respond(message, { tz, ...cloudStore({ base, key, token: () => token, send }) });
  if (!answer || message.id === undefined) return new Response(null, { status: 202 });
  for (const tool of answer.result?.tools ?? []) tool.securitySchemes = [{ type: "oauth2", scopes: [] }];
  return json(200, answer);
}
