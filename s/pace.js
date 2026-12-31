/* 2. Pace. A limit from start to reset. The same accounts and figures as in the panel above.
   By itself, once: he lands on the end of the forecast, sees the gap, and hops it full. By hand: drag the dot, tap him, the arrow keys, three accounts. Full at the reset is good news. */
import { Mah, Spring, toy, el, clamp, mix, n, quiet, sharp, colour, themed } from '../kit/mah.js';
import enter from '../kit/enter.js';
import { ACCOUNTS, NOW, LENGTH, when, forecast } from './panel-view.js';
const HOUR = 36e5, PTS = 90;
const PAST = { own: [64, 58, 81, 47, 72, 66, 90, 74], work: [96, 100, 88, 100, 93, 100, 100, 97], codex: [71, 86, 100, 64, 92, 79, 95, 100] }; // used at each past reset

export default section => {
  const $ = s => section.querySelector(s), stage = $('#pace-stage'), canvas = stage.querySelector('canvas'), svg = $('#pace-him'), dot = $('#pace-dot'), answer = $('#pace-answer'), chips = [...section.querySelectorAll('.pace-all button')], weeks = $('#pace-weeks');
  svg.replaceChildren(); const gap = el('path', { class: 'pace-hook' }, svg), gapText = el('text', { class: 'pace-gap', 'text-anchor': 'end' }, svg), from = el('text', { class: 'dim', y: 0 }, svg), to = el('text', { class: 'dim', 'text-anchor': 'end' }, svg), now = el('text', { 'text-anchor': 'end' }, svg), all = el('text', { class: 'dim' }, svg); all.textContent = '100%'; const mah = new Mah(svg, .6, 44);
  let c, W = 0, H = 0, G = 0, slim = false, s = .6, X1 = 0, top = 0, a, f, end = new Spring(.57, .45, .62), used = new Spring(.41, .5, .9), x0 = new Spring(.72, .5, .9), pal = {}, live = false, held = null, said = '', story = false, age = 0, busy = false, seen = false; const y = new Float32Array(PTS), v = new Float32Array(PTS), drops = [];
  const at = p => p * X1, up = q => mix(H, top, q);
  const shape = (p, k = f.shape) => { const i = clamp(p) * (k.length - 1), j = Math.min(k.length - 2, Math.floor(i)), t = i - j, u = t * t * (3 - 2 * t); return mix(k[j], k[j + 1], mix(t, u, .55)); };
  // where the water stands at p of the week. End over 1: it is full before the reset.
  const level = p => p <= x0.v ? used.v * shape(p / x0.v) : Math.min(1, used.v + (end.v - used.v) * (p - x0.v) / (1 - x0.v));
  const stop = () => end.v <= 1 ? 1 : x0.v + (1 - used.v) / (end.v - used.v) * (1 - x0.v);
  const wave = x => { const i = clamp(x / W) * (PTS - 1), j = Math.min(PTS - 2, Math.floor(i)); return mix(y[j], y[j + 1], i - j); }, hit = (x, k) => { if (quiet.matches) return; const m = x / W * (PTS - 1); for (let i = 0; i < PTS; i++) { const d = Math.abs(i - m); v[i] += k * (Math.exp(-d * d / 14) - .42 * Math.exp(-(d - 7) * (d - 7) / 12)); } };
  const spot = () => { const p = stop(); return { x: at(p), y: up(level(p)) - 12 }; }; // he stands on the ring at the end of the line

  const tell = () => { const e = end.to, lost = Math.round((1 - Math.min(1, e)) * 100), out = NOW + (1 - f.used) / Math.max(1e-6, e - f.used) * f.left * HOUR, w = e > 1.02 && f.reset - out > 36e5 * 2 ? `Runs out around ${when(Math.round(out / 6e4) * 6e4)}` : lost < 3 ? 'On track' : `About ${lost}% unused by ${when(f.reset)}`; const row = chips.find(b => b.dataset.id == a.id); row.style.setProperty('--u1', Math.round(Math.min(1, e) * 100) + '%'); if (w == said) return; said = w; answer.textContent = w; row.querySelector('.pace-says').textContent = w; dot.setAttribute('aria-valuenow', Math.round(e * 100)); dot.setAttribute('aria-valuetext', w); };
  const set = (e, calm) => { end.go(clamp(e, f.used + .005, 1.6), calm ? .5 : .32, calm ? .8 : .58); tell(); };
  function pick(id, first) {
    a = ACCOUNTS.find(q => q.id == id); f = forecast(a); chips.forEach(b => b.setAttribute('aria-pressed', b.dataset.id == id)); const e = f.used / f.x; section.dataset.c = id; paint(); if (first) { x0.set(f.x); used.set(f.used); end.set(e); } else { x0.go(f.x); used.go(f.used); }
    set(e, true); const d = t => new Date(t).toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' }).replace(',', ''); from.textContent = d(f.begin); to.textContent = `${d(f.reset)} ${when(f.reset).split(' ').at(-1)}`; now.textContent = Math.round(f.used * 100) + '%';
    const past = PAST[id]; weeks.replaceChildren(); past.forEach((q, i) => { const x = i * 21.4, h = q / 100 * 54; el('rect', { x: n(x), y: 1, width: 16, height: 54, rx: 3, style: 'fill:var(--fg);opacity:.13' }, weeks); el('rect', { x: n(x), y: n(55 - h), width: 16, height: n(h), rx: 3, style: `fill:${pal.c}` }, weeks); }); $('#pace-lost').textContent = `${Math.round(past.reduce((t, q) => t + 100 - q, 0) / past.length)}% unused per week on average`; now.style.display = '';
  }
  const paint = () => { const k = { own: '--own', work: '--work', codex: '--deep' }[a?.id || 'own']; pal = { c: colour(section, k), fg: colour(section, '--fg') }; };

  /* ---- he hops more work into it */
  const pump = (times, k, done) => { if (!times) return done?.(); const q = spot(); mah.hop(() => spot().x, () => spot().y, { h: 74 * s, wait: 130, eyes: false, land: () => { hit(mah.x, 620); set(end.to + k); splashes(mah.x, spot().y); mah.cue(170, () => pump(times - 1, k, done)); } }); mah.look(3, 12); void q; };
  const splashes = (x, yy) => { if (!quiet.matches) for (let i = 0; i < 12; i++) { const t = i / 11 * 2 - 1; drops.push({ x: x + t * 50 * s, y: yy - 4, vx: t * 260, vy: -(260 + 260 * ((i * 7) % 5) / 5), r: 3 + (i * 5) % 7 }); } };
  const glad = () => { mah.look(0, 0); if (Math.abs(end.to - 1) < .03) mah.joy(2, 40); };
  function begin() { if (story) return; story = true; busy = true; mah.look(4, -13); mah.cue(500, () => mah.look(-12, 2)); mah.cue(2600, () => { const e = end.to, k = (1 - e) / 3; pump(3, k, () => { set(1); mah.cue(260, glad); mah.cue(2300, () => { mah.look(0, 13); set(e, true); hit(spot().x, -260); mah.cue(900, () => { mah.look(-14, 2); busy = false; }); }); }); }); }
  svg.addEventListener('click', e => { if (!e.target.closest('.mah') || busy) return; const k = end.to >= 1.3 ? null : .12; busy = true; if (k == null) { set(f.used / f.x, true); busy = false; return; } if (quiet.matches) { set(end.to + k); busy = false; return; } pump(1, k, () => { busy = false; if (Math.abs(end.to - 1) < .07) { set(1); mah.cue(200, glad); } }); });

  chips.forEach(b => b.addEventListener('click', () => { story = true; mah.drop(); mah.air = null; busy = false; pick(b.dataset.id); hit(X1 * .6, 260); mah.look(-14, -2); mah.cue(500, () => mah.look(0, 0)); }));
  dot.addEventListener('pointerdown', e => { if (e.button) return; dot.setPointerCapture(e.pointerId); story = true; mah.drop(); mah.air = null; busy = false; held = { y: e.clientY, e: Math.min(end.to, 1.6) }; });
  dot.addEventListener('pointermove', e => { if (!held) return; let q = held.e + (held.y - e.clientY) / (H - top); if (Math.abs(q - 1) < .025) q = 1; const was = end.to; set(q); hit(spot().x, (was - end.to) * 900); mah.look(0, was < end.to ? -10 : 10); });
  const drop = () => { if (held) { held = null; hit(spot().x, 240); mah.landed(.6, 0); glad(); } }; dot.addEventListener('pointerup', drop); dot.addEventListener('pointercancel', drop);
  dot.addEventListener('keydown', e => { const d = { ArrowUp: .01, ArrowRight: .01, ArrowDown: -.01, ArrowLeft: -.01, PageUp: .1, PageDown: -.1 }[e.key], q = e.key == 'Home' ? f.used : e.key == 'End' ? 1 : d ? end.to + d : null; if (q == null) return; e.preventDefault(); story = true; if (busy) { mah.drop(); mah.air = null; busy = false; } set(q); hit(spot().x, 60); });

  themed(() => { paint(); if (a) pick(a.id); }); pick('own', true); section.addEventListener('ground', () => { paint(); });
  toy(stage, {
    size(w, h) { if (w == W && h == H) return; W = w; G = h; H = h - 44; c = sharp(canvas, w, h); slim = w < 760; s = slim ? .4 : clamp(h / 900, .5, .78); X1 = w - Math.max(slim ? 62 : 90, 112 * s); top = slim ? $('.pace-past').getBoundingClientRect().bottom - stage.getBoundingClientRect().top + 4 : clamp(200 * s + 20, 110, h * .36); svg.setAttribute('viewBox', `0 0 ${w} ${h}`); mah.s = s; for (const t of [from, to]) t.setAttribute('y', h - 17); from.setAttribute('x', slim ? 16 : getComputedStyle($('.pace-now')).left.replace('px', '')); to.setAttribute('x', X1); all.setAttribute('x', slim ? 16 : w * .6); all.setAttribute('y', slim ? top + 20 : top - 10); if (!live) { const q = spot(); mah.x = q.x; mah.y = q.y; } },
    step(dt) {
      age += dt; end.step(dt); used.step(dt); x0.step(dt); if (!quiet.matches) { for (let i = 0; i < PTS; i++) { const l = y[Math.max(0, i - 1)], r = y[Math.min(PTS - 1, i + 1)]; v[i] += ((l + r - 2 * y[i]) * 900 - y[i] * 26 - v[i] * 2.4) * dt; } for (let i = 0; i < PTS; i++) y[i] = clamp(y[i] + v[i] * dt, -46, 46); for (const d of drops) { d.vy += 1500 * dt; d.x += d.vx * dt; d.y += d.vy * dt; } for (let i = drops.length; i--;) if (drops[i].y > up(level(clamp(drops[i].x / X1)))) drops.splice(i, 1); }
      const q = spot(); if (!mah.air) { mah.x = q.x; mah.y = q.y + wave(q.x) * .8; } mah.step(dt);
    },
    draw() {
      if (!c) return; c.clearRect(0, 0, W, G); const p0 = x0.v, xn = at(p0), e = stop(), amp = p => clamp((H - up(level(p))) / 60), Y = x => { const p = clamp(x / X1); return up(level(p)) + (wave(x) + (quiet.matches ? 0 : Math.sin(x / 90 + age * 1.6) * 2.2 + Math.sin(x / 37 - age * 1.1) * 1.1)) * amp(p); };
      c.strokeStyle = pal.fg; c.globalAlpha = .16; c.lineWidth = 1.5; c.beginPath(); for (const q of [top, (top + H) / 2]) { c.moveTo(slim || q > top ? 0 : W * .6, q); c.lineTo(X1, q); } c.stroke(); c.globalAlpha = .5; c.setLineDash([2, 6]); c.beginPath(); c.moveTo(X1, top); c.lineTo(X1, H); c.stroke(); c.setLineDash([]);
      const area = (a, b) => { c.beginPath(); c.moveTo(a, H); for (let x = a; x < b; x += 6) c.lineTo(x, Y(x)); c.lineTo(b, Y(b)); c.lineTo(b, H); c.closePath(); c.fill(); };
      c.fillStyle = pal.c; c.globalAlpha = .42; area(xn, X1); c.globalAlpha = 1; area(0, xn);
      const x9 = at(e); for (let x = xn + 20; x < x9 - 12; x += 17) { c.beginPath(); c.arc(x, Y(x), 3.6, 0, 7); c.fill(); } for (const d of drops) { c.beginPath(); c.arc(d.x, d.y, d.r, 0, 7); c.fill(); }
      const ring = (x, yy, r, full) => { c.beginPath(); c.arc(x, yy, r, 0, 7); c.fillStyle = full ? pal.c : '#fff'; c.fill(); c.lineWidth = 4; c.strokeStyle = full ? '#fff' : pal.c; c.stroke(); }; ring(xn, Y(xn), 11, true); const q = spot(); ring(q.x, q.y + 12 + wave(q.x) * .8, 10);
      dot.style.transform = `translate(${n(q.x)}px, ${n(q.y + 12)}px)`; now.setAttribute('x', n(xn - 18)); now.setAttribute('y', n(Y(xn) - 16));
      const lost = 1 - Math.min(1, end.v), roomy = (H - top) * lost, show = lost > .1; gap.style.display = gapText.style.display = show ? '' : 'none'; if (show) { const gx = X1 - 104 * s - 14, y1 = q.y - 4; gap.setAttribute('d', `M${n(gx - 9)} ${n(top + 1)}H${n(gx)}V${n(y1)}H${n(gx - 9)}`); gapText.textContent = Math.round(lost * 100) + '%'; gapText.setAttribute('x', n(gx - 22)); gapText.setAttribute('y', n(top + roomy / 2)); gapText.setAttribute('dy', '.34em'); gapText.style.opacity = clamp((roomy - 60) / 40); }
      mah.draw();
    }
  });
  live = true; const start = () => { hit(mah.x, 700); splashes(mah.x, spot().y); begin(); };
  if (!quiet.matches) { mah.g.style.visibility = 'hidden'; enter(section, { way: 'drop', place: () => { const q = spot(), b = stage.offsetTop; return { x: q.x + stage.offsetLeft, y: q.y + b, s }; }, done(him) { mah.g.style.visibility = ''; mah.take(him); const q = spot(); mah.x = q.x; mah.y = q.y; mah.s = s; mah.landed(1.1, 0); start(); } }); } void seen;
};
