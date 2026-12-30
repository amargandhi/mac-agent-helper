/* MAH, the clock and the small tools. The drawing and the numbers come from the set-up films.
 At rest he is exactly the icon. Squash and tilt only while he moves. How to use each part: DESIGN.md, "The kit". */
const NS = 'http://www.w3.org/2000/svg';
const LID = 'M13.85 2.75C14.73 3.07 15.43 3.77 15.75 4.65C16 5.45 16 6.2 16 7.7L16 8.98C16 10 16 10.5 15.83 11.05C15.61 11.64 15.14 12.11 14.55 12.33C14 12.5 13.5 12.5 12.48 12.5L5.52 12.5C4.5 12.5 4 12.5 3.45 12.33C2.86 12.11 2.39 11.64 2.17 11.05C2 10.5 2 10 2 8.98L2 7.7C2 6.2 2 5.45 2.25 4.65C2.57 3.77 3.27 3.07 4.15 2.75C4.95 2.5 5.7 2.5 7.2 2.5L10.8 2.5C12.3 2.5 13.05 2.5 13.85 2.75Z';
const quiet = matchMedia('(prefers-reduced-motion: reduce)');
const test = new URLSearchParams(location.search).has('test');
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const mix = (a, b, p) => a + (b - a) * p;
const n = v => Math.round(v * 100) / 100;
const RAD = Math.PI / 180;
const el = (tag, at = {}, parent) => {
  const e = document.createElementNS(NS, tag);
  for (const k in at) e.setAttribute(k, at[k]);
  if (parent) parent.appendChild(e);
  return e;
};
// One seed for everything that looks like chance, so every visit is as good as the one we checked.
const chance = seed => () => {
  seed = seed + 0x6D2B79F5 | 0;
  let t = Math.imul(seed ^ seed >>> 15, 1 | seed);
  t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
  return ((t ^ t >>> 14) >>> 0) / 4294967296;
};

/* A value on a spring. A new target keeps the speed it already has. */
class Spring {
  constructor(v = 0, resp = .3, damp = 1) { this.v = this.to = v; this.speed = 0; this.resp = resp; this.damp = damp; }
  go(to, resp, damp) { this.to = to; if (resp) this.resp = resp; if (damp) this.damp = damp; return this; }
  set(v) { this.v = this.to = v; this.speed = 0; return this; }
  step(dt) {
    if (quiet.matches) { this.v = this.to; this.speed = 0; return this.v; }
    const w = 2 * Math.PI / this.resp;
    this.speed += (w * w * (this.to - this.v) - 2 * this.damp * w * this.speed) * dt;
    this.v += this.speed * dt;
    return this.v;
  }
}

const fall = h => Math.sqrt(8 * h / 3200); // seconds for a jump of h, one pull everywhere

