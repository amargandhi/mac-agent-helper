/* The app's usage page, drawn live. He rides the front of the growing lines and the figure counts with him.
   Touch the graph and he goes there, tap a name and he jumps onto its line, tap him and he hops.
   Every figure is added up from the chats in kit/year.js; the week's providers are the ones of the app's own page. */
import { Mah, Spring, toy, el, clamp, mix, n, quiet, chance, RAD } from '../kit/mah.js';
import year from '../kit/year.js';
import { t as word, root, count } from '../kit/words.js';

const MONTHS = year.months, FIRST = year.days[year.MODEL].date, P = 265; // 265 points: 264 can be cut in 6 and in 11
const total = v => v.reduce((a, b) => a + b, 0);

/* --- the numbers: SPANS.week and SPANS.year, each cut in six ways: { rows: [{name, c, icon, v[], rate}] } --- */
const data = words => {
  const RATE = { claude: 123 / 166, codex: 27 / 53, antigravity: 1.8 / 6 }, r = chance(97), T = year.week.tokens;
  const chats = year.all.map(c => {
    const e = r(), m = r(), t = r(), f = r(), claude = c.a == 'claude';
    return { d: c.d, tokens: c.tokens, provider: c.a, project: c.p.name, mac: words.macs[c.p.c == 'renders' ? e < .8 ? 1 : 0 : e < .56 ? 0 : e < .72 ? 1 : 2],
      model: claude ? m < .24 ? 'Sonnet 5' : c.d >= year.MODEL ? 'Opus 5.5' : 'Opus 5' : c.a == 'codex' ? 'GPT-6.3 Astra' : 'Gemini 3.5 Pro', account: claude ? t < .58 ? 'Work' : 'Personal' : c.a,
      effort: words.efforts[f < (claude && c.d >= year.MODEL ? .68 : .34) ? 0 : f < .84 ? 1 : 2] }; // since Opus 5.5 most of its chats run at high effort: that is what the review before this section found
  });
  const WEEK = { claude: [38, 22, 25, 1.5, 32, 13.5, 34], codex: [19, 5.8, 3, .7, 17, 5.3, 2.2], antigravity: [0, 3, 0, 0, 0, 3, 0] };
  const p = (id, name) => ({ id, name, c: id, icon: id }), all = [p('claude', 'Claude'), p('codex', 'Codex'), p('antigravity', 'Antigravity')];
  const CUTS = {
    provider: all,
    project: ['Website', 'Recipes', 'Weather', 'Renders'].map(id => ({ id, name: word(id), c: id.toLowerCase() })),
    model: [['Opus 5.5', 'claude', 'claude'], ['GPT-6.3 Astra', 'codex', 'codex'], ['Sonnet 5', 'peach', 'claude'], ['Gemini 3.5 Pro', 'antigravity', 'antigravity'], ['Opus 5', 'rust', 'claude']].map(([id, c, icon]) => ({ id, name: id, c, icon, first: id == 'Opus 5.5' })),
    mac: words.macs.map((id, i) => ({ id, name: id, c: ['usage-1', 'usage-2', 'usage-3'][i] })),
    effort: words.efforts.map((id, i) => ({ id, name: id, c: ['usage-1', 'usage-2', 'usage-3'][i] })),
    account: [['Work', 'claude', 'claude'], ['codex', 'codex', 'codex'], ['Personal', 'peach', 'claude'], ['antigravity', 'antigravity', 'antigravity']].map(([id, c, icon]) => ({ id, name: { codex: 'Codex', antigravity: 'Antigravity' }[id] || word(id), c, icon }))
  };
  const build = (N, at, day) => {
    const list = chats.filter(c => at(c) >= 0), sum = Array(N).fill(0), count = Array(N).fill(0); for (const c of list) count[at(c)]++;
    const cuts = {};
    for (const cut in CUTS) cuts[cut] = CUTS[cut].map(row => {
      const v = Array(N).fill(0); let cost = 0;
      for (const c of list) if (c[cut] == row.id) { v[at(c)] += c.tokens; cost += c.tokens * RATE[c.provider]; }
      return { ...row, v, rate: cost / (total(v) || 1) };
    });
    if (day) { // the week is the week of the app's own page: the providers are given, models and accounts are parts of them
      cuts.provider.forEach(row => { row.v = WEEK[row.id]; row.rate = RATE[row.id]; });
      for (const cut of ['model', 'account']) for (const id in WEEK) { const rows = cuts[cut].filter(q => q.icon == id && total(q.v)), k = rows.map(q => total(q.v)), all = total(k); rows.forEach((q, i) => { q.v = WEEK[id].map((t, d) => t * k[i] / all); }); if (rows.length == 2) { const [a, b] = rows, w = [.1, -.16, .05, .2, -.12, -.2, .1], fix = total(w.map((q, d) => q * WEEK[id][d])) / total(WEEK[id]); w.forEach((q, d) => { const m = (q - fix) * WEEK[id][d]; a.v[d] += m; b.v[d] -= m; }); } }
    }
    for (let d = 0; d < N; d++) sum[d] = total(cuts.provider.map(q => q.v[d]));
    for (const cut in cuts) cuts[cut] = cuts[cut].map((row, i) => ({ ...row, i })).filter(q => total(q.v) > 0);
    return { N, cuts, sum, count };
  };
  return {
    week: { ...build(7, c => c.d - 355, true), name: d => year.week.dates[d], range: d => word('22 – {date}', { date: year.week.dates[d] }), ticks: [0, 3, 6], tick: d => year.week.dates[d] },
    year: { ...build(12, c => year.month(c.d)), name: d => MONTHS[d], range: d => d ? `${year.short(0)} – ${year.short(d)}` : MONTHS[0], ticks: [0, 3, 6, 9, 11], all: true, tick: d => year.short(d), first: FIRST.getUTCMonth() - 1 + FIRST.getUTCDate() / 30 }
  };
};

