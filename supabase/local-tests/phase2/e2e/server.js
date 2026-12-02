// Minimal local stand-in for the Supabase API, for end-to-end tests only.
// - POST /rest/v1/rpc/<fn>  : runs public.<fn>(named args) as anon/authenticated
//                             with request.jwt.claims set, like PostgREST.
// - POST /auth/v1/token     : password sign-in for two test accounts.
// - POST /auth/v1/logout, GET /auth/v1/user
// Realtime is not emulated.
const http = require("http");
const { Pool } = require("pg");

const DB = process.env.DB || "fle2e";
const PORT = +(process.env.PORT || 54400);
const pool = new Pool({ host: process.env.PGHOST || "/tmp", port: +(process.env.PGPORT || 54329), user: "postgres", database: DB, max: 8 });

const USERS = {
  "admin@test.local": { id: "1b887311-7bf8-4d95-b493-06f08715bf68", password: "admin-pass" },
  "staff@test.local": { id: "00000000-0000-0000-0000-0000000000b0", password: "staff-pass" },
};

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
function makeJwt(sub, email) {
  const exp = Math.floor(Date.now() / 1000) + 3600;
  return `${b64({ alg: "HS256", typ: "JWT" })}.${b64({ sub, email, role: "authenticated", aud: "authenticated", exp })}.sig`;
}
function readJwt(h) {
  const tok = (h || "").replace(/^Bearer\s+/i, "");
  const parts = tok.split(".");
  if (parts.length !== 3) return null;
  try {
    const p = JSON.parse(Buffer.from(parts[1], "base64url").toString());
    return p.role === "authenticated" && p.sub ? p : null;
  } catch {
    return null;
  }
}

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "*",
  "Access-Control-Allow-Methods": "GET,POST,PATCH,DELETE,OPTIONS",
  "Access-Control-Expose-Headers": "*",
};
function send(res, status, body) {
  res.writeHead(status, { ...cors, ...(body === undefined ? {} : { "Content-Type": "application/json" }) });
  res.end(body === undefined ? undefined : JSON.stringify(body));
}

const procCache = new Map();
async function procInfo(client, fn) {
  if (procCache.has(fn)) return procCache.get(fn);
  const r = await client.query(
    `select p.proretset, format_type(p.prorettype, null) as rettype
       from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname = $1`, [fn]);
  const info = r.rows[0] || null;
  procCache.set(fn, info);
  return info;
}

const log = [];
async function rpc(req, res, fn, body) {
  if (!/^[a-z_][a-z0-9_]*$/.test(fn)) return send(res, 404, { message: "bad fn" });
  const claims = readJwt(req.headers.authorization);
  const role = claims ? "authenticated" : "anon";
  const client = await pool.connect();
  try {
    const info = await procInfo(client, fn);
    if (!info) return send(res, 404, { code: "PGRST202", message: `Could not find the function public.${fn}` });
    const keys = Object.keys(body || {});
    const vals = keys.map((k) => {
      const v = body[k];
      if (v === null || v === undefined) return null;
      if (typeof v === "object") return JSON.stringify(v);
      return String(v);
    });
    const args = keys.map((k, i) => `${k} => $${i + 1}`).join(", ");
    let sql;
    if (info.proretset) sql = `select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) as r from public.${fn}(${args}) t`;
    else if (info.rettype === "void") sql = `select public.${fn}(${args})`;
    else sql = `select to_jsonb(public.${fn}(${args})) as r`;
    await client.query("begin");
    await client.query(`select set_config('role', $1, true), set_config('request.jwt.claims', $2, true)`,
      [role, JSON.stringify(claims ? { sub: claims.sub, role } : { role })]);
    const out = await client.query(sql, vals);
    await client.query("commit");
    log.push({ fn, role, ok: true });
    if (info.rettype === "void") return send(res, 204);
    return send(res, 200, out.rows[0].r);
  } catch (e) {
    await client.query("rollback").catch(() => {});
    log.push({ fn, role, ok: false, code: e.code, message: e.message });
    const status = e.code === "42501" ? (role === "anon" ? 401 : 403) : 400;
    return send(res, status, { code: e.code, message: e.message, details: e.detail ?? null, hint: e.hint ?? null });
  } finally {
    client.release();
  }
}

function session(email) {
  const u = USERS[email];
  const user = { id: u.id, aud: "authenticated", role: "authenticated", email, app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() };
  return {
    access_token: makeJwt(u.id, email), token_type: "bearer", expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: "r-" + u.id, user,
  };
}

http
  .createServer((req, res) => {
    if (req.method === "OPTIONS") return send(res, 204);
    let raw = "";
    req.on("data", (c) => (raw += c));
    req.on("end", async () => {
      const url = new URL(req.url, "http://x");
      let body = {};
      try { body = raw ? JSON.parse(raw) : {}; } catch { return send(res, 400, { message: "bad json" }); }
      const m = url.pathname.match(/^\/rest\/v1\/rpc\/([^/]+)$/);
      if (m && req.method === "POST") return rpc(req, res, m[1], body);
      if (url.pathname === "/auth/v1/token") {
        if (url.searchParams.get("grant_type") === "password") {
          const u = USERS[body.email];
          if (!u || u.password !== body.password) return send(res, 400, { error: "invalid_grant", error_description: "Invalid login credentials", code: "invalid_credentials", msg: "Invalid login credentials" });
          return send(res, 200, session(body.email));
        }
        if (url.searchParams.get("grant_type") === "refresh_token") {
          const email = Object.keys(USERS).find((e) => "r-" + USERS[e].id === body.refresh_token);
          if (!email) return send(res, 400, { error: "invalid_grant" });
          return send(res, 200, session(email));
        }
      }
      if (url.pathname === "/auth/v1/logout") return send(res, 204);
      if (url.pathname === "/auth/v1/user") {
        const c = readJwt(req.headers.authorization);
        if (!c) return send(res, 401, { message: "no user" });
        return send(res, 200, session(c.email).user);
      }
      if (url.pathname === "/__log") return send(res, 200, log);
      // any direct table access means a screen still uses the old path
      log.push({ unexpected: req.method + " " + url.pathname });
      return send(res, 404, { message: "not emulated: " + url.pathname });
    });
  })
  .listen(PORT, () => console.log("emulator on", PORT, "db", DB));
