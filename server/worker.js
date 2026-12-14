// ScreenAsk license server. Cloudflare Worker; KV namespace LICENSES; rate limit CHECK_LIMIT; secret ADMIN_TOKEN.
// POST /check                 app calls once a day; creates the record on first call with a trial
// GET  /admin                 dashboard page (asks for the admin token in the browser)
// GET  /api/licenses[?cursor] one page of licenses, 100 per page (Bearer ADMIN_TOKEN)
// POST /api/licenses/:id      set {disabled: bool} and/or {expires: "YYYY-MM-DD"} (Bearer ADMIN_TOKEN)
//
// KV: lic:<id> is the copy's record, rewritten by every check. adm:<id> holds what the admin decided
// ({disabled, expires}) and always wins. Only the admin writes it: KV reads can be a minute old, so a check
// that wrote it back could undo a "Turn off".

const TRIAL_DAYS = 7;
const UNAPPROVED_TTL_S = 30 * 86400; // trials that are never approved are deleted after 30 days idle
const DAY_MS = 86400000;
const PAGE = 100;
const ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const EXPIRED = "Your ScreenAsk license has ended. Contact the developer to renew it.";
const OFF = "Your ScreenAsk license has been turned off. Contact the developer.";

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

// The record with the admin's decision applied.
const withAdmin = (rec, adm) => (adm ? { ...rec, ...adm, approved: true } : rec);

// Display fields live in KV metadata so the admin list needs no per-record reads.
function metaOf(rec) {
  return {
    name: rec.name,
    expires: rec.expires,
    disabled: rec.disabled,
    lastSeen: rec.lastSeen ?? null,
    approved: rec.approved === true,
  };
}

async function saveLicense(env, id, rec) {
  const opts = { metadata: metaOf(rec) };
  if (!rec.approved) opts.expirationTtl = UNAPPROVED_TTL_S;
  await env.LICENSES.put("lic:" + id, JSON.stringify(rec), opts);
}

async function check(req, env) {
  const ip = req.headers.get("cf-connecting-ip") ?? "unknown";
  const { success } = await env.CHECK_LIMIT.limit({ key: ip });
  if (!success) return json({ error: "too many requests" }, 429);

  const body = await req.json().catch(() => null);
  const machine = String(body?.machine ?? "").toLowerCase();
  const name = String(body?.name ?? "").trim().slice(0, 120);
  if (!ID_RE.test(machine) || !name) return json({ error: "bad request" }, 400);

  const [saved, adm] = await Promise.all([
    env.LICENSES.get("lic:" + machine, "json"),
    env.LICENSES.get("adm:" + machine, "json"),
  ]);
  let rec = saved;
  if (!rec) {
    rec = {
      name,
      created: new Date().toISOString(),
      expires: new Date(Date.now() + TRIAL_DAYS * DAY_MS).toISOString(),
      disabled: false,
      approved: false,
    };
  }
  rec = withAdmin(rec, adm);
  rec.name = name;
  rec.lastSeen = new Date().toISOString();
  rec.version = String(body.version ?? "").slice(0, 20);
  await saveLicense(env, machine, rec);

  const active = rec.disabled === false && Date.now() < Date.parse(rec.expires);
  let message = null;
  if (!active) message = rec.disabled ? OFF : EXPIRED;
  return json({ active, expires: rec.expires, message });
}

// Constant-time comparison so the token can't be guessed from response timing.
function safeEqual(a, b) {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

function isAdmin(req, env) {
  if (!env.ADMIN_TOKEN) return false;
  return safeEqual(req.headers.get("authorization") ?? "", "Bearer " + env.ADMIN_TOKEN);
}

async function listLicenses(url, env) {
  const cursor = url.searchParams.get("cursor") || undefined;
  const page = await env.LICENSES.list({ prefix: "lic:", cursor, limit: PAGE });
  const ids = page.keys.map((k) => k.name.slice(4));
  // One bulk read (at most 100 keys, same as PAGE).
  const adm = ids.length ? await env.LICENSES.get(ids.map((id) => "adm:" + id), "json") : new Map();
  const items = page.keys.map((k, i) => ({ id: ids[i], ...withAdmin(k.metadata ?? {}, adm.get("adm:" + ids[i])) }));
  return json({ items, cursor: page.list_complete ? null : page.cursor });
}

async function updateLicense(id, req, env) {
  const [saved, adm] = await Promise.all([
    env.LICENSES.get("lic:" + id, "json"),
    env.LICENSES.get("adm:" + id, "json"),
  ]);
  if (!saved) return json({ error: "not found" }, 404);
  const rec = withAdmin(saved, adm);
  const body = await req.json().catch(() => ({}));
  if (typeof body.disabled === "boolean") rec.disabled = body.disabled;
  if (typeof body.expires === "string") {
    const day = /^\d{4}-\d{2}-\d{2}$/.test(body.expires) ? body.expires + "T23:59:59Z" : body.expires;
    const t = Date.parse(day);
    if (Number.isNaN(t)) return json({ error: "bad date" }, 400);
    rec.expires = new Date(t).toISOString();
  }
  rec.approved = true; // the admin decided something: keep the record (no idle expiry), or a copy turned off could come back as a new trial
  await env.LICENSES.put("adm:" + id, JSON.stringify({ disabled: rec.disabled, expires: rec.expires }));
  await saveLicense(env, id, rec);
  return json({ id, ...metaOf(rec) });
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (req.method === "POST" && url.pathname === "/check") return check(req, env);
    if (req.method === "GET" && url.pathname === "/admin") {
      return new Response(DASHBOARD, {
        headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" },
      });
    }
    if (url.pathname === "/api/licenses") {
      if (!isAdmin(req, env)) return json({ error: "unauthorized" }, 401);
      if (req.method === "GET") return listLicenses(url, env);
      return json({ error: "method not allowed" }, 405);
    }
    const m = url.pathname.match(/^\/api\/licenses\/([^/]+)$/);
    if (m && req.method === "POST") {
      if (!isAdmin(req, env)) return json({ error: "unauthorized" }, 401);
      const id = m[1].toLowerCase();
      if (!ID_RE.test(id)) return json({ error: "bad id" }, 400);
      return updateLicense(id, req, env);
    }
    return json({ error: "not found" }, 404);
  },
};