// Smooth like the app's: no curve goes below a day it passes. `first`: nothing before the first use.
const curve = (v, first) => {
  const N = v.length, F = (P - 1) / (N - 1), m = v.map((_, i) => { if (!i) return v[1] - v[0]; if (i == N - 1) return v[i] - v[i - 1]; const a = v[i] - v[i - 1], b = v[i + 1] - v[i]; return a * b <= 0 ? 0 : 2 * a * b / (a + b); }), out = [];
  const bend = (a, b, ma, mb, t) => { const u = 1 - t; return a * (1 + 2 * t) * u * u + ma * t * u * u + b * t * t * (3 - 2 * t) - mb * t * t * u; };
  for (let j = 0; j < P; j++) { const f = j / F, i = Math.min(N - 2, Math.floor(f)), t = f - i; if (first && f < first) out.push(0); else if (first && i == Math.floor(first)) { const w = 1 - (first - i); out.push(Math.max(0, bend(0, v[i + 1], 0, m[i + 1] * w, (f - first) / w))); } else out.push(Math.max(0, bend(v[i], v[i + 1], m[i], m[i + 1], t))); }
  return out;
};
const adding = v => { let s = 0; return v.map(x => s += x); };
const tidy = v => String(Math.round(v * 10) / 10), fmt = v => v < .05 ? '0' : v >= 999.5 ? tidy(v / 1000) + 'B' : v >= 9.95 ? Math.round(v) + 'M' : tidy(v) + 'M';
const comma = v => String(v).replace(/\B(?=(\d{3})+$)/g, ','), money = v => '$' + (v < 9.995 ? v.toFixed(2) : comma(Math.round(v)));
const nice = v => { const k = 10 ** Math.floor(Math.log10(v)); return [1, 1.2, 1.5, 2, 3, 4, 5, 6, 8, 10].find(q => q * k >= v * .999) * k; };

