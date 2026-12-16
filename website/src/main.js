(() => {
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];

  /* Nav */
  const nav = $('#nav');
  const toggle = $('#nav-toggle');
  toggle.addEventListener('click', () => {
    const open = nav.classList.toggle('open');
    toggle.setAttribute('aria-expanded', String(open));
  });
  $$('#nav-links a').forEach((a) => a.addEventListener('click', () => {
    nav.classList.remove('open');
    toggle.setAttribute('aria-expanded', 'false');
  }));

  /* Reveal on scroll */
  const revealer = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (e.isIntersecting) { e.target.classList.add('in'); revealer.unobserve(e.target); }
    }
  }, { rootMargin: '0px 0px -8% 0px' });
  $$('[data-reveal]').forEach((el) => revealer.observe(el));

  /* Scroll-linked progress: --p on [data-progress], plus per-section hooks */
  const tracked = $$('[data-progress]');
  const hooks = {};
  function onScroll() {
    const vh = innerHeight;
    nav.classList.toggle('scrolled', scrollY > 8);
    for (const el of tracked) {
      const r = el.getBoundingClientRect();
      if (r.bottom < -vh || r.top > vh * 2) continue;
      const p = el.dataset.progress === 'sticky'
        ? clamp(-r.top / Math.max(1, r.height - vh))
        : clamp((vh - r.top) / (vh * 0.8));
      el.style.setProperty('--p', p.toFixed(4));
      hooks[el.id]?.(p);
    }
  }
  let ticking = false;
  addEventListener('scroll', () => {
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(() => { ticking = false; onScroll(); });
  }, { passive: true });
  addEventListener('resize', onScroll);

  /* Statement: words light up as you scroll */
  const words = $('#words');
  if (words) {
    const list = words.textContent.trim().split(/\s+/);
    words.innerHTML = list.map((w, i) => `<span${i >= list.length - 2 ? ' class="g"' : ''}>${w}</span> `).join('');
    const spans = $$('span', words);
    hooks.statement = (p) => {
      const lit = Math.round(clamp(p * 1.25) * spans.length);
      spans.forEach((s, i) => s.classList.toggle('lit', i < lit));
    };
    if (reduce) spans.forEach((s) => s.classList.add('lit'));
  }

  /* Run a looping animation only while it's on screen */
  function whileVisible(el, threshold, loop) {
    let visible = false;
    let running = false;
    const run = async () => {
      running = true;
      while (visible) await loop(() => visible);
      running = false;
    };
    new IntersectionObserver(([e]) => {
      visible = e.isIntersecting;
      if (visible && !running) run();
    }, { threshold }).observe(el);
  }

  /* Hero demo: ⌥⇧Space → screenshot → ask → streamed answer */
  const demo = $('#demo');
  if (demo) {
    const ask = $('.ask', demo);
    const typed = $('.ask-typed', demo);
    const answer = $('.ask-answer', demo);
    const keys = $$('.keys-hud kbd', demo);
    const question = 'why is this crashing?';
    const reply = '`fetch()` returns **None** when the request fails, so line 10 loops over nothing. '
      + 'Return an empty list instead — `return []` — or call `r.raise_for_status()` to surface the error.';
    const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
    const tokens = reply.match(/`[^`]+`|\*\*[^*]+\*\*|\S+/g).map((t) =>
      t.startsWith('`') ? `<code>${esc(t.slice(1, -1))}</code>`
        : t.startsWith('**') ? `<strong>${esc(t.slice(2, -2))}</strong>`
          : esc(t));

    const finalState = () => {
      demo.classList.add('asking');
      ask.classList.add('has-text', 'answering');
      typed.textContent = question;
      answer.innerHTML = tokens.join(' ');
    };

    if (reduce) finalState();
    else whileVisible(demo, 0.3, async (alive) => {
      demo.classList.remove('asking', 'keys', 'snap');
      ask.classList.remove('has-text', 'busy', 'answering');
      typed.textContent = '';
      answer.innerHTML = '';
      await sleep(900);
      if (!alive()) return;

      demo.classList.add('keys');
      await sleep(450);
      for (const k of keys) { k.classList.add('down'); await sleep(170); }
      await sleep(380);
      keys.forEach((k) => k.classList.remove('down'));
      demo.classList.add('snap');
      await sleep(260);
      demo.classList.remove('keys');
      demo.classList.add('asking');
      await sleep(700);

      ask.classList.add('has-text');
      for (const ch of question) { typed.textContent += ch; await sleep(45 + Math.random() * 55); }
      await sleep(420);
      ask.classList.add('busy');
      await sleep(900);
      ask.classList.add('answering');
      for (const t of tokens) {
        answer.insertAdjacentHTML('beforeend', `<span class="w">${t}</span> `);
        await sleep(55 + Math.random() * 45);
      }
      ask.classList.remove('busy');
      await sleep(4200);
      demo.classList.remove('asking');
      await sleep(600);
    });
  }

  /* Keycaps press in sequence */
  const keycaps = $('#keycaps');
  if (keycaps && !reduce) {
    const caps = $$('.cap', keycaps);
    whileVisible(keycaps, 0.5, async () => {
      await sleep(700);
      for (const c of caps) { c.classList.add('down'); await sleep(200); }
      await sleep(900);
      for (const c of caps.slice().reverse()) { c.classList.remove('down'); await sleep(60); }
      await sleep(1300);
    });
  }

  /* Watch mode: scroll scrubs through questions and notifications */
  const watchMac = $('#watch-mac');
  if (watchMac) {
    const steps = $$('#watch-steps li');
    const qs = $$('.q', watchMac);
    const scan = $('.scan', watchMac);
    const toasts = $$('.toast', watchMac);
    const starts = [0.14, 0.31, 0.48, 0.65];
    const STOP = 0.86;

    hooks.watch = (p) => {
      const on = p > 0.05 && p < STOP;
      watchMac.classList.toggle('watching', on);

      const step = p < 0.16 ? 0 : p < 0.45 ? 1 : p < STOP ? 2 : 3;
      steps.forEach((li, i) => li.classList.toggle('on', i === step));

      let current = -1;
      starts.forEach((s, i) => { if (p >= s) current = i; });
      const active = on && current >= 0;
      scan.style.opacity = active ? '1' : '0';
      if (current >= 0) {
        const q = qs[current];
        scan.style.setProperty('--y', `${q.offsetTop}px`);
        scan.style.height = `${q.offsetHeight}px`;
      }

      let answered = -1;
      starts.forEach((s, i) => { if (p >= s + 0.08) answered = i; });
      toasts.forEach((t, i) => {
        const k = answered - i;
        t.classList.toggle('show', i <= answered);
        t.classList.toggle('gone', !on || k > 1);
        t.style.setProperty('--k', String(Math.max(0, k)));
      });
    };
  }

  /* Card spotlight follows the pointer */
  $$('.card').forEach((card) => {
    card.addEventListener('pointermove', (e) => {
      const r = card.getBoundingClientRect();
      card.style.setProperty('--mx', `${e.clientX - r.left}px`);
      card.style.setProperty('--my', `${e.clientY - r.top}px`);
    });
  });

  /* DMG drag: distance from the app icon to the Applications folder */
  const dmg = $('.dmg');
  if (dmg) {
    const measure = () => {
      const [a, b] = $$('.dmg-item', dmg);
      dmg.style.setProperty('--dx', `${b.offsetLeft - a.offsetLeft}px`);
      const img = $('.dragger', dmg);
      img.style.left = `${a.offsetLeft + (a.offsetWidth - img.offsetWidth) / 2}px`;
      img.style.top = `${a.offsetTop}px`;
    };
    measure();
    addEventListener('resize', measure);
  }

  onScroll();
})();