class Mah {
  constructor(parent, scale = 1, seed = 7) {
    this.g = el('g', { class: 'mah', 'aria-hidden': 'true' }, parent); this.g.mah = this; this.oy = 0; this.trip = null;
    this.lineG = el('g', {}, this.g);
    el('rect', { x: -96, y: -9, width: 192, height: 18, rx: 9, class: 'mah-ink' }, this.lineG);
    this.hold = el('g', {}, this.g);
    this.lidG = el('g', {}, this.g);
    el('path', { d: LID, transform: 'translate(-108 -150) scale(12)', class: 'mah-ink' }, this.lidG);
    this.eyes = [-33, 33].map(() => el('rect', { width: 18, class: 'mah-eye' }, this.lidG));
    this.s = scale; this.x = 0; this.y = 0; this.vx = 0; this.vy = 0; this.t = 0; this.cues = []; this.air = null;
    this.gap = new Spring(0, .3, .6); this.rot = new Spring(0, .34, .75); this.sy = new Spring(1, .32, .55);
    this.lrot = new Spring(0, .26, .75); this.dx = new Spring(0, .3); this.gx = new Spring(0, .14); this.gy = new Spring(0, .14);
    this.open = new Spring(1, .12); this.wide = new Spring(1, .2);
    this.springs = [this.gap, this.rot, this.sy, this.lrot, this.dx, this.gx, this.gy, this.open, this.wide];
    this.random = chance(seed); this.nextBlink = 1.6; this.asleep = false;
  }
  cue(ms, fn) { this.cues.push([this.t + ms / 1000, fn]); this.cues.sort((a, b) => a[0] - b[0]); }
  drop() { this.cues = []; }
  // Goes on exactly where another one stops: same place, same speed, same look.
  take(o) { for (const k of ['x', 'y', 's', 'vx', 'vy']) this[k] = o[k]; this.springs.forEach((s, i) => { const q = o.springs[i]; s.v = q.v; s.speed = q.speed; s.go(q.to, q.resp, q.damp); }); this.nextBlink = this.t + 1.4; }
  look(x, y, resp = .14) { this.gx.go(clamp(x, -16, 16), resp); this.gy.go(clamp(y, -14, 14), resp); }
  lookAt(px, py) {
    const dx = (px - this.x) / this.s, dy = (py - (this.y - 90 * this.s)) / this.s, d = Math.hypot(dx, dy) || 1, k = Math.min(1, d / 160);
    this.look(dx / d * 16 * k, dy / d * 13 * k);
  }
  blink() { if (this.asleep) return; this.open.go(.05, .1); this.cue(115, () => !this.asleep && this.open.go(1, .13)); }
  /* There is only one of him. When he turns up in the next section he goes over the lower edge of this one (d px under his line, the section cuts him off there),
     and when you come back he hops in again. His section goes on as if he stood there: only the drawing moves. kit/enter.js calls it. */
  leave(d) { if (quiet.matches) { this.gone(true); return; } this.trip = { d, y: this.oy, v: 0, t: -.11, out: true }; this.look(0, 14, .08); this.sy.go(.78, .14, .9); this.gap.go(-14, .13, .9); }
  back(d, land) { this.gone(false); if (quiet.matches) return; this.oy = d; this.trip = { d, y: d, v: d < 0 ? 0 : -Math.sqrt(6400 * (d + 44 * this.s)), t: 0, land }; this.look(0, d < 0 ? 13 : -6, .1); } // d < 0: he drops in from above
  gone(on) { this.g.style.display = on ? 'none' : ''; this.oy = 0; this.trip = null; }
  sleep(on) { this.asleep = on; this.open.go(on ? .06 : 1, on ? .3 : .12); }
  /* One hop. A thought, a crouch, the head leads, the line follows, the line lands first. */
  hop(x1, y1, o = {}) {
    const up = o.h ?? 60 * this.s, k = clamp(up / (70 * this.s), .45, 1.35), dir = Math.sign(x1 - this.x) || 0;
    if (quiet.matches) { this.x = x1; this.y = y1; o.land && o.land(); return; }
    const wait = o.wait ?? 190;
    if (o.eyes !== false && dir) this.look(16 * dir, 2);
    this.cue(wait * .3, () => { this.sy.go(1 - .14 * k, .24, .9); this.gap.go(-13, .24, .9); this.rot.go(-6 * dir * k, .26); });
    this.cue(wait, () => {
      const T = o.T ?? fall(up);
      this.air = { x0: this.x, y0: this.y, x1, y1, h: up, T, t: 0, land: o.land };
      this.sy.go(1 + .11 * k, .18, .8); this.gap.go(o.open ?? 18 * k, .2, .8); this.rot.go(9 * dir * k, .26); this.lrot.go(-8 * dir * k, .22);
      this.cue(T * 520, () => { this.sy.go(1, .3); if (!o.open) this.gap.go(4, .34); this.rot.go(-2 * dir, .32); this.lrot.go(5 * dir * k, .24); });
      this.cue(T * 1000 - 40, () => this.lrot.go(0, .13));
    });
  }
  landed(k, dir) {
    this.sy.go(1 - .16 * k, .13, .9); if (!this.busyMouth) this.gap.go(-14 * Math.min(1, k), .12, .9); this.rot.go(5 * dir * k, .16);
    this.cue(95, () => { this.sy.go(1, .36, .5); if (!this.busyMouth) this.gap.go(0, .34, .5); });
    this.cue(140, () => { this.rot.go(0, .42, .6); this.lrot.go(0, .3); });
  }
  joy(times = 3, up = 56) { // small, quick, one after the other, eyes shut at the top
    const go = i => { if (i >= times) return; this.hop(this.x, this.y, { h: up * this.s, wait: 90, eyes: false, land: () => go(i + 1) });
      this.cue(110, () => { this.rot.go(i % 2 ? -11 : 11, .2); this.open.go(.06, .1); }); this.cue(300, () => this.open.go(1, .14)); };
    go(0);
  }
  /* Standing on ground that moves: hills throw him up, a drop lets him fall. */
  ride(dt, ground, vx = 0, slope = 0, hit) {
    if (quiet.matches) { this.y = ground; this.lrot.go(0); this.rot.go(0); this.lastG = ground; return; }
    const vg = clamp((ground - (this.lastG ?? ground)) / dt, -760, 4000); this.lastG = ground;
    this.vy += 3200 * dt; this.y += this.vy * dt;
    if (this.y >= ground - .01) {
      const bang = this.vy - Math.min(vg, 2000); this.y = ground; this.vy = Math.min(this.vy, vg);
      if (this.flying > .05 && bang > 90) {
        const k = clamp(bang / 900, .1, 1); this.sy.speed -= 5.2 * k; this.gap.speed -= 330 * k; hit && hit(k);
      }
      this.flying = 0; this.sy.go(1, .32, .5); this.gap.go(0, .32, .5);
      this.lrot.go(clamp(slope, -16, 16), .16, .8); this.rot.go(clamp(slope * .55 + vx * .011, -15, 15), .3, .7);
    } else {
      this.flying = (this.flying || 0) + dt;
      if (this.flying > .05) { this.gap.go(clamp(this.vy * -.02 + 8, 2, 24), .2, .7); this.sy.go(1.05, .2); this.lrot.go(clamp(-vx * .01, -9, 9), .24); this.rot.go(clamp(vx * .016, -14, 14), .26); }
    }
  }
  step(dt) {
    this.t += dt;
    while (this.cues.length && this.cues[0][0] <= this.t) this.cues.shift()[1]();
    const a = this.air;
    if (a) {
      a.t += dt; const p = clamp(a.t / a.T), lx = this.x;
      const tx = typeof a.x1 == 'function' ? a.x1() : a.x1, ty = typeof a.y1 == 'function' ? a.y1() : a.y1;
      this.x = mix(a.x0, tx, p); this.y = mix(a.y0, ty, p) - 4 * a.h * p * (1 - p); this.vx = (this.x - lx) / dt;
      if (p >= 1) { this.air = null; this.vx = 0; this.landed(clamp(a.h / (70 * this.s), .45, 1.4), Math.sign(tx - a.x0)); a.land && a.land(); }
    }
    if (!this.asleep && !quiet.matches && this.t > this.nextBlink) { this.blink(); this.nextBlink = this.t + 1.8 + this.random() * 3.2; }
    const q = this.trip; if (q && (q.t += dt) > 0) {
      if (q.out && !q.v) { q.v = -Math.sqrt(6400 * 30 * this.s); this.sy.go(1.12, .13, .8); this.gap.go(16, .16, .8); }
      q.v += (q.out ? 4800 : 3200) * dt; q.y += q.v * dt; this.oy = q.y; if (q.out) { if (q.y > q.d) this.gone(true); } else if (q.v > 0 && q.y >= 0) { this.oy = 0; this.trip = null; this.landed(.9, 0); this.sy.speed -= 3; this.look(0, 0); q.land?.(); }
    }
    for (const s of this.springs) s.step(dt);
  }
  draw() {
    const s = this.s, sy = clamp(this.sy.v, .7, 1.25), sx = 1 / Math.sqrt(sy), rot = this.rot.v, lrot = this.lrot.v;
    const lean = Math.abs(Math.sin((rot - lrot) * RAD)), gap = Math.max(this.gap.v, -14 + 84 * lean);
    const lift = 96 * Math.abs(Math.sin(lrot * RAD)) * (this.flat ? 0 : 1);
    this.g.setAttribute('transform', `translate(${n(this.x)} ${n(this.y + this.oy)}) scale(${n(s)})`);
    this.lineG.setAttribute('transform', `translate(0 ${n(-9 - lift)}) rotate(${n(lrot)})`);
    this.lidG.setAttribute('transform', `translate(${n(this.dx.v + (27 + gap) * Math.sin(lrot * RAD) * .85)} ${n(-36 - gap - lift)}) rotate(${n(rot)}) scale(${sx.toFixed(4)} ${sy.toFixed(4)})`);
    const h = Math.max(5.4, 36 * clamp(this.open.v, 0, 1.2) * this.wide.v), w = 18;
    this.eyes.forEach((e, i) => {
      e.setAttribute('x', n((i ? 33 : -33) - w / 2 + this.gx.v)); e.setAttribute('y', n(-60 - h / 2 + this.gy.v));
      e.setAttribute('height', n(h)); e.setAttribute('rx', n(Math.min(w, h) / 2));
    });
    this.gapNow = gap; this.liftNow = lift;
  }
}