export default section => {
  const $ = s => section.querySelector(s), svg = $('#usage-graph'), list = $('#usage-rows'), sumE = $('#usage-sum'), whenE = $('#usage-when'), words = JSON.parse($('#usage-words').textContent), SPANS = data(words);

  /* --- the picture --- */
  svg.replaceChildren();
  const door = el('rect', { x: -20, y: -400, height: 1600, width: 0 }, el('clipPath', { id: 'usage-door' }, el('defs', {}, svg)));
  const grid = el('g', { class: 'usage-grid' }, svg), axis = el('g', { class: 'usage-axis' }, svg), plot = el('g', { 'clip-path': 'url(#usage-door)' }, svg), barG = el('g', {}, svg), tag = el('text', { class: 'usage-tag', 'text-anchor': 'middle' }, svg), tagV = el('tspan', {}, tag), tagD = el('tspan', { class: 'when', dx: 7 }, tag), firstG = el('g', { class: 'usage-first' }, svg), flag = el('line', { class: 'flag' }, firstG), flagT = el('text', { 'text-anchor': 'middle' }, firstG), hair = el('line', { class: 'hair' }, svg), spots = el('g', {}, svg), mah = new Mah(el('g', {}, svg), .44, 21);
  mah.flat = true; flagT.textContent = words.first;
  const zeros = k => new Float64Array(k), series = Array.from({ length: 5 }, (_, i) => ({ i, y: zeros(P), vy: zeros(P), to: zeros(P), wait: zeros(P), b: zeros(12), vb: zeros(12), bt: zeros(12), bw: zeros(12), pale: new Spring(1, .25), on: new Spring(0, .25) }));
  for (const s of series) { s.area = el('path', { class: 'area' }, plot); s.bars = Array.from({ length: 12 }, () => el('rect', { class: 'bar' }, barG)); }
  for (const s of series) { s.line = el('path', { class: 'line' }, plot); s.spot = el('circle', { r: 5, class: 'spot' }, spots); }

  let cut = 'project', shape = 'bars', span = 'year', S = SPANS.year, barN = 12, pick = null, day = null, max = 40, wait = 0, rows = [];
  let w = 700, h = 420, L = 52, R = 8, top = 96, base = 380, tip0 = 76, live = false, ride = null, seen = {}, busy = false, awake = true, still = 0;
  const x = new Spring(0, .3), big = new Spring(0, .4), dent = new Spring(0, .3, .34), flagS = new Spring(0, .46, .78); let dentX = 0, doorX = 0;
  const W = () => w - L - R, Xf = f => L + W() * f / (S.N - 1), X = j => L + W() * j / (P - 1), J = px => clamp((px - L) / W() * (P - 1), 0, P - 1), Hh = () => base - top, bw = () => Math.min(74, W() / barN * .62), bx = d => L + bw() / 2 + (W() - bw()) * d / (barN - 1);
  const isBars = () => shape == 'bars', at = (a, j) => { const i = Math.min(P - 2, Math.floor(j)); return mix(a[i], a[i + 1], j - i); };
  const give = px => dent.v * Math.exp(-(((px - dentX) / (W() * .09)) ** 2)); // the lines give where he lands

  /* --- where he stands --- */
  const lineTop = px => { const j = J(px); let v = 0; if (pick != null) v = at(series[pick].y, j); else for (const s of series) v = Math.max(v, at(s.y, j)); return base - Hh() * v; };
  const barTop = d => { let v = 0; for (const s of series) v += s.b[d]; return base - Hh() * v; };
  const ground = px => {
    if (isBars()) { let y = base; for (let d = 0; d < barN; d++) if (Math.abs(px - bx(d)) < bw() / 2 + 8) y = barTop(d); return y - 1; }
    const k = 82 * mah.s, a = mah.lrot.v * RAD, c = Math.cos(a), q = Math.sin(a); let y = 1e9; // his line lies on the curve from end to end: in a narrow valley he rests on its two sides, over the point
    for (let i = -4; i <= 4; i++) { const o = k * i / 4, px2 = clamp(px + o * c, L, w - R); y = Math.min(y, lineTop(px2) - o * q); }
    return Math.min(y, base + 1) - 1.6;
  };
  const slope = px => { if (isBars()) return 0; const e = 46 * mah.s; return Math.atan2(lineTop(clamp(px + e, L, w - R)) - lineTop(clamp(px - e, L, w - R)), 2 * e) / RAD; };
  const edge = () => 90 * mah.s;
  const summit = () => { // he waits where the line is level: on the highest hill
    if (isBars()) { let b = 1; for (let d = 1; d < barN; d++) if (S.sum[d] > S.sum[b]) b = d; return bx(b); }
    const v = j => pick != null ? series[pick].to[j] : Math.max(...series.map(s => s.to[j])); let best = -1, k = P * .62;
    for (let j = 12; j < P - 12; j++) { const a = v(j), px = X(j); if (px > L + edge() && px < w - R - edge() && a >= v(j - 1) && a >= v(j + 1) && a > best + .002) { best = a; k = j; } }
    if (best > .02) return X(k);
    let flat = 9; for (let j = Math.round(P * .34); j < P * .8; j++) { const q = Math.abs(v(j + 14) - v(j - 14)); if (q < flat) { flat = q; k = j; } } // adding up has no hills: he takes the most level place
    return clamp(X(k), L + edge(), w - R - edge());
  };
  const stand = () => Math.min(x.v, w - 98 * mah.s); // never over the edge of the page
  const side = () => edge() * (w < 700 ? .55 : .1), place = d => isBars() ? bx(d) : clamp(Xf(d), L + side(), w - edge() - 8);

  /* --- the numbers at the left --- */
  const R0 = () => S.cuts[cut];
  const put = (e, t) => { if (e.textContent != t) e.textContent = t; };
  const make = jump => {
    const old = new Map(rows.map(q => [q.row.id, q.num.v]));
    rows = [...R0()].sort((a, b) => total(b.v) - total(a.v)).map(row => {
      const li = document.createElement('li'), b = document.createElement('button'); b.type = 'button'; b.setAttribute('aria-pressed', 'false'); if (!row.icon) b.className = 'plain';
      b.innerHTML = `<i class="dot" style="--c:var(--${row.c})"></i>${row.icon ? `<img src="${root}media/${row.icon}.webp" width="26" height="26" alt="">` : ''}<strong></strong><b></b><span></span>`;
      b.querySelector('strong').textContent = row.name; li.append(b); b.onclick = () => choosePick(row.i);
      return { row, li, b, value: b.querySelector('b'), under: b.querySelector('span'), num: new Spring(old.get(row.id) || 0, .4) };
    });
    list.replaceChildren(...rows.map(q => q.li)); list.classList.remove('picked'); figure(jump);
  };
  const upTo = (v, f, from) => { const i = Math.floor(f); let s = 0; if (from && i == Math.floor(from)) return v[i + 1] * Math.max(0, (f - from) / (i + 1 - from)); for (let d = 0; d <= i && d < v.length; d++) s += v[d]; return s + (i + 1 < v.length ? v[i + 1] * (f - i) : 0); };
  const figure = jump => {
    const N = S.N, d = day; put(whenE, d == null ? `${word('{n} chats', { n: count(total(S.count)) })} · ${S.range(N - 1)}` : `${word('{n} chats', { n: S.count[d] })} · ${S.name(d)}`);
    big.go(d == null ? total(S.sum) : S.sum[d], .4); if (jump) big.set(big.to);
    for (const q of rows) { q.num.go(d == null ? total(q.row.v) : q.row.v[d], .4); if (jump) q.num.set(q.num.to); }
    say();
  };
  const say = () => { svg.setAttribute('aria-valuemax', S.N); svg.setAttribute('aria-valuenow', day ?? S.N); svg.setAttribute('aria-valuetext', `${day == null ? S.range(S.N - 1) : S.name(day)}: ${fmt(big.to)}. ${rows.map(q => `${q.row.name} ${fmt(q.num.to)}`).join(', ')}`); };
  const counted = f => { // while he rides: everything up to where he is
    big.set(upTo(S.sum, f)); for (const q of rows) q.num.set(upTo(q.row.v, f, q.row.first && S.first)); const d = Math.min(S.N - 1, Math.floor(f + .5));
    put(whenE, `${word('{n} chats', { n: count(total(S.count.slice(0, d + 1))) })} · ${d ? S.range(d) : S.name(0)}`);
  };

  /* --- the shapes: every change goes out from him like a wave --- */
  const aimAt = (from = x.v) => {
    const cuts = R0(), by = i => cuts.find(q => q.i == i), stack = Array(S.N).fill(0), curves = [];
    let m = .001; for (let i = 0; i < 5; i++) { const q = by(i); if (!q) continue; const c = shape == 'sum' ? curve(adding(q.v), q.first && S.first) : shape == 'line' ? curve(q.v, q.first && S.first) : null; curves[i] = c; if (c) for (const v of c) m = Math.max(m, v); q.v.forEach((v, d) => stack[d] += v); }
    max = nice(isBars() ? Math.max(...stack) : m); wait = 0; if (isBars()) barN = S.N;
    for (const s of series) {
      const q = by(s.i), c = curves[s.i]; if (q) for (const e of [s.area, s.line, s.spot, ...s.bars]) e.style.setProperty('--c', `var(--${q.c})`);
      for (let j = 0; j < P; j++) { s.to[j] = c ? c[j] / max : 0; s.wait[j] = Math.abs(X(j) - from) / W() * .34; }
      for (let d = 0; d < 12; d++) { s.bt[d] = isBars() && q && d < S.N ? q.v[d] / max : 0; s.bw[d] = isBars() ? Math.abs(bx(Math.min(d, barN - 1)) - from) / W() * .42 + .05 : 0; }
      s.a = 0; s.z = P - 1; if (c && S.first && cut == 'model') { while (s.a < P - 2 && !c[s.a + 1]) s.a++; while (s.z > s.a + 1 && shape == 'line' && !c[s.z - 1]) s.z--; }
      s.on.go(c ? 1 : 0, c ? .16 : .3);
    }
    labels(); awake = true;
  };
  const labels = () => {
    axis.replaceChildren(); grid.replaceChildren();
    for (const k of [0, .5, 1]) { const y = Math.round(base - Hh() * k) + .5; el('line', { x1: L, x2: w - R, y1: y, y2: y }, grid); el('text', { x: 0, y: y + 5 }, axis).textContent = k ? fmt(max * k) : '0'; }
    const ticks = W() < 620 ? S.ticks : S.sum.map((_, d) => d); ticks.forEach((d, i) => { const l = ticks.length - 1, b = isBars(); el('text', { x: b ? bx(d) : Xf(d), y: base + 31, 'text-anchor': b ? 'middle' : !i ? 'start' : i == l ? 'end' : 'middle' }, axis).textContent = S.tick(d); });
    if (S.first) { const q = isBars() ? (bx(Math.floor(S.first)) + bx(Math.ceil(S.first))) / 2 : Xf(S.first), half = flagT.getComputedTextLength?.() / 2 || 80; flag.setAttribute('x1', n(q)); flag.setAttribute('x2', n(q)); flagT.setAttribute('x', n(clamp(q, L + half, w - R - half))); }
    if (!ride) flagS.go(S.first ? 1 : 0, S.first ? .5 : .2);
  };
  const snap = () => { for (const s of series) { s.y.set(s.to); s.vy.fill(0); s.wait.fill(0); s.b.set(s.bt); s.vb.fill(0); s.bw.fill(0); s.on.set(s.on.to); s.pale.set(s.pale.to); } flagS.set(flagS.to); awake = true; };

  /* --- what he does --- */
  const free = () => { mah.drop(); mah.air = null; busy = false; mah.open.go(1, .12); mah.wide.go(1); mah.vy = 0; mah.lastG = null; mah.flying = 0; };
  const leap = (px, o = {}) => { // a real jump: a thought, a crouch, an arc, and what is under him gives
    free(); if (quiet.matches) { x.set(px); o.then?.(); return; }
    busy = true; x.set(mah.x); mah.nextBlink = Math.max(mah.nextBlink, mah.t + 1.4); mah.hop(px, () => ground(px), { h: o.h ?? 74 * mah.s + Math.abs(px - mah.x) * .16, wait: o.wait ?? 170, land: () => { x.set(px); hit(o.k ?? 1); mah.cue(300, () => { busy = false; mah.vy = 0; mah.lastG = null; }); mah.cue(170, () => mah.look(0, 0)); o.then?.(); } }); goal = px;
  };
  let goal = 0;
  const over = to => { let q = 62 * mah.s + Math.abs(to - x.v) * .05; const a = ground(x.v), b = ground(to); for (let p = .15; p < .9; p += .1) q = Math.max(q, (mix(a, b, p) - ground(mix(x.v, to, p)) + 12) / (4 * p * (1 - p))); return q; }; // high enough to clear the hills between
  const jump = k => { if (sumE.animate && !quiet.matches) sumE.animate([{ transform: 'none' }, { transform: `translateY(${n(-14 * Math.min(1, k))}px)`, easing: 'ease-in', offset: .4 }, { transform: 'none' }], { duration: 340, easing: 'ease-out' }); };
  const hit = k => { dentX = x.v; dent.speed += 330 * k * mah.s / .44; awake = true; };
  const settle = () => { ride = null; seen[span] = true; doorX = w + 60; };
  const change = fn => { // a button: the picture answers at once, from where he stands
    if (ride || mah.air) { settle(); free(); } day = null; fn(); if (quiet.matches) { snap(); x.set(summit()); }
    else if (live) { mah.sy.speed -= 3.4; hit(.7); wait = .5; } awake = true;
  };
  const sit = () => { const to = summit(); if (Math.abs(to - x.v) > 5) Math.abs(to - x.v) > (isBars() ? bw() * .7 : 70) ? leap(to, { wait: 130, h: over(to) }) : x.go(to, .5, .85); };

  const play = () => {
    if (quiet.matches) return; free(); wait = 0; day = null; if (pick != null) clearPick(); seen[span] = true; aimAt(); snap(); mah.look(0, 0);
    if (isBars()) { for (const s of series) { s.b.fill(0); s.bw.fill(9); } flagS.set(0); x.set(bx(0)); mah.x = stand(); ride = { bars: true, d: -1, f: -1, next: .34, t: 0 }; busy = true; counted(0); big.set(0); return; }
    x.set(place(0)); mah.x = stand(); mah.lrot.set(0); mah.rot.set(0); mah.y = ground(x.v); doorX = x.v + 16; flagS.set(0); busy = true;
    ride = { t: 0, v: 0, on: false, up: new Spring(0, .3).go(1) };
    mah.look(15, 6, .08); mah.sy.go(.8, .13, .9); mah.gap.go(-13, .13, .9); mah.rot.go(-9, .15); mah.cue(150, () => { mah.sy.go(1.08, .16, .7); mah.gap.go(8, .18); mah.rot.go(11, .2); if (ride) { ride.on = true; ride.v = W() / 3.4; } busy = false; mah.lastG = null; mah.vy = 0; }); // a short push, and the line grows
  };
  const arrive = () => { // he stops at the edge, looks back over the week, and jumps onto its highest hill
    settle(); figure(); busy = true; mah.rot.go(-9, .2); mah.lrot.go(clamp(slope(x.v) * .5, -14, 14), .2); mah.cue(130, () => { mah.rot.go(0, .4, .55); mah.lrot.go(0, .3); mah.look(0, 0); }); mah.cue(330, () => mah.blink()); mah.cue(560, () => mah.look(-15, -1)); 
    mah.cue(900, () => leap(summit(), { wait: 210, h: over(summit()) + 14 * mah.s, k: 1.5, then: () => mah.cue(520, () => { mah.blink(); }) }));
  };

  /* --- touch, pointer, keys --- */
  const show = d => {
    if (ride) { settle(); figure(); } if (mah.air || busy) free(); wait = 0;
    if (d == null) { if (day != null) { day = null; figure(); } sit(); return; }
    if (day != d) { day = d; figure(); } if (isBars()) { if (goal != bx(d) || Math.abs(mah.x - bx(d)) > 3) { if (quiet.matches) x.set(bx(d)); else { const was = mah.y; leap(bx(d), { wait: 40, h: 44 * mah.s + Math.abs(bx(d) - mah.x) * .1, k: .7 }); mah.y = was; } } return; }
    const to = place(d); if (Math.abs(to - x.v) > 8) mah.look(Math.sign(to - x.v) * 14, 3); x.go(to, .36, .88); still = 0; awake = true;
  };
  const near = px => clamp(Math.round(isBars() ? (px - bx(0)) / (W() - bw()) * (barN - 1) : (px - L) / W() * (S.N - 1)), 0, S.N - 1);
  const spot = e => { const b = svg.getBoundingClientRect(); return [e.clientX - b.left, e.clientY - b.top]; };
  const onHim = (px, py) => Math.abs(px - mah.x) < 104 * mah.s && py < mah.y + 8 && py > mah.y - 186 * mah.s;
  let down = false, poked = 0;
  svg.addEventListener('pointermove', e => { const [px, py] = spot(e); if (e.pointerType == 'mouse' ? performance.now() - poked < 900 && onHim(px, py) : !down) return; show(near(px)); });
  svg.addEventListener('pointerdown', e => { const [px, py] = spot(e); down = true; if (!ride && onHim(px, py)) { poked = performance.now(); if (quiet.matches) return; free(); busy = true; x.set(mah.x); goal = x.v; const c = () => { hit(.8); }; leap(mah.x, { h: 96 * mah.s, wait: 100, k: 1.2, then: c }); mah.cue(200, () => mah.open.go(.06, .1)); mah.cue(520, () => mah.open.go(1, .14)); return; } show(near(px)); });
  for (const k of ['pointerup', 'pointercancel']) svg.addEventListener(k, () => { down = false; });
  svg.addEventListener('pointerleave', e => { if (e.pointerType == 'mouse' && day != null) show(null); });
  svg.addEventListener('keydown', e => { const N = S.N, d = { ArrowLeft: (day ?? N) - 1, ArrowDown: (day ?? N) - 1, ArrowRight: day == null ? 0 : day + 1, ArrowUp: day == null ? 0 : day + 1, Home: 0, End: N - 1, Escape: null }[e.key]; if (d === undefined) return; e.preventDefault(); show(d == null ? null : clamp(d, 0, N - 1)); });
  svg.addEventListener('blur', () => { if (day != null) show(null); });
  const clearPick = () => { pick = null; list.classList.remove('picked'); for (const q of rows) q.b.setAttribute('aria-pressed', 'false'); for (const s of series) s.pale.go(1); };
  const choosePick = i => {
    if (ride) { settle(); figure(); } const same = pick === i; clearPick(); if (!same) { pick = i; list.classList.add('picked'); for (const q of rows) q.b.setAttribute('aria-pressed', String(q.row.i == i)); for (const s of series) s.pale.go(s.i == i ? 1 : .16); }
    awake = true; if (quiet.matches) { snap(); x.set(summit()); } else { const h = Math.max(70 * mah.s, Math.min(150, mah.y - 60) * .3); leap(day == null ? summit() : x.v, { wait: 130, h }); }
  };
  const plate = g => { const b = g.querySelector('[aria-pressed=true]'); g.style.setProperty('--l', b.offsetLeft + 'px'); g.style.setProperty('--w', b.offsetWidth + 'px'); g.classList.add('on'); };
  const segs = [...section.querySelectorAll('.seg')]; new ResizeObserver(() => segs.forEach(plate)).observe($('.usage-page'));
  for (const g of segs) {
    const press = b => { if (b.getAttribute('aria-pressed') == 'true') return; g.querySelectorAll('button').forEach(q => q.setAttribute('aria-pressed', String(q == b))); plate(g);
      const { cut: c, shape: s, span: t } = b.dataset; change(() => { clearPick(); if (c) { cut = c; make(); aimAt(); } if (s) { shape = s; figure(); aimAt(); } if (t) { span = t; S = SPANS[t]; make(); aimAt(); } }); if (t && live && !seen[t]) play(); };
    g.addEventListener('click', e => { const b = e.target.closest('button'); if (b) press(b); });
    g.addEventListener('keydown', e => { const k = { ArrowLeft: -1, ArrowRight: 1 }[e.key]; if (!k) return; const l = [...g.children], b = l[l.indexOf(document.activeElement) + k]; if (b) { e.preventDefault(); b.focus(); } });
  }
  $('#usage-replay').onclick = play;

  /* --- the clock --- */
  const SPRING = (a, v, to, i, dt, k, c) => { v[i] += (k * (to[i] - a[i]) - c * v[i]) * dt; a[i] += v[i] * dt; };
  const w1 = 2 * Math.PI / .4, w2 = 2 * Math.PI / .42; let fresh = true;
  make(true); if (!quiet.matches) { big.set(0); for (const q of rows) q.num.set(0); }
  toy(svg, {
    size(a, b) {
      const wide = a != w; w = a; h = b; svg.setAttribute('viewBox', `0 0 ${n(w)} ${n(h)}`); mah.s = w < 520 || h < 330 ? .48 : clamp(w / 1240, .56, 1.05); L = w < 520 ? 44 : 56; R = 3; base = Math.round(h - 46); tip0 = h < 330 ? 24 : w < 640 ? 66 : 76; top = Math.max(190 * mah.s + 34, tip0 + 16); // tip0: the mark stands under the row of buttons
      if (ride && !fresh && !wide) { const b = series.map(s => [[...s.b], [...s.bw]]); aimAt(); snap(); if (ride.bars) series.forEach((s, i) => { s.b.set(b[i][0]); s.bw.set(b[i][1]); }); return; } // only higher or lower: he rides on
      if (ride && !fresh) { settle(); figure(); free(); } fresh = false; aimAt(); snap(); if (live || quiet.matches) { doorX = w + 60; free(); x.set(day == null ? summit() : place(day)); } else { x.set(place(0)); doorX = 0; flagS.set(0); }
      mah.x = stand(); mah.lrot.set(0); mah.y = ground(x.v); mah.lastG = null;
    },
    meet() { live = true; if (!quiet.matches) play(); },
    step(dt) {
      if (quiet.matches) { if (awake) snap(); big.step(dt); rows.forEach(q => q.num.step(dt)); mah.x = stand(); mah.lrot.set(0); mah.rot.set(0); mah.y = ground(x.v); awake = true; return; }
      if (awake) { let move = 0; for (const s of series) { for (let j = 0; j < P; j++) if (s.wait[j] > dt) { s.wait[j] -= dt; move = 1; } else { SPRING(s.y, s.vy, s.to, j, dt - s.wait[j], w1 * w1, 1.7 * w1); s.wait[j] = 0; if (Math.abs(s.vy[j]) > 4e-4) move = 1; } for (let d = 0; d < 12; d++) if (s.bw[d] > 0) { s.bw[d] -= dt; move = 1; } else { SPRING(s.b, s.vb, s.bt, d, dt, w2 * w2, 1.36 * w2); if (Math.abs(s.vb[d]) > 4e-4) move = 1; } s.on.step(dt); s.pale.step(dt); if (Math.abs(s.on.speed) + Math.abs(s.pale.speed) > .01) move = 1; } if (!move && Math.abs(dent.v) < .05 && Math.abs(dent.speed) < 1) awake = false; }
      dent.step(dt); flagS.step(dt); if (wait > 0 && (wait -= dt) <= 0 && !ride && day == null) sit();
      const was = x.v;
      if (ride?.bars) { // from bar to bar: each one rises as he comes down on it
        const go = barN > 8 ? .3 : .4; ride.t += dt; if (ride.t > ride.next) { ride.next += go; ride.d++; const d = ride.d; if (d < barN) { for (const s of series) s.bw[d] = d ? go * .12 : 0; awake = true; ride.f = d; if (d) { const topY = base - Hh() * total(series.map(q => q.bt[d])), up = 40 * mah.s + 16 + .22 * Math.max(0, topY - mah.y); mah.air = { x0: mah.x, y0: mah.y, x1: bx(d), y1: () => mix(topY, barTop(d), clamp(mah.air.t / mah.air.T) ** 2) - 1, h: up, T: go * .86, t: 0, land: () => { x.set(bx(d)); } }; mah.look(15, 4); mah.sy.go(1.08, .16); mah.rot.go(8, .2); mah.cue(go * 500, () => { mah.sy.go(1, .3); mah.rot.go(-2, .24); }); } if (S.first && d == Math.ceil(S.first)) flagS.go(1, .5); } else { ride = null; figure(); goal = x.v; mah.cue(180, () => mah.look(0, 0)); mah.cue(480, () => mah.look(-15, 0)); mah.cue(760, () => leap(summit(), { h: over(summit()), k: 1.3 })); } }
        if (ride) { ride.c = (ride.c || 0) + (ride.f + 1 - (ride.c || 0)) * Math.min(1, dt * 9); const c = Math.max(0, ride.c - 1), first = Math.min(1, ride.c); counted(c); if (first < 1) { big.set(S.sum[0] * first); for (const q of rows) q.num.set(q.row.v[0] * first); } }
      } else if (ride) { // down the hills fast, up them slowly, and he slows before the edge
        ride.t += dt; const u = ride.up.step(dt); if (ride.on) { const full = W() / (S.N > 8 ? 4.2 : 3.1), end = place(S.N - 1), lean = Math.tan(clamp(slope(x.v), -66, 66) * RAD); ride.v += ((full - ride.v) * 2.6 + lean * full * 1.1) * dt; ride.v = clamp(ride.v, full * .42, full * 2.1); ride.v = Math.min(ride.v, (end - x.v) * 5 + 14); x.v = x.to = x.v + ride.v * dt; doorX = x.v + 16; mah.look(15, clamp(lean * 8, -8, 12), .2); if (S.first && x.v > Xf(S.first) && !flagS.to) { flagS.go(1, .5); hit(.4); } if (x.v >= end - 2) { x.set(end); arrive(); } }
        if (ride) { const f = clamp((x.v - place(0)) / (place(S.N - 1) - place(0))) * (S.N - 1); counted(f); if (u < .999) { big.set(S.sum[0] * u); for (const q of rows) q.num.set(q.row.v[0] * u); } }
      } else { big.step(dt); for (const q of rows) q.num.step(dt); if (!busy) x.step(dt); if (doorX < w + 50) doorX += dt * 1100; }
      mah.step(dt);
      if (mah.air) { x.v = x.to = mah.x; still = 0; return; }
      const vx = (x.v - was) / dt, sl = slope(x.v); mah.vxs = mix(mah.vxs || 0, vx, Math.min(1, dt * 14)); mah.x = stand();
      if (busy) { mah.y = ground(x.v); mah.flying = 0; return; }
      const calm = day == null && !ride && Math.abs(mah.vxs) < 14, g = ground(x.v);
      mah.lastG ??= g; mah.ride(dt, g, mah.vxs * .7, 0, k => { if (k > .3 && !isBars()) { hit(k * .6); if (ride && k > .45) jump(k); } });
      if (mah.flying > .05 && g - mah.y > 26 * mah.s) mah.vy += 5200 * dt; // down a steep side he keeps up with his line
      if (!(mah.flying > .06)) { const t = calm ? 0 : clamp(sl * .85, -30, 30); mah.lrot.go(t, .17, .8); mah.rot.go(calm ? 0 : clamp(t * .72 + mah.vxs * .012, -30, 30), .28, .7); mah.wide.go(1); } else if (mah.flying > .12) mah.wide.go(1.16);
      if (Math.abs(vx) < 12 && !ride) { still += dt; if (still > .45 && still < .5) mah.look(0, 0); } else still = 0;
    },
    draw() {
      const fine = w < 520 ? 3 : 2, gives = Math.abs(dent.v) > .05;
      if (awake || gives) for (const s of series) {
        const on = s.on.v, p = s.pale.v; s.line.style.display = s.area.style.display = on > .01 ? '' : 'none';
        if (on > .01) { let d = ''; for (let j = s.a, end = s.z; j <= end; j = j < end ? Math.min(end, j + fine) : end + 1) { const px = X(j), y = base - Hh() * s.y[j], k = gives ? give(px) * clamp((base - y) / 90) : 0; d += (d ? 'L' : 'M') + n(px) + ' ' + n(Math.min(base, y + k)); } s.line.setAttribute('d', d); s.area.setAttribute('d', `${d}L${n(X(s.z))} ${base}L${n(X(s.a))} ${base}Z`); s.line.style.opacity = n(on * p); s.area.style.opacity = n(on * p); }
      }
      const press = isBars() && gives ? dent.v : 0;
      if (awake || gives || isBars()) for (let d = 0; d < 12; d++) { let y = base; const px = bx(Math.min(d, barN - 1)), all = base - barTop(d), k = press && Math.abs(px - dentX) < bw() / 2 && all > 20 ? 1 - press / all : 1; let topmost = null; for (const s of series) { const r = s.bars[d], hh = Math.max(0, Hh() * s.b[d] * k); if (d >= barN || hh < .4) { r.style.display = 'none'; continue; } r.style.display = ''; const tall = Math.max(1.5, hh - 2); r.setAttribute('x', n(px - bw() / 2)); r.setAttribute('width', n(bw())); r.setAttribute('y', n(y - hh)); r.setAttribute('height', n(tall)); r.setAttribute('rx', n(Math.min(4, bw() * .12, tall / 2))); r.style.opacity = n(s.pale.v * (day == null || day == d ? 1 : .34)); y -= hh; topmost = r; } }
      door.setAttribute('width', n(Math.max(0, doorX + 20)));
      const lines = !isBars() && live && (day != null || ride) && !mah.air, hx = x.v + (day != null ? Xf(day) - place(day) : 0), j = J(hx);
      hair.style.opacity = lines ? 1 : 0; for (const s of series) { const v = at(s.y, j), on = lines && s.on.v > .5 && j >= s.a && j <= s.z; s.spot.style.opacity = on ? n(s.pale.v) : 0; if (on) { s.spot.setAttribute('cx', n(hx)); s.spot.setAttribute('cy', n(base - Hh() * v)); } }
      if (lines) { hair.setAttribute('x1', n(hx)); hair.setAttribute('x2', n(hx)); hair.setAttribute('y1', n(Math.min(base, lineTop(hx) + 6))); hair.setAttribute('y2', base); }
      const told = day != null && live && !mah.air; tag.style.opacity = told ? 1 : 0; if (told) { put(tagV, fmt(S.sum[day])); put(tagD, S.tick(day)); tag.setAttribute('transform', `translate(${n(clamp(mah.x, 60, w - 66))} ${n(Math.max(18, mah.y - 172 * mah.s - Math.max(0, mah.gap.v) * mah.s - 12))})`); }
      const f = flagS.v; firstG.style.opacity = f > .02 ? 1 : 0; const tip = mix(base, tip0, f); flag.setAttribute('y1', base); flag.setAttribute('y2', n(tip)); flagT.setAttribute('y', n(tip - (w < 520 ? 10 : 12))); flagT.style.opacity = n(clamp(f * 3 - 2));
      put(sumE, fmt(Math.max(0, big.v))); const sum = rows.reduce((a, q) => a + Math.max(0, q.num.v), 0) || 1;
      for (const q of rows) { const v = q.num.v < .05 ? 0 : q.num.v, k = v / sum * 100; put(q.value, fmt(v)); put(q.under, `${k < .05 ? 0 : tidy(k)}% · ${words.price} ${money(v * q.row.rate)}`); }
      const y = mah.y; if (gives && !mah.air && !mah.flying) mah.y += isBars() ? press : give(mah.x); mah.draw(); mah.y = y;
    }
  });
};
