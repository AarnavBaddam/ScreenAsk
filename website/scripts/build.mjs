// Builds website/dist: copies src/, downloads the latest release's DMG from GitHub,
// and fills in the version, size, checksum and release notes.
// Needs the GitHub CLI (`gh`), signed in or given GH_TOKEN, with read access to the repo.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const src = path.join(root, 'src');
const dist = path.join(root, 'dist');
const repo = process.env.REPO || process.env.GITHUB_REPOSITORY || 'AarnavBaddam/ScreenAsk';
const ASSET = 'ScreenAsk.dmg';

const gh = (...args) => execFileSync('gh', args, { encoding: 'utf8', maxBuffer: 64 << 20 });

const releases = JSON.parse(gh('api', `repos/${repo}/releases?per_page=100`))
  .filter((r) => !r.draft && !r.prerelease && r.assets.some((a) => a.name === ASSET))
  .sort((a, b) => new Date(b.published_at) - new Date(a.published_at));
if (!releases.length) throw new Error(`No published release of ${repo} has a ${ASSET} asset.`);
const latest = releases[0];

fs.rmSync(dist, { recursive: true, force: true });
fs.cpSync(src, dist, { recursive: true });

const downloads = path.join(dist, 'download');
fs.mkdirSync(downloads, { recursive: true });
const asset = latest.assets.find((a) => a.name === ASSET);
const dmg = execFileSync('gh', ['api', `repos/${repo}/releases/assets/${asset.id}`, '-H', 'Accept: application/octet-stream'],
  { maxBuffer: 2 * 1024 ** 3 });
if (dmg.length !== asset.size) throw new Error(`Downloaded ${dmg.length} bytes of ${ASSET}, expected ${asset.size}.`);
fs.writeFileSync(path.join(downloads, ASSET), dmg);
const sha256 = crypto.createHash('sha256').update(dmg).digest('hex');

const tag = latest.tag_name.replace(/[^\w.-]/g, '');
fs.mkdirSync(path.join(downloads, tag));
fs.copyFileSync(path.join(downloads, ASSET), path.join(downloads, tag, ASSET));

const version = (s) => s.replace(/^v/i, '');
const day = (iso) => new Date(iso).toLocaleDateString('en-US', { year: 'numeric', month: 'long', day: 'numeric', timeZone: 'UTC' });
const size = (n) => (n >= 1e6 ? `${(n / 1e6).toFixed(1)} MB` : `${Math.ceil(n / 1e3)} KB`);
const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

// Release notes are Markdown: enough of it for headings, lists, bold, italics, code and links.
function markdown(text = '') {
  const inline = (s) => esc(s)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[^*\w])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
    .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" rel="noopener">$1</a>');
  const out = [];
  let list = null;
  let para = [];
  const flushPara = () => { if (para.length) out.push(`<p>${inline(para.join(' '))}</p>`); para = []; };
  const flushList = () => { if (list) out.push(`<${list.tag}>${list.items.map((i) => `<li>${inline(i)}</li>`).join('')}</${list.tag}>`); list = null; };
  for (const raw of text.replace(/\r/g, '').split('\n')) {
    const line = raw.trim();
    let m;
    if (!line || /^(-{3,}|\*{3,})$/.test(line)) { flushPara(); flushList(); continue; }
    if ((m = line.match(/^#{1,6}\s+(.*)$/))) { flushPara(); flushList(); out.push(`<h4>${inline(m[1])}</h4>`); continue; }
    if ((m = line.match(/^([-*+]|\d+[.)])\s+(.*)$/))) {
      flushPara();
      const tag = /\d/.test(m[1]) ? 'ol' : 'ul';
      if (list && list.tag !== tag) flushList();
      list ??= { tag, items: [] };
      list.items.push(m[2]);
      continue;
    }
    if (list && /^\s{2,}/.test(raw)) { list.items[list.items.length - 1] += ` ${line}`; continue; }
    flushList();
    para.push(line);
  }
  flushPara();
  flushList();
  return out.join('\n');
}

const changelog = releases.slice(1).map((r) => `
<details>
  <summary><span>Version ${esc(version(r.tag_name))}<small>${day(r.published_at)}</small></span><span class="plus" aria-hidden="true"></span></summary>
  <div class="rel-body">${markdown(r.body)}</div>
</details>`).join('');

const hash = (file) => crypto.createHash('sha256').update(fs.readFileSync(path.join(dist, file))).digest('hex').slice(0, 10);
const values = {
  VERSION: esc(version(latest.tag_name)),
  DATE: day(latest.published_at),
  SIZE: size(dmg.length),
  SHA256: sha256,
  DOWNLOAD_URL: `/download/${ASSET}`,
  RELEASE_NOTES: markdown(latest.body) || '<p>Bug fixes and improvements.</p>',
  CHANGELOG: changelog ? `<h4>Earlier versions</h4>${changelog}` : '',
  YEAR: String(new Date().getUTCFullYear()),
  CSS_V: hash('styles.css'),
  JS_V: hash('main.js'),
};
const indexPath = path.join(dist, 'index.html');
const html = fs.readFileSync(indexPath, 'utf8').replace(/\{\{(\w+)\}\}/g, (m, key) => {
  if (!(key in values)) throw new Error(`Unknown placeholder ${m} in index.html`);
  return values[key];
});
fs.writeFileSync(indexPath, html);

fs.writeFileSync(path.join(dist, 'latest.json'), JSON.stringify({
  version: version(latest.tag_name),
  published: latest.published_at,
  url: `/download/${tag}/${ASSET}`,
  size: dmg.length,
  sha256,
}, null, 2));

console.log(`Built ${path.relative(process.cwd(), dist)} for ScreenAsk ${version(latest.tag_name)} (${size(dmg.length)}, sha256 ${sha256.slice(0, 12)}…)`);