/* One clock. A toy only runs while it can be seen. */
const toys = [];
const toy = (node, t) => {
  t.on = false; t.age = 0; t.node = node; toys.push(t);
  const size = () => { const r = node.getBoundingClientRect(); if (r.width) { t.size(r.width, r.height); t.draw && t.draw(); } };
  const ro = new ResizeObserver(size); ro.observe(node); size();
  const io = new IntersectionObserver(e => { const seen = e.at(-1); t.on = seen.isIntersecting; if (t.on) wake(); if (seen.intersectionRatio > .35 && !t.met) { t.met = true; t.meet && t.meet(); } }, { threshold: [0, .36] }); io.observe(node);
  t.end = () => { ro.disconnect(); io.disconnect(); t.on = false; const i = toys.indexOf(t); if (i > -1) toys.splice(i, 1); };
  return t;
};
const DT = 1 / 120; let left = 0;
const step = s => {
  left = Math.min(left + s, .1);
  while (left >= DT) { for (const t of [...toys]) if (t.on) { t.age += DT; t.step(DT); } left -= DT; }
  for (const t of [...toys]) if (t.on) t.draw();
};
if (test) window.__step = ms => { for (let i = 0; i < ms; i += 1000 / 60) step(1 / 60); };
let last = 0, going = false; const tick = now => { if (!toys.some(t => t.on)) { going = false; return; } step(Math.min(.05, (now - last) / 1000)); last = now; requestAnimationFrame(tick); };
const wake = () => { if (going || test) return; going = true; last = performance.now(); requestAnimationFrame(tick); };

