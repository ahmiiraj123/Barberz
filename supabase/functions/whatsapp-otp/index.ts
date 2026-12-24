// Barberz OpenWA proxy. No OTP, phone number, receipt or secret is logged.
const origin = "https://ahmiiraj123.github.io";
const cors = {
  "Access-Control-Allow-Origin": origin,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
  "Content-Type": "application/json",
  "Cache-Control": "no-store"
};
const reply = (data: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: cors });
const unavailable = () => reply({ ok: false, code: "unavailable" }, 503);
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
function normalize(raw: unknown) {
  if (typeof raw !== "string" || raw.length > 32 || !/^[+0-9 ()-]+$/.test(raw)) return "";
  let n = raw.replace(/\D/g, "");
  if (/^07\d{9}$/.test(n)) n = "44" + n.slice(1);
  else if (/^00447\d{9}$/.test(n)) n = n.slice(2);
  return /^447\d{9}$/.test(n) ? n : "";
}
function configuration() {
  const key = Deno.env.get("OPENWA_API_KEY_BARBERZ")?.trim();
  const raw = Deno.env.get("OPENWA_URL")?.trim();
  if (!raw || !key) return null;
  try {
    const url = new URL(raw);
    if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) return null;
    return { base: url.href.replace(/\/+$/, ""), key };
  } catch { return null; }
}
type Config = { base: string; key: string };
let health: { base: string; until: number; ready: boolean } | null = null;
async function ready(config: Config) {
  if (health?.base === config.base && health.until > Date.now()) return health.ready;
  let ok = false;
  try {
    const r = await fetch(config.base + "/health", { signal: AbortSignal.timeout(5000), redirect: "error" });
    const j = await r.json();
    ok = r.ok && j.ok === true && j.service === "openwa-otp" && j.whatsappReady === true;
  } catch { /* unavailable, never log upstream errors */ }
  health = { base: config.base, until: Date.now() + 15000, ready: ok };
  return ok;
}
// Limits are per warm Edge isolate (gateway also enforces cooldown and attempts).
// No database tables are created for rate limiting, by deployment constraint.
const attempts = new Map<string, number[]>();
const used = new Map<string, { id: string; expires: number }>();
const encoder = new TextEncoder();
async function hmac(key: string, value: string) {
  const k = await crypto.subtle.importKey("raw", encoder.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, encoder.encode(value)));
}
const hex = (a: Uint8Array) => Array.from(a, b => b.toString(16).padStart(2, "0")).join("");
const b64 = (s: string) => btoa(s).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
const unb64 = (s: string) => atob(s.replace(/-/g, "+").replace(/_/g, "/"));
function equal(a: string, b: string) {
  if (a.length !== b.length) return false;
  let mismatch = 0;
  for (let i = 0; i < a.length; i++) mismatch |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return mismatch === 0;
}
function ip(req: Request) {
  // The outer gateway appends the proxy-observed address to X-Forwarded-For.
  const forwarded = req.headers.get("x-forwarded-for")?.split(",").pop()?.trim();
  const candidate = forwarded || req.headers.get("cf-connecting-ip") || req.headers.get("x-real-ip") || "unknown";
  return /^[0-9a-f:.]{1,64}$/i.test(candidate) ? candidate.toLowerCase() : "unknown";
}
async function rate(req: Request, config: Config, phone: string, action: string) {
  const now = Date.now();
  for (const [key, values] of attempts) if (!values.some(t => t > now - 3600000)) attempts.delete(key);
  for (const [key, value] of used) if (value.expires <= now) used.delete(key);
  if (attempts.size >= 10000) return { code: "rate_limited", retryAfter: 60 };
  const ph = hex(await hmac(config.key, "phone:" + phone));
  const ih = hex(await hmac(config.key, "ip:" + ip(req)));
  const p = action + ":p:" + ph, i = action + ":i:" + ih;
  const rules: [string, number, number, string][] = action === "send"
    ? [[p, 1, 60000, "cooldown"], [p, 5, 3600000, "rate_limited"], [i, 10, 3600000, "rate_limited"]]
    : action === "verify"
      ? [[p, 5, 300000, "too_many_attempts"], [i, 30, 300000, "rate_limited"]]
      : [[p, 5, 300000, "rate_limited"], [i, 30, 300000, "rate_limited"]];
  // Filter without mutating longer-window history; check and record synchronously.
  for (const [key, max, window, code] of rules) {
    const values = (attempts.get(key) || []).filter(t => t > now - window);
    if (values.length >= max) return { code, retryAfter: Math.max(1, Math.ceil((values[0] + window - now) / 1000)) };
  }
  for (const key of [p, i]) attempts.set(key, [...(attempts.get(key) || []).filter(t => t > now - 3600000), now]);
  return null;
}
async function issue(config: Config, phone: string) {
  const payload = b64(JSON.stringify({ phone, nonce: crypto.randomUUID(), expires: Date.now() + 600000 }));
  return payload + "." + hex(await hmac(config.key, "barberz-otp-receipt:" + payload));
}
async function receipt(config: Config, value: unknown) {
  if (typeof value !== "string" || value.length > 512) return null;
  try {
    const [payload, sig, extra] = value.split(".");
    if (extra || !payload || !sig || !equal(sig, hex(await hmac(config.key, "barberz-otp-receipt:" + payload)))) return null;
    const j = JSON.parse(unb64(payload));
    return normalize(j.phone) === j.phone && uuid.test(j.nonce) && Number.isSafeInteger(j.expires) && j.expires > Date.now() ? j : null;
  } catch { return null; }
}
async function record(req: Request, config: Config, body: Record<string, unknown>) {
  const proof = await receipt(config, body.receipt);
  const id = typeof body.bookingId === "string" ? body.bookingId : "";
  const guest = body.guestProof == null ? null : typeof body.guestProof === "string" && uuid.test(body.guestProof) ? body.guestProof : "";
  if (!proof || !uuid.test(id) || guest === "") return reply({ ok: false, code: "invalid_receipt" }, 400);
  const old = used.get(proof.nonce);
  if (old && old.id !== id) return reply({ ok: false, code: "invalid_receipt" }, 400);
  const limited = await rate(req, config, proof.phone, "record");
  if (limited) return reply({ ok: false, ...limited }, 429);
  const root = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!root || !anon || !service) return unavailable();
  const authorization = req.headers.get("authorization");
  const caller = authorization && /^Bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(authorization) ? authorization : "Bearer " + anon;
  const call = async (path: string, init: RequestInit, key: string, auth: string) =>
    fetch(root + "/rest/v1/" + path, { ...init, headers: { apikey: key, authorization: auth, "Content-Type": "application/json", ...(init.headers || {}) }, signal: AbortSignal.timeout(5000), redirect: "error" });
  // Existing public RPC enforces account ownership or the saved guest booking proof.
  const access = await call("rpc/bz_get_active_booking", { method: "POST", body: JSON.stringify({ p_booking_id: id, p_guest_proof: guest }) }, anon, caller);
  if (!access.ok || !(await access.json())?.some((x: { appointment_id: string }) => x.appointment_id === id)) return reply({ ok: false, code: "booking_access" }, 403);
  const search = new URLSearchParams({ id: "eq." + id, select: "id,customer_phone,phone_verified" });
  const lookup = await call("appointments?" + search, { method: "GET" }, service, "Bearer " + service);
  if (!lookup.ok) return unavailable();
  const row = (await lookup.json())?.[0];
  if (!row || normalize(row.customer_phone) !== proof.phone) return reply({ ok: false, code: "phone_mismatch" }, 400);
  // Scope the update to exactly this booking and original phone so concurrent edits cannot mark another number.
  const where = new URLSearchParams({ id: "eq." + id, customer_phone: "eq." + row.customer_phone, select: "id,phone_verified" });
  const latest = used.get(proof.nonce);
  if (latest && latest.id !== id) return reply({ ok: false, code: "invalid_receipt" }, 400);
  if (used.size >= 10000) return unavailable();
  used.set(proof.nonce, { id, expires: proof.expires });
  const write = await call("appointments?" + where, { method: "PATCH", headers: { Prefer: "return=representation" }, body: JSON.stringify({ phone_verified: true }) }, service, "Bearer " + service);
  if (!write.ok || !(await write.json())?.some((x: { id: string; phone_verified: boolean }) => x.id === id && x.phone_verified === true)) return unavailable();
  let notifications = false;
  if (body.bookingUpdates === true && Deno.env.get("BARBERZ_WA_NOTIFICATIONS_ENABLED") === "true") {
    try {
      const result = await call("rpc/bz_wa_record_consent", { method: "POST", body: JSON.stringify({ p_booking: id, p_verified_phone: proof.phone, p_raw_phone: row.customer_phone, p_nonce: proof.nonce }) }, service, "Bearer " + service);
      notifications = result.ok && (await result.json()) === true;
    } catch { /* do not fail confirmed bookings on notification problems */ }
  }
  return reply({ ok: true, verified: true, notifications });
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return reply({ ok: false, code: "method" }, 405);
  if (req.headers.get("origin") && req.headers.get("origin") !== origin) return reply({ ok: false, code: "origin" }, 403);
  try {
    const raw = await req.text();
    if (raw.length > 2048) return reply({ ok: false, code: "invalid_request" }, 400);
    let body: Record<string, unknown>;
    try { body = JSON.parse(raw); } catch { return reply({ ok: false, code: "invalid_request" }, 400); }
    if (!body || typeof body !== "object" || Array.isArray(body)) return reply({ ok: false, code: "invalid_request" }, 400);
    const action = body.action;
    if (typeof action !== "string" || !["status", "send", "verify", "record"].includes(action)) return reply({ ok: false, code: "invalid_action" }, 400);
    const config = configuration();
    if (!config) return unavailable();
    if (action === "status") return await ready(config) ? reply({ ok: true, available: true, notificationsAvailable: Deno.env.get("BARBERZ_WA_NOTIFICATIONS_ENABLED") === "true" }) : unavailable();
    if (action === "record") return await record(req, config, body);
    const phone = normalize(body.phone);
    if (!phone) return reply({ ok: false, code: "invalid_phone" }, 400);
    // UK reserved fictional mobile range: never send an actual WhatsApp message for UI tests.
    if (/^447700900\d{3}$/.test(phone)) return reply({ ok: false, code: "fictional_phone" }, 400);
    if (action === "verify" && (typeof body.otp !== "string" || !/^\d{6}$/.test(body.otp))) return reply({ ok: false, code: "invalid_otp" }, 400);
    const limited = await rate(req, config, phone, String(action));
    if (limited) return reply({ ok: false, ...limited }, 429);
    if (!await ready(config)) return unavailable();
    const send = action === "send";
    const r = await fetch(config.base + "/api/v1/apps/barberz/" + (send ? "send-otp" : "verify-otp"), {
      method: "POST", redirect: "error", signal: AbortSignal.timeout(8000),
      headers: { "Content-Type": "application/json", "x-api-key": config.key },
      body: JSON.stringify(send ? { phone } : { phone, otp: body.otp })
    });
    let j: Record<string, unknown> = {};
    try { j = await r.json(); } catch { return unavailable(); }
    if (r.ok && j.ok === true && j.app === "barberz") {
      if (send) return reply({ ok: true, expiresIn: Math.min(300, Number(j.expiresIn) || 300), retryAfter: 60 });
      if (j.verified === true) return reply({ ok: true, verified: true, receipt: await issue(config, phone) });
      return unavailable();
    }
    if ([401, 403, 404].includes(r.status) || r.status >= 500) return unavailable();
    const err = typeof j.error === "string" ? j.error.toLowerCase() : "";
    const retryAfter = Math.max(1, Math.min(3600, Number(j.retryAfter) || (send ? 60 : 300)));
    if (r.status === 429) return reply({ ok: false, code: send ? "cooldown" : "too_many_attempts", retryAfter }, 429);
    if (!send && /expired|not found|already used/.test(err)) return reply({ ok: false, code: "expired" }, 400);
    if (!send && /invalid otp/.test(err)) {
      const left = j.attemptsLeft;
      return reply({ ok: false, code: left === 0 ? "too_many_attempts" : "wrong_code", ...(typeof left === "number" ? { attemptsLeft: Math.max(0, Math.min(5, left)) } : {}) }, 400);
    }
    return reply({ ok: false, code: send ? "send_failed" : "wrong_code" }, 400);
  } catch { return unavailable(); }
});
