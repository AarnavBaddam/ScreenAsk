// ScreenAsk license server. Cloudflare Worker, KV namespace LICENSES, secret ADMIN_TOKEN.
// POST /check                 app calls once a day; creates the record on first call with a trial
// GET  /admin                 dashboard page (asks for the admin token in the browser)
// GET  /api/licenses          list (Bearer ADMIN_TOKEN)
// POST /api/licenses/:id      set {disabled: bool} and/or {expires: "YYYY-MM-DD"} (Bearer ADMIN_TOKEN)

const TRIAL_DAYS = 7;
const DAY_MS = 86400000;
const ID_RE = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const EXPIRED = "Your ScreenAsk license has ended. Contact the developer to renew it.";
const OFF = "Your ScreenAsk license has been turned off. Contact the developer.";

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

function isActive(rec) {
  return rec.disabled === false && Date.now() < Date.parse(rec.expires);
}

async function check(req, env) {
  const body = await req.json().catch(() => null);
  const machine = body?.machine;
  const name = String(body?.name ?? "").trim().slice(0, 120);
  if (typeof machine !== "string" || !ID_RE.test(machine) || !name) {
    return json({ error: "bad request" }, 400);
  }
  const key = "lic:" + machine;
  let rec = await env.LICENSES.get(key, "json");
  if (!rec) {
    rec = {
      name,
      created: new Date().toISOString(),
      expires: new Date(Date.now() + TRIAL_DAYS * DAY_MS).toISOString(),
      disabled: false,
    };
  }
  rec.name = name;
  rec.lastSeen = new Date().toISOString();
  rec.version = String(body.version ?? "").slice(0, 20);
  await env.LICENSES.put(key, JSON.stringify(rec));

  const active = isActive(rec);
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

async function listLicenses(env) {
  const out = [];
  let cursor;
  do {
    const page = await env.LICENSES.list({ prefix: "lic:", cursor });
    for (const k of page.keys) {
      const rec = await env.LICENSES.get(k.name, "json");
      if (rec) out.push({ id: k.name.slice(4), ...rec });
    }
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);
  out.sort((a, b) => (a.name || "").localeCompare(b.name || ""));
  return json(out);
}

async function updateLicense(id, req, env) {
  const key = "lic:" + id;
  const rec = await env.LICENSES.get(key, "json");
  if (!rec) return json({ error: "not found" }, 404);
  const body = await req.json().catch(() => ({}));
  if (typeof body.disabled === "boolean") rec.disabled = body.disabled;
  if (typeof body.expires === "string") {
    const day = /^\d{4}-\d{2}-\d{2}$/.test(body.expires) ? body.expires + "T23:59:59Z" : body.expires;
    const t = Date.parse(day);
    if (Number.isNaN(t)) return json({ error: "bad date" }, 400);
    rec.expires = new Date(t).toISOString();
  }
  await env.LICENSES.put(key, JSON.stringify(rec));
  return json({ id, ...rec });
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
      if (req.method === "GET") return listLicenses(env);
      return json({ error: "method not allowed" }, 405);
    }
    const m = url.pathname.match(/^\/api\/licenses\/([^/]+)$/);
    if (m && req.method === "POST") {
      if (!isAdmin(req, env)) return json({ error: "unauthorized" }, 401);
      if (!ID_RE.test(m[1])) return json({ error: "bad id" }, 400);
      return updateLicense(m[1], req, env);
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
<script>
var $ = function (s) { return document.querySelector(s); };
function token() { return sessionStorage.getItem("tok") || ""; }
function api(path, opts) {
  opts = opts || {};
  opts.headers = { authorization: "Bearer " + token(), "content-type": "application/json" };
  return fetch(path, opts).then(function (r) {
    if (r.status === 401) throw new Error("Wrong admin token");
    if (!r.ok) throw new Error("Error " + r.status);
    return r.json();
  });
}
function cell(text) { var td = document.createElement("td"); td.textContent = text; return td; }
function status(rec) {
  if (rec.disabled) return "off";
  return Date.now() < Date.parse(rec.expires) ? "active" : "expired";
}
function update(id, body) {
  return api("/api/licenses/" + id, { method: "POST", body: JSON.stringify(body) }).then(load);
}
function render(list) {
  var rows = $("#rows");
  rows.replaceChildren();
  list.forEach(function (rec) {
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
    save.onclick = function () { update(rec.id, { expires: date.value }).catch(showErr); };
    var tog = document.createElement("button");
    tog.textContent = rec.disabled ? "Turn on" : "Turn off";
    tog.onclick = function () { update(rec.id, { disabled: !rec.disabled }).catch(showErr); };
    act.appendChild(save);
    act.appendChild(tog);
    tr.appendChild(cell(rec.name));
    tr.appendChild(cell(rec.id.slice(0, 8)));
    tr.appendChild(dateTd);
    tr.appendChild(st);
    tr.appendChild(cell(rec.lastSeen ? rec.lastSeen.slice(0, 10) : ""));
    tr.appendChild(act);
    rows.appendChild(tr);
  });
  $("#msg").textContent = list.length + " licenses";
}
function showErr(e) { $("#msg").textContent = e.message; }
function load() {
  sessionStorage.setItem("tok", $("#tok").value || token());
  return api("/api/licenses").then(render).catch(showErr);
}
$("#load").onclick = load;
if (token()) load();
</script>
</body></html>`;