// A canvas that stays sharp.
const sharp = (canvas, w, h) => { const d = Math.min(2, devicePixelRatio || 1); canvas.width = Math.round(w * d); canvas.height = Math.round(h * d); const c = canvas.getContext('2d'); c.setTransform(d, 0, 0, d, 0, 0); return c; };
const css = (node, name) => getComputedStyle(node).getPropertyValue(name).trim();
// light-dark() has to be worked out before a canvas can use it.
const colour = (node, name) => { const p = document.createElement('i'); p.style.cssText = `position:absolute;color:var(${name})`; node.appendChild(p); const v = getComputedStyle(p).color; p.remove(); return v; };
const themed = fn => { fn(); matchMedia('(prefers-color-scheme: dark)').addEventListener('change', fn); };

// The ground spreads out from (x, y) inside the section. Until then the section wears the colours of the one before it (page.js), so its words can always be read.
// He causes it: kit/enter.js brings him in and calls this at his landing. at = true: no film, at once.
const EASE = 'cubic-bezier(.25,.7,.25,1)';
try { CSS.registerProperty({ name: '--reach', syntax: '<length>', inherits: false, initialValue: '0px' }); } catch { /* older browsers: the words change colour at once */ }
export const splash = (section, x, y, at) => {
  if (!section.classList.contains('dry')) return; const g = section.querySelector(':scope > .ground'), b = section.getBoundingClientRect(), was = getComputedStyle(section).backgroundColor, fg = getComputedStyle(section).color;
  x ??= b.width / 2; y ??= b.height * .8; const far = Math.hypot(Math.max(x, b.width - x), Math.max(y, b.height - y)) + 20, film = !at && !quiet.matches && g.animate;
  // every line of text turns exactly where the edge of the new ground crosses it
  const lines = film && window.CSS?.registerProperty ? [...section.querySelectorAll('h2, h3, p:not(.sr)')].filter(e => !e.closest('[aria-hidden]') && e.offsetWidth && getComputedStyle(e).visibility == 'visible' && /^rgba\(.*, 0\)$/.test(getComputedStyle(e).backgroundColor)).map(e => ({ e, r: e.getBoundingClientRect(), c: getComputedStyle(e).color })) : [];
  section.dataset.ground = g.dataset.ground; section.classList.remove('dry'); section.dispatchEvent(new Event('ground'));
  if (!film) { g.remove(); return; }
  section.classList.add('wet'); section.style.background = was; const how = { duration: 850, easing: EASE, fill: 'both' };
  g.animate([{ clipPath: `circle(0px at ${x}px ${y}px)` }, { clipPath: `circle(${far}px at ${x}px ${y}px)` }], how);
  for (const q of lines) { q.to = getComputedStyle(q.e).color; q.own = q.e.getAttribute('style'); }
  for (const { e, r, c, to } of lines) {
    const at = `circle at ${n(x - r.left + b.left)}px ${n(y - r.top + b.top)}px`; Object.assign(e.style, { backgroundImage: `radial-gradient(${at}, ${to} calc(var(--reach) - 1px), ${c} var(--reach))`, webkitBackgroundClip: 'text', backgroundClip: 'text', color: 'transparent', paddingBottom: '.2em', marginBottom: '-.2em' });
    e.animate([{ '--reach': '0px' }, { '--reach': far + 'px' }], how);
  }
  setTimeout(() => { section.style.background = ''; g.remove(); section.classList.remove('wet'); for (const { e, own } of lines) { e.getAnimations().forEach(a => a.effect?.getKeyframes?.().some(k => '--reach' in k) && a.cancel()); own == null ? e.removeAttribute('style') : e.setAttribute('style', own); } }, 870);
};
// A standing MAH in an <svg> of its own, whose eyes follow the pointer. For the small places: the mark, the end.
let px = innerWidth / 2, py = 0, moved = false; addEventListener('pointermove', e => { px = e.clientX; py = e.clientY; moved = true; }, { passive: true });
export const stand = (svg, seed = 5, meet) => {
  svg.replaceChildren(); const m = new Mah(svg, 1, seed); m.x = 108; m.y = 216;
  toy(svg, { size() {}, step(dt) { if (!quiet.matches && moved && !m.busy) { const b = svg.getBoundingClientRect(); m.lookAt(108 + (px - b.left - b.width / 2) / b.width * 216, 126 + (py - b.top - b.height / 2) / b.height * 216); } m.step(dt); }, draw() { m.draw(); }, meet() { meet?.(m); } });
  return m;
};
export { Mah, Spring, toy, el, clamp, mix, n, quiet, test, chance, sharp, css, colour, themed, fall, RAD, NS, LID };