const DASHBOARD = `<!doctype html>
<html><head><meta charset="utf-8"><title>ScreenAsk licenses</title>
<style>
body{font:14px -apple-system,system-ui,sans-serif;margin:24px;color:#222}
table{border-collapse:collapse;width:100%;margin-top:12px}
td,th{border-bottom:1px solid #ddd;padding:6px 8px;text-align:left}
.on{color:#080;font-weight:600}.off{color:#b00;font-weight:600}
button{margin-right:4px}
</style></head>
<body>
<h2>ScreenAsk licenses</h2>
<p><input id="tok" type="password" placeholder="Admin token"> <button id="load">Load</button>
<span id="msg"></span></p>
<table><thead><tr><th>Name</th><th>Machine</th><th>Expires (UTC)</th><th>Status</th><th>Last check</th><th></th></tr></thead>
<tbody id="rows"></tbody></table>
<p><button id="more" style="display:none">Load more</button></p>
<script>
var $ = function (s) { return document.querySelector(s); };
var nextCursor = null;
function token() { return sessionStorage.getItem("tok") || ""; }
function api(path, opts) {
  opts = opts || {};
  opts.headers = { authorization: "Bearer " + token(), "content-type": "application/json" };
  return fetch(path, opts).then(function (r) {
    if (r.status === 401) throw new Error("Wrong admin token");
    if (r.status === 429) throw new Error("Too many requests, try again shortly");
    if (!r.ok) throw new Error("Error " + r.status);
    return r.json();
  });
}
function cell(text) { var td = document.createElement("td"); td.textContent = text; return td; }
function status(rec) {
  if (rec.disabled) return "off";
  return Date.now() < Date.parse(rec.expires) ? "active" : "expired";
}
// Sends both fields, and shows the server's answer instead of reloading the list: a read right after a write can be a minute old.
function update(tr, rec, disabled, expires) {
  api("/api/licenses/" + rec.id, { method: "POST", body: JSON.stringify({ disabled: disabled, expires: expires }) })
    .then(function (saved) { tr.replaceWith(row(saved)); $("#msg").textContent = "Saved"; }).catch(showErr);
}
function row(rec) {
  var tr = document.createElement("tr");
  var s = status(rec);
  var st = cell(s);
  st.className = s === "active" ? "on" : "off";
  var dateTd = document.createElement("td");
  var date = document.createElement("input");
  date.type = "date";
  date.value = rec.expires.slice(0, 10);
  dateTd.appendChild(date);
  var act = document.createElement("td");
  var save = document.createElement("button");
  save.textContent = "Save date";
  save.onclick = function () { update(tr, rec, rec.disabled, date.value); };
  var tog = document.createElement("button");
  tog.textContent = rec.disabled ? "Turn on" : "Turn off";
  tog.onclick = function () { update(tr, rec, !rec.disabled, rec.expires); };
  act.appendChild(save);
  act.appendChild(tog);
  tr.appendChild(cell(rec.name));
  tr.appendChild(cell(rec.id.slice(0, 8)));
  tr.appendChild(dateTd);
  tr.appendChild(st);
  tr.appendChild(cell(rec.lastSeen ? rec.lastSeen.slice(0, 10) : ""));
  tr.appendChild(act);
  return tr;
}
// fresh=true replaces the table; otherwise appends the next page.
function load(fresh, cursor) {
  if (fresh) sessionStorage.setItem("tok", $("#tok").value || token());
  var q = cursor ? "?cursor=" + encodeURIComponent(cursor) : "";
  return api("/api/licenses" + q).then(function (page) {
    var rows = $("#rows");
    if (fresh) rows.replaceChildren();
    page.items.forEach(function (rec) { rows.appendChild(row(rec)); });
    nextCursor = page.cursor;
    $("#more").style.display = nextCursor ? "" : "none";
    $("#msg").textContent = rows.children.length + " shown" + (nextCursor ? ", more available" : "");
  }).catch(showErr);
}
function showErr(e) { $("#msg").textContent = e.message; }
$("#load").onclick = function () { load(true); };
$("#more").onclick = function () { load(false, nextCursor); };
if (token()) load(true);
</script>
</body></html>`;
