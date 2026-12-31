/* 4. A new model. Did it help?
   The old pile lies on the plank already, with its number. He bursts out of the black on to the high end: it slams down, the old pile jumps, and he runs to the middle.
   The new pile comes in behind him in three clumps, the last one lets the plank go, it tips back to the heavy side and he slides. Then the answer lands in the free corner.
   Take hold of the plank and it is yours. When it has settled and the review is on screen he looks down at it, and the finding comes. The chats it means jump out of the pile
   and line up under the words, he comes down after them and walks along them. Agreed: he goes back over them and every one becomes as small as its job.
   Every figure is counted from year.before and year.after, and so is the colour of every block (a project).
   There is one of him. On the plank he lives in its frame (u along it, y above it), in the review in the section. */
import { Mah, Spring, toy, clamp, mix, n, el, quiet, chance, sharp, colour, themed } from '../kit/mah.js';
import enter from '../kit/enter.js';
import year from '../kit/year.js';
import { t as word } from '../kit/words.js';

const G = 3200, SIDES = ['before', 'after'];
/* Tokens in a typical chat: the middle one of a month before and a month after the first use of the model, in the same projects, as `MacAgentHelper show change` does it. */
const SPAN = [[year.MODEL - 30, year.MODEL], [year.MODEL, year.MODEL + 30]].map(([a, b]) => year.all.filter(c => c.d >= a && c.d < b)), EACH = SPAN.map(l => l.map(c => c.tokens).sort((a, b) => a - b)[l.length >> 1]);
const HEAVY = EACH[1] > EACH[0] ? 1 : -1, say = v => v.toFixed(1) + 'M'; let few = false; // few: the new model has 4 chats only. Then nothing is said.
/* Bricks: a row of `wide`, then one less, and so on, narrower towards the top. */
const bricks = (count, most) => {
  const out = [], tri = m => m * (m + 1) / 2, base = Math.min(most, Math.ceil((Math.sqrt(8 * count + 1) - 1) / 2));
  for (let left = count, wide = base, row = 0; left > 0; row++) {
    const here = Math.min(left, wide), from = (wide - here) >> 1, line = []; for (let i = 0; i < here; i++) line.push({ row, at: from + i - (wide - 1) / 2 });
    line.sort((a, b) => Math.abs(a.at) - Math.abs(b.at)); out.push(...line); left -= here; wide = left > tri(wide - 1) && wide == base - 1 ? base : wide - 1; if (wide < 1) wide = 1;
  }
  return out;
};
/* Which project each block stands for: shared out by how many of the tokens are that project's, the largest at the bottom. */
const mix4 = (side, count) => {
  const part = year.projects.map((p, i) => ({ i, v: SPAN[side].reduce((s, c) => s + (c.p == p ? c.tokens : 0), 0) })), all = part.reduce((s, p) => s + p.v, 0);
  for (const p of part) { p.x = p.v / all * count; p.n = Math.floor(p.x); } let left = count - part.reduce((s, p) => s + p.n, 0);
  for (const p of [...part].sort((a, b) => b.x - b.n - a.x + a.n)) if (left-- > 0) p.n++;
  return part.sort((a, b) => b.n - a.n).flatMap(p => Array(p.n).fill(p.i));
};

export default section => {
  const $ = q => section.querySelector(q), scale = $('.scale'), canvas = $('canvas'), svg = $('#changed-him'), told = $('#changed-told'), review = $('.changed-review'), finding = $('.finding'), proof = $('.proof'), answered = $('.changed-answer');
  const reads = SIDES.map((s, i) => { const e = $(`.read[data-side=${s}]`); e.firstElementChild.textContent = say(EACH[i]); return { e, b: e.firstElementChild, s: e.lastElementChild, y: new Spring(0, .3, .7), pop: new Spring(1, .3, .45), x: 0, on: false }; });
  told.textContent = reads.map(r => r.b.textContent + ' ' + r.s.textContent.replace(/\s+/g, ' ')).join('. ') + '.';
  const verdict = () => { answered.textContent = few ? answered.dataset.few : answered.dataset.say.replace('#', Math.round((1 - EACH[1].toFixed(1) / EACH[0].toFixed(1)) * 100)); }; verdict(); if (HEAVY > 0) answered.hidden = true;
  const r = chance(23); svg.replaceChildren(); const frame = el('g', {}, svg), mah = new Mah(frame, .8, 31);
  let c, W = 0, F = 0, S = 0, k = 1, small = false, half = 570, th = 16, ph = 92, lim = .13, bw = 70, bh = 44, gap = 4, uc = 350, ms = .8, slideTo = 60, perch = 400, px = 0, py = 0, offTop = 0, ink = {};
  // where he is and what he does: perch, run, calm, slide, dig on the plank; air between; row in the review
  let a = 0, w = 0, t = 0, blocks = [], queue = [], clumps = [], here = false, sent = false, state = 'wait', sv = 0, slid = -9, dir = 0, free = false, reach = 60, grabbed = null, awake = 1, tipped = false, pointer = null, seen = -9, glance = 0, glanceTurn = 0, read = false, reading = false, since = 0, settled = 0;
  const bend = [new Spring(0, .24, .3), new Spring(0, .24, .3)], lean = [new Spring(0, .46, .34), new Spring(0, .46, .34)], poke = () => { awake = .5; };

  /* ---- how many blocks, and where each has its place */
  const slots = () => EACH.map((v, side) => { const q = few && side ? 1 : Math.max(1, Math.round(v * (small ? 1.4 : 3))), l = bricks(q, small ? 3 : 5), c = mix4(side, q); return l.map((s, i) => ({ ...s, c: c[i] })); });
  const make = (side, slot) => ({ side, c: slot.c, i: side ? 1 : -1, slot, state: 'wait', h: 0, vh: 0, sq: new Spring(1, .2, .42), jx: (r() - .5) * .05, jr: (r() - .5) * .022, f: .75 + r() * .5, x: 0, y: 0, a: 0 });
  const load = side => blocks.reduce((s, b) => s + (b.side == side && b.state == 'set'), 0);

  /* ---- the plank's frame */
  const sag = u => bend[u > 0 ? 1 : 0].v * (u / half) ** 2;
  const spot = (u, v) => { const s = Math.sin(a), q = Math.cos(a); v -= sag(u); return [px + u * q + v * s, py + u * s - v * q]; };
  const home = b => { const u = b.i * uc + (b.slot.at + b.jx) * (bw + gap) + lean[b.side].v * b.slot.row; return [u, b.slot.row * (bh + gap * .7) + bh / 2 + b.h]; };
  /* A jolt: the plank's speed changes at once. What stands on it does not know that yet. */
  const jolt = dw => {
    w += dw; poke();
    for (const b of blocks) if (b.state == 'set') { const v = dw * b.i * uc * b.f * (.9 + .16 * b.slot.row); if (v > 30) b.vh = Math.max(b.vh, Math.min(v, 620)); else b.sq.speed -= clamp(-v / 260, 0, 1.6); }
    lean.forEach((l, s) => { l.speed -= dw * 26 * k; bend[s].speed += dw * (s ? 1 : -1) * -150 * k; });
  };
  const hopAll = (v, only) => { poke(); for (const b of blocks) if (b.state == 'set' && (only == null || b.side == only)) b.vh = Math.max(b.vh, v * b.f * (.8 + .13 * b.slot.row)); bend.forEach(q => q.speed += v * .7); };

  /* ---- the old pile is there from the start, with its number, and holds its end down. The new one comes as three clumps, a row or two of blocks that travel as one. The last one lets go. */
  const lay = () => { blocks = slots()[0].map(s => Object.assign(make(0, s), { state: 'set' })); a = -lim; w = 0; lean.forEach(l => l.set(a * 15 * k)); bend.forEach((b, s) => b.set(load(s) * .11 * k)); readAt(0, 1); if (reads[0].to != null) reads[0].y.set(reads[0].to); poke(); };
  const send = () => {
    sent = true; clumps = []; queue = []; if (!blocks.length) lay(); const at = [[], [], []]; for (const s of slots()[1]) at[Math.min(2, s.row)].push(make(1, s));
    at.filter(p => p.length).forEach((list, i, l) => { const last = i == l.length - 1; queue.push([t + (state == 'calm' ? 0 : .17) + i * .11 + (last ? .08 : 0), { side: 1, i: 1, list, last }]); blocks.push(...list); }); poke();
  };
  // From outside the page, up a little and down, always lower than the words.
  const release = q => {
    const low = q.list[0].slot.row, up = q.list.at(-1).slot.row; q.u = q.i * uc; q.v = (low + up) / 2 * (bh + gap * .7) + bh / 2; const [x, y] = spot(q.u, q.v), wide = (bw + gap) * q.list.filter(b => b.slot.row == low).length;
    const over = clamp(y - offTop - (up - low + 1.4) * bh * .7, 24 * k, 150 * k), rise = over * .6; q.y0 = y - over + rise; q.vy = Math.sqrt(2 * G * rise); q.T = (q.vy + Math.sqrt(2 * G * over)) / G; q.x0 = q.i < 0 ? -wide / 2 - 14 : W + wide / 2 + 14; q.a0 = -q.i * .34; q.t = 0; q.tx = x; q.ty = y; clumps.push(q);
    for (const b of q.list) b.state = 'fall';
    if (state == 'calm') { mah.look(15 * q.i, -2, .09); mah.rot.go(q.i * 5, .16); mah.dx.go(-q.i * 7, .18); } // he sees it come and leans to meet it
  };
  const thud = q => {
    const f = q.last ? 1.5 : 1, m = q.list.length / 4; for (const b of q.list) { b.state = 'set'; b.sq.set(1); b.sq.speed = -5; }
    bend[q.side].speed += 230 * k * f * Math.min(1.3, m); w += q.i * .2 * f * Math.min(1.2, m); lean[q.side].speed -= q.i * 60 * k;
    for (const o of blocks) if (o.state == 'set' && !q.list.includes(o)) { if (o.side == q.side) o.sq.speed -= 2.4; else o.vh = Math.max(o.vh, 95 * k * f * o.f); } poke();
    if (!mah.air && state == 'calm') { mah.sy.speed -= 2 * f; mah.rot.go(-q.i * 11, .13, .8); mah.dx.go(-q.i * 10, .14, .8); mah.wide.go(1.1, .1); mah.cue(150, () => { mah.rot.go(0, .3, .5); mah.dx.go(0, .3, .6); mah.wide.go(1, .3); }); }
    if (q.last) { hopAll(120 * k); free = tipped = true; }
  };
  const place = () => { // the finished seesaw, at once
    queue = []; clumps = []; sent = tipped = true; blocks = slots().flatMap((l, side) => l.map(s => Object.assign(make(side, s), { state: 'set' }))); w = 0; a = want(); lean.forEach(l => l.set(a * 14 * k)); bend.forEach((b, s) => b.set(load(s) * .11 * k));
    if (state != 'row' && state != 'air') { mah.x = mah.y = 0; state = 'calm'; } for (let i = 0; i < 2; i++) readAt(i, 1); reads.forEach(e => { e.y.set(e.to); }); answer_(); poke();
  };

  const answer_ = () => { if (!done) { done = true; answered.classList.add('here'); } }; let done = false;

  /* ---- he, on the plank */
  const settle = () => { mah.sy.go(1, .32, .55); mah.gap.go(0, .32, .55); mah.rot.go(0, .32, .65); mah.lrot.go(0, .2); mah.dx.go(0, .26); mah.wide.go(1, .3); mah.open.go(1, .12); };
  // Down on the high end: it hits the floor under him and the old pile jumps. Big eyes at it, and off to the middle, the new pile is on its way.
  const slam = () => {
    state = 'perch'; w += 2.1; sv = 230 * ms; bend[1].speed += 900 * k; poke(); mah.cue(90, () => { mah.open.go(1, .08); mah.wide.go(1.24, .12); mah.look(-16, -9, .09); if (here && !sent) send(); }); mah.rot.go(-13, .2, .7);
    mah.cue(150, () => { mah.look(-16, -3, .1); mah.wide.go(1, .2); mah.sy.go(.8, .12, .9); mah.gap.go(-13, .12, .9); mah.rot.go(9, .14); }); mah.cue(240, () => { state = 'run'; sv = 0; stride = 0; mah.sy.go(1.04, .14, .7); mah.gap.go(5, .16); mah.dx.go(-9, .16); mah.rot.go(-13, .18, .7); });
  };
  let stride = 0;
  const running = dt => {
    const left = mah.x; sv = Math.max(sv - 3600 * k * dt, -Math.sqrt(2 * 3000 * k * Math.max(0, left)) - 30 * k); mah.x += sv * dt; stride += dt * clamp(-sv / (430 * k), .5, 1.6) * 8.4; mah.y = -Math.abs(Math.sin(stride * Math.PI)) * 13 * ms;
    if (Math.floor(stride) != Math.floor(stride - dt * 9)) { mah.sy.speed -= .5; mah.lrot.speed += (Math.floor(stride) % 2 ? 90 : -90); bend[mah.x > 0 ? 1 : 0].speed += 40 * k; }
    if (left < half * .42 && here && !sent) send();
    if (mah.x <= 1) { mah.x = mah.y = 0; sv = 0; state = 'calm'; mah.rot.go(9, .16, .8); mah.dx.go(6, .16); mah.gap.speed -= 160; mah.lrot.go(0, .14); mah.cue(130, () => { mah.rot.go(0, .32, .5); mah.dx.go(0, .3, .6); }); if (!clumps.length) mah.look(0, 0); glance = t + 2; }
  };
  // The plank goes: his head stays up the hill, his feet run away, he digs in, climbs back.
  const slip = d => {
    if (mah.air || state != 'calm') return; mah.drop(); mah.open.go(1, .08); state = 'slide'; dir = d; sv = 0; slid = t; free = false; { const mine = blocks.filter(b => b.i == d && b.state == 'set' && !b.slot.row), near = Math.min(half, ...mine.map(b => uc + b.i * b.slot.at * (bw + gap))) - bw / 2; reach = Math.max(6, Math.min(slideTo, near - 96 * ms - 16 * k)); } mah.wide.go(1.16, .12); mah.look(14 * d, 7, .1); mah.rot.go(-17 * d, .2, .7); mah.dx.go(-13 * d, .22, .7); mah.lrot.go(-3 * d, .2);
  };
  const dig = () => {
    const d = dir; state = 'dig'; mah.lrot.go(0, .1); mah.rot.go(17 * d, .15, .75); mah.dx.go(15 * d, .15, .8); mah.sy.go(.86, .13); mah.gap.go(-12, .12, .9); jolt(d * .12);
    mah.cue(150, () => { mah.rot.go(-9 * d, .26, .6); mah.dx.go(-4 * d, .28, .6); mah.sy.go(1, .32, .5); mah.gap.go(0, .32, .5); mah.wide.go(1, .3); });
    mah.cue(420, () => mah.blink()); mah.cue(500, () => mah.look(15, -13));
    mah.cue(660, () => { mah.rot.go(0, .3); mah.dx.go(0, .3); mah.hop(mah.x * .42, 0, { h: 26 * ms, wait: 130, land: () => mah.hop(0, 0, { h: 34 * ms, wait: 70, land: () => { jolt(-d * .05); state = 'calm'; mah.cue(260, () => mah.look(15 * d, -4)); mah.cue(820, () => { mah.blink(); mah.look(-15 * d, -5); }); mah.cue(1450, () => mah.look(0, 0)); glance = t + 5; } }) }); });
  };

  /* ---- the review: its five chats are one stack, each as high as its tokens. The chats and their figures are the most expensive ones of that name in the example year, by Claude, after the new model.
     They tumble out of the pile on the plank, the finding counts what lands, and he comes down after them. Here they only fly, give under his weight and grow small. */
  const sumE = $('h4 b'), count = new Spring(0, .26, 1), used = new Map();
  const cards = [...proof.children].map((e, i) => { const text = e.children[1], title = text.children[0].textContent, nth = used.get(title) || 0; used.set(title, nth + 1); const v = SPAN[1].filter(c => c.a == 'claude' && word(c.title) == title).sort((a, b) => b.tokens - a.tokens)[nth].tokens;
    text.children[1].textContent = say(v); e.style.setProperty('--v', v.toFixed(2)); return { e, i, v, box: e.children[0], text, more: [...text.children].slice(1), k: new Spring(1, .3, .42), dy: new Spring(0, .24, .4), nudge: new Spring(0, .26, .5), state: 'off', X: 0, Y: 0, w: 1, h: 1, small: 1, was: '' }; });
  const SUM = cards.reduce((s, q) => s + q.v, 0), tell = v => { const s = Math.round(v) + 'M'; if (sumE.textContent != s) sumE.textContent = s; }; tell(SUM);
  let agreed = false, busy = false, came = false, off_ = false; // off_: he has gone behind the stack, because he is to be seen in the next section now
  // how far a card has come down because the ones below it are lower now, and the height of its upper edge
  const drop = q => { let d = q.dy.v; for (let i = q.i + 1; i < cards.length; i++) d += cards[i].h * (1 - cards[i].k.v) + cards[i].dy.v * .5; return d; }, top = q => q.Y + drop(q) + q.h * (1 - q.k.v);
  const stand = { x: () => cards[0].X + cards[0].w * .5, y: () => top(cards[0]) }, press = v => cards.forEach((q, j) => { q.k.speed -= v * .75 * Math.exp(-j * .5) * Math.min(1, 110 / q.h); });
  const rs = () => Math.min(ms * 1.08, 1.12);
  // Down from the plank, one after the other, the lowest first. On a phone the words lie on that way: there they come in low from the two sides.
  const throwOut = still => {
    came = true; const pile = blocks.filter(b => b.side == 1 && b.state == 'set').sort((p, q) => q.slot.row - p.slot.row || p.slot.at - q.slot.at), sides = cards[0].X < W * .3; if (still || quiet.matches) { for (const q of cards) { q.state = 'home'; q.e.classList.add('here'); } count.set(SUM); tell(SUM); return; }
    hopAll(150 * k, 1); count.set(0); tell(0); cards.forEach((q, i) => { const b = pile[(4 - i) % Math.max(1, pile.length)], x1 = q.X + q.w / 2, y1 = q.Y + q.h / 2, [x, y] = sides ? [i % 2 ? -q.w * .6 : W + q.w * .6, y1 - 90] : b ? spot(...home(b)) : [W * .75, py - 60], up = sides ? 30 : 42 * k;
      Object.assign(q, { state: 'wait', t: -.01 - (4 - i) * .06, x0: x, y0: y, x1, y1, up, T: Math.sqrt(2 * up / G) + Math.sqrt(2 * (up + Math.max(20, y1 - y)) / G), s0: sides ? 1 : bw / q.w, a0: sides ? 0 : a * 57, spin: (i % 2 ? 1 : -1) * (6 + 5 * r()) }); });
  };
  const flyCards = dt => { if (!came) return; for (const q of cards) { if (q.state == 'wait' && (q.t += dt) >= 0) { q.state = 'fly'; q.e.classList.add('here'); } else if (q.state == 'fly' && (q.t += dt) >= q.T) { q.state = 'home'; q.k.speed -= 2.2 * Math.min(1, 90 / q.h); q.k.go(agreed ? q.small : 1); q.nudge.speed += q.spin * 14; count.go(count.to + q.v); for (const o of cards) if (o.state == 'home' && o != q) o.k.speed -= .8 * Math.min(1, 90 / o.h); } q.k.step(dt); q.dy.step(dt); q.nudge.step(dt); } count.step(dt); tell(count.v); };
  const drawCards = () => { for (const q of cards) {
    if (q.state == 'off' || q.state == 'wait') continue; let s; const v = clamp(q.k.v, q.small * .8, 1.12);
    if (q.state == 'fly') { const p = clamp(q.t / q.T), v0 = Math.sqrt(2 * G * q.up), y = q.y0 - v0 * q.t + G * q.t * q.t / 2; s = `translate(${n(mix(q.x0, q.x1, p) - q.x1)}px,${n(mix(y, q.y1, p > .9 ? (p - .9) * 10 : 0) - q.y1)}px) rotate(${n(mix(q.a0, 0, p) + q.spin * Math.sin(p * Math.PI))}deg) scale(${mix(q.s0, 1, clamp(p * 1.2)).toFixed(3)})`; }
    else { const x = q.nudge.v, y = drop(q); s = Math.abs(x) + Math.abs(y) < .05 ? '' : `translate(${n(x)}px,${n(y)}px)`; }
    if (s != q.was) q.e.style.transform = q.was = s;
    if (v != q.wk) { q.wk = v; const H = q.h * 1.14; q.box.style.clipPath = `inset(${n(H - q.h * v)}px 0 0 round ${n(Math.min(15, q.h * v * .3))}px)`; q.text.style.transform = `translateY(${n(q.h * (1 - v))}px)`; const o = q.small > .97 ? 1 : n(clamp((v - q.small) / (1 - q.small) * 1.8 - .7)); q.more[1] && (q.more[1].style.opacity = o); }
  } };
  const show = () => { read = true; finding.classList.add('on'); };
  // From one frame into the other: the same place on the page, the same speed.
  const toPage = () => { if (mah.g.parentNode == svg) return; const [x, y] = spot(mah.x, -mah.y); mah.x = x; mah.y = y; svg.append(mah.g); mah.lrot.v += a * 57; mah.rot.v += a * 57; };
  const toPlank = () => { frame.append(mah.g); mah.x = mah.y = 0; mah.s = ms; }, onStack = () => { toPage(); mah.s = rs(); mah.x = stand.x(); mah.y = stand.y(); state = 'row'; };
  const legs = { from: 0, to: 0 };
  const jump = (h, o = {}) => { legs.from = mah.s; legs.to = rs(); mah.hop(stand.x, stand.y, { h: h * legs.to, T: o.T, wait: o.wait ?? 90, eyes: false, land: () => { press(o.press ?? 1.6); o.land?.(); } }); };
  // Over the edge of the plank while it is still to be seen, and down on to the stack in one leap. The last of the figure lands with him.
  const down = first => {
    mah.air = null; state = 'air'; mah.drop(); settle(); if (quiet.matches) return onStack();
    mah.look(8, 14, .08); mah.cue(30, () => { mah.sy.go(.76, .14, .9); mah.gap.go(-14, .13, .9); });
    mah.cue(160, () => { toPage(); w -= .5; bend.forEach(b => b.speed -= 500 * k); poke(); const deep = Math.max(0, stand.y() - mah.y), up = 64 * ms, last = cards[0], left = /wait|fly/.test(last.state) ? last.T - last.t + .05 : 0, T = clamp(Math.max(left, Math.sqrt(2 * up / G) + Math.sqrt(2 * (up + deep) / G)), .35, 1.4), h = (() => { const q = 8 * deep + 16 * up; return (q + Math.sqrt(Math.max(0, q * q - 64 * deep * deep))) / 32; })();
      mah.wide.go(1.15, .12); jump(h / rs(), { wait: 0, T, press: 4.2, land: () => { state = 'row'; mah.wide.go(1, .3); mah.sy.speed -= 3; if (first && sumE.animate) sumE.animate([{ transform: 'none' }, { transform: 'translateY(-.13em) scale(1.05)', offset: .35 }, { transform: 'none' }], { duration: 380, easing: 'ease-out' }); if (first) reads_(); else mah.look(0, 0); } }); mah.cue(120, () => mah.look(0, 14, .1)); });
  };
  const up = () => { // home to the seesaw
    state = 'air'; busy = false; mah.drop(); settle(); if (off_) { off_ = false; svg.style.zIndex = ''; mah.gone(false); } if (quiet.matches) { toPlank(); state = 'calm'; return; }
    legs.from = mah.s; legs.to = ms; const rise = Math.max(0, mah.y - spot(0, 0)[1]); mah.hop(() => spot(0, 0)[0], () => spot(0, 0)[1], { h: rise * .25 + 90 * ms, wait: 160, eyes: false, T: clamp(Math.sqrt(2 * rise / G) + .25, .5, .95), land: () => { toPlank(); state = 'calm'; bend.forEach(b => b.speed += 600 * k); hopAll(130 * k); jolt(HEAVY * .15); glance = t + 1; } }); mah.cue(30, () => mah.look(0, -14, .1));
  };
  // One of him: he hops down behind the stack when he is to be seen in the next section, and comes up again from there.
  const hide = on => { off_ = on; const deep = review.offsetTop + review.offsetHeight - stand.y() + 200 * mah.s; svg.style.zIndex = 0; mah.drop(); mah.air = null; settle(); busy = false; if (on) mah.leave(deep); else mah.back(deep, () => { svg.style.zIndex = ''; press(2.4); }); };
  const rest = () => { busy = false; settle(); mah.look(0, 0, .16); };
  // He reads the finding, looks at you, and waits for your answer.
  const reads_ = () => { busy = true; const f = finding, x = f.offsetLeft + review.offsetLeft + Math.min(f.offsetWidth, W) * .4, y = f.offsetTop + review.offsetTop + f.offsetHeight * .5; mah.cue(240, () => { mah.lookAt(x, y); mah.gap.go(6, .25); mah.rot.go(x < mah.x - 100 ? -5 : 0, .3); }); mah.cue(820, () => mah.blink()); mah.cue(1150, () => mah.lookAt(x, y + 110)); mah.cue(1700, rest); };
  /* Agreed: he jumps on the stack, and one after the other gets the size of its job, no higher than its name. Taken back, they come up again and throw him. */
  // Quick, quick, a higher one, quick; then a thought, and one big stamp on the longest name, which shakes the others. Every contact is held: the chat goes down under him, further than it will stay, and he with it.
  const small5 = () => {
    const long = q => q.text.firstElementChild.textContent.length, big = cards.filter(q => q.small < .97), end = big.length ? big.reduce((a, b) => long(b) > long(a) ? b : a) : null, run = cards.filter(q => q != end), high = run.length > 2 ? run.length - 2 : -1; let j = 0;
    const tread = (q, hold, deep, then) => { q.k.go(q.small * deep, .09, .95); mah.sy.go(.72, .07, 1); mah.gap.go(-15, .07, 1); mah.open.go(.3, .06); mah.cue(hold, () => { q.k.go(q.small, .24, .42); mah.sy.go(1, .22, .5); mah.gap.go(0, .24, .5); mah.open.go(1, .12); then(); }); };
    const next = () => { const i = j++, q = run[i]; if (!q) { end ? think() : mah.cue(260, glad); return; } jump(i == high ? 96 : i ? 34 : 46, { wait: i ? i == high ? 90 : 24 : 110, press: 3.4, land: () => tread(q, i == high ? 78 : 46, .86, next) }); };
    const think = () => { mah.cue(150, () => { mah.look(9, 13, .12); mah.rot.go(9, .26, .7); mah.gap.go(5, .2); }); mah.cue(430, () => mah.blink()); mah.cue(660, () => { mah.rot.go(0, .16); mah.look(0, 14, .1); mah.wide.go(1.1, .14); mah.sy.go(.74, .15, .95); mah.gap.go(-15, .14, .95); });
      mah.cue(840, () => jump(158, { wait: 0, press: 7, land: () => { mah.wide.go(1, .3); cards.forEach((q, i) => { if (q == end) return; q.k.speed -= 1.5 * Math.min(1, 60 / q.h); q.nudge.speed += (i % 2 ? -1 : 1) * 230; }); tread(end, 105, .8, () => mah.cue(330, glad)); } })); };
    mah.look(0, 13, .1); next();
  };
  const glad = () => { mah.look(0, 0, .12); mah.rot.go(8, .24, .6); mah.gap.go(9, .16, .6); mah.cue(240, () => { mah.rot.go(-5, .26, .6); mah.blink(); }); mah.cue(480, () => { mah.rot.go(0, .35, .6); mah.gap.go(0, .3, .55); }); mah.cue(640, rest); };
  const nod = then => { mah.look(0, 11, .1); [0, 1].forEach(i => { mah.cue(40 + i * 230, () => { mah.gap.go(-15, .13, .9); mah.sy.go(.88, .14); mah.open.go(.05, .09); }); mah.cue(150 + i * 230, () => { mah.gap.go(i ? 0 : 9, .2, .55); mah.sy.go(1, .28, .5); mah.open.go(1, .12); }); }); mah.cue(520, then); };
  const shake = () => { mah.look(0, 4); [0, 1, 2, 3].forEach(i => mah.cue(60 + i * 130, () => { const d = i % 2 ? -1 : 1; mah.dx.go(17 * d, .15, .8); mah.rot.go(5 * d, .15); mah.look(13 * d, 4, .1); if (i == 1) mah.open.go(.05, .1); if (i == 2) mah.open.go(1, .12); })); mah.cue(600, rest); };
  const grow = () => { cards.forEach((q, i) => mah.cue((4 - i) * 50, () => { q.k.go(1, .34, .36); })); mah.cue(60, () => jump(100, { wait: 0, press: 2.4 })); mah.cue(760, rest); };
  const answer = what => {
    const was = agreed, buttons = [...section.querySelectorAll('.finding [data-say]')], b = buttons.find(b => b.dataset.say == what), on = b.getAttribute('aria-pressed') != 'true'; buttons.forEach(q => q.setAttribute('aria-pressed', q == b && on)); agreed = what == 'agreed' && on; proof.classList.toggle('agreed', agreed); // the figures belong to the high blocks
    { const low = review.getBoundingClientRect().bottom - innerHeight, room = b.getBoundingClientRect().top - 70; if (what == 'agreed' && low > 6 && room > 6) scrollBy({ top: Math.min(low, room), behavior: quiet.matches ? 'auto' : 'smooth' }); } // the whole stack is seen while it gets small
    if (quiet.matches || state != 'row' || off_) { cards.forEach(q => q.k.go(agreed ? q.small : 1, .3, .5)); if (quiet.matches) { flyCards(0); if (state == 'row') mah.y = stand.y(); draw(); } return; }
    const act = () => { mah.drop(); settle(); busy = true; if (agreed) nod(small5); else if (was) { grow(); if (on) mah.cue(780, () => { busy = true; shake(); }); } else if (on) shake(); else { mah.blink(); mah.cue(200, rest); } };
    if (mah.air) mah.air.land = () => { press(1.6); act(); }; else act();
  };

  /* ---- hands */
  const spotIn = e => { const b = section.getBoundingClientRect(); return [e.clientX - b.left, e.clientY - b.top]; };
  const onHim = ([x, y]) => state == 'calm' && Math.abs(x - px - mah.x) < 110 * ms && y > py - 190 * ms && y < py + 10, onPlank = ([x, y]) => Math.abs(x - px) < half + 20 && y > py - (small ? 170 : 300 * k) - half * Math.abs(Math.sin(a));
  scale.addEventListener('pointerdown', e => {
    if (e.button || quiet.matches || !tipped) return; const p = spotIn(e); poke();
    if (onHim(p)) { if (!mah.air) { mah.drop(); mah.open.go(1, .1); mah.look(0, 0); mah.hop(0, 0, { h: 92 * ms, wait: 70, eyes: false, land: () => { hopAll(230 * Math.sqrt(k)); jolt((r() - .5) * .3); mah.cue(200, () => mah.blink()); } }); mah.cue(260, () => mah.rot.go(-9, .2)); mah.cue(420, () => mah.rot.go(0, .3)); } return; }
    if (!onPlank(p) || Math.abs(p[0] - px) < 60 * ms) return; free = true; grabbed = { p, id: e.pointerId, from: p[1] - (py + Math.sin(a) * (p[0] - px)), t }; scale.setPointerCapture?.(e.pointerId); scale.classList.add('held'); jolt(Math.sign(p[0] - px) * .7);
  });
  scale.addEventListener('pointermove', e => { const p = spotIn(e); if (grabbed && e.pointerId == grabbed.id) { grabbed.p = p; grabbed.moved = true; } scale.classList.toggle('over-it', onPlank(p) || onHim(p)); });
  const let_go = e => { if (!grabbed || e.pointerId != grabbed.id) return; const g = grabbed; grabbed = null; free = true; scale.classList.remove('held'); if (!g.moved) w += Math.sign(g.p[0] - px) * .5; poke(); };
  for (const e of ['pointerup', 'pointercancel', 'lostpointercapture']) scale.addEventListener(e, let_go);
  section.addEventListener('pointermove', e => { if (e.pointerType == 'touch') return; pointer = spotIn(e); seen = t; }, { passive: true });
  section.querySelectorAll('[data-say]').forEach(b => b.addEventListener('click', () => answer(b.dataset.say))); finding.addEventListener('focusin', show);
  // Touch a chat: it gives, and he hops.
  cards.forEach(q => q.e.addEventListener('click', () => { if (q.state != 'home' || quiet.matches) return; q.k.speed -= 2.6 * Math.min(1, 90 / q.h); q.nudge.speed += 150; if (state != 'row' || busy || mah.air || off_) return; mah.drop(); settle(); busy = true; mah.look(0, 13, .1); mah.cue(60, () => jump(52, { wait: 60, press: 2.4, land: () => mah.cue(300, rest) })); }));

  /* ---- enough chats, or four. Four: the new pile is one block, the plank stays level, he looks to both sides and says so. */
  const sizes = [...section.querySelectorAll('.changed-many button')]; sizes[0].textContent = word('{n} chats', { n: SPAN[1].length }); sizes.forEach((b, i) => b.addEventListener('click', () => {
    if (few == !!i) return; few = !!i; sizes.forEach(q => q.setAttribute('aria-pressed', q == b)); done = true; answered.classList.remove('here'); section.classList.toggle('changed-few', few); reads[1].on = false; reads[1].e.classList.remove('here'); const fresh = slots()[1].map(s => Object.assign(make(1, s), { state: 'set', vh: 260 * k })); blocks = blocks.filter(q => q.side == 0).concat(fresh); queue = []; clumps = []; sent = tipped = true; free = false; if (!blocks.some(q => q.side == 0)) place(); hopAll(150 * k); w += few ? .9 : -.9; poke(); verdict();
    if (state == 'calm' && !mah.air && !quiet.matches) { mah.drop(); settle(); if (few) { mah.look(-15, -3); mah.cue(480, () => mah.look(15, -3)); mah.cue(960, () => { mah.look(0, 0); mah.rot.go(7, .24, .6); }); mah.cue(1250, () => mah.rot.go(0, .3)); glance = t + 5; } }
    if (quiet.matches) { a = want(); w = 0; for (const j of [0, 1]) { readAt(j, 1); reads[j].y.set(reads[j].to ?? 0); } draw(); } setTimeout(() => answered.classList.add('here'), quiet.matches ? 0 : 420);
  }));

  /* ---- one step */
  const want = () => { if (few) return (mah.g.parentNode == frame ? mah.x / half * .1 : 0); if (!tipped && (/perch|run/.test(state) || state == 'calm' && sent)) return lim; const l = load(0), q = load(1), his = mah.g.parentNode == frame ? clamp(mah.x / (half * .4), -1, 1) * clamp(1 - (l + q) / 6) * 1.25 + mah.x / half * .25 : 0; return lim * (clamp((q - l) / Math.max(small ? 5 : 12, l + q) * 4.6, -1, 1) + his); };
  const readAt = (i, now) => { // over the pile, when all of it has landed
    if (few && i) return; const e = reads[i], mine = blocks.filter(b => b.side == i && b.state == 'set'), all = blocks.filter(b => b.side == i).length; if (!mine.length || mine.length < all && !e.on) return;
    let row = 0, high = 0; for (const b of mine) row = Math.max(row, b.slot.row); for (const b of mine) if (b.slot.row == row) high = Math.max(high, b.h); const [x, y] = spot((i ? 1 : -1) * uc, (row + 1) * (bh + gap * .7) + high); e.to = small ? Math.min(y - 5, py - 192 * ms) : y - 8 * k;
    if (!e.w) e.w = Math.max(e.b.offsetWidth, e.s.offsetWidth) / 2 + 20; e.x = clamp(x + lean[i].v * row * .8, e.w, W - e.w); if (!e.on) { e.on = true; e.y.set(e.to + 26 * k); e.e.classList.add('here'); if (!now) { e.pop.set(.7).go(1); e.pop.speed = 2.4; } }
  };
  // Which half of the section is in the window: the seesaw or the review. He goes where you look, and he goes early: the plank is still to be seen when he leaves it, so one leap joins the two halves.
  const other = section.nextElementSibling, rival = d => { const g = other && [...other.querySelectorAll('.mah')].at(-1), b = g?.getBoundingClientRect(); return !!b?.height && b.top < innerHeight - d; };
  let check = 0; const view = () => {
    const b = section.getBoundingClientRect(), H = innerHeight, low = H - b.top, middle = H / 2 - b.top, R = review.offsetHeight; here = low > offTop + S * .55 && b.top > -F;
    const looking = low > Math.max(F + R * .34, Math.min(cards[0].Y - 70 * mah.s, F + R * .72)); if (state == 'run' || state == 'calm') { if (here && !sent && (state == 'calm' || mah.x < half * .42)) send(); }
    if (!here && middle > F && /perch|run|calm|slide|dig/.test(state) && !busy && (state != 'calm' || mah.air)) { mah.drop(); mah.air = null; settle(); mah.x = mah.y = sv = 0; state = 'calm'; } // nobody sees the seesaw now: no waiting for it
    if (state == 'row' && !mah.air) { if (quiet.matches) { /* he stands still in each section */ } else if (!off_ && rival(20)) hide(true); else if (off_ && !rival(-50) && !mah.trip) hide(false); }
    const ready = quiet.matches || sent && tipped && !queue.length && !clumps.length || !here && middle > F; if (!ready || mah.air) return; if (!sent) place();
    if (/calm|slide|dig/.test(state) && !grabbed && !busy && looking) {
      if (came) return down(false); if (!read) show(); if (quiet.matches) { throwOut(); down(true); return; }
      if (rival(20)) { throwOut(true); mah.drop(); settle(); onStack(); mah.gone(true); off_ = true; return; } // you are further on already: they lie there, and he hops in when you come back
      busy = true; if (state != 'calm') { state = 'calm'; sv = 0; settle(); } mah.drop(); mah.open.go(1, .1); mah.look(12, 9, .1); mah.cue(60, () => throwOut()); mah.cue(170, () => { busy = false; down(true); });
    } else if (state == 'row' && low < Math.max(F + R * .24, cards[0].Y - 160 * mah.s)) up();
  };
  const step = dt => {
    t += dt; if ((check += dt) > .07 && state != 'wait') { check = 0; view(); } if (quiet.matches) { mah.step(dt); return; }
    while (queue.length && queue[0][0] <= t) release(queue.shift()[1]);
    for (const q of clumps) { q.t += dt; if (q.t >= q.T) { q.done = true; thud(q); } } if (clumps.some(q => q.done)) clumps = clumps.filter(q => !q.done);
    // the plank: a stiff see-saw with a floor under both ends
    const was = w; let to = want(), K = state == 'perch' ? 60 : 27, C = 2.3;
    if (grabbed) { const [x, y] = grabbed.p, arm = x - px || 1; to = clamp(Math.asin(clamp((grabbed.moved ? y - grabbed.from - py : half * .2) / arm, -.4, .4)), -lim, lim); if (!grabbed.moved) to = lim * Math.sign(arm); K = 420; C = 26; }
    w += (K * (to - a) - C * w) * dt; a += w * dt;
    if (Math.abs(a) > lim) { a = lim * Math.sign(a); if (w * a > 0) { const v = w; if (Math.abs(v) > .1) { jolt(-v * 1.34); if (Math.abs(v) > .3 && !mah.air && state != 'row') { mah.gap.speed += 150 * Math.min(1, Math.abs(v)); mah.sy.speed -= 2.2 * Math.min(1, Math.abs(v)); } } else w = 0; } }
    const A = (w - was) / dt; let live = Math.abs(w) > .002 || Math.abs(to - a) > .0008 && Math.abs(a) < lim || queue.length > 0 || !!grabbed;
    for (const s of [0, 1]) { lean[s].to = a * 15 * k; bend[s].to = load(s) * .11 * k; lean[s].step(dt); bend[s].step(dt); live ||= Math.abs(lean[s].speed) > .3 || Math.abs(bend[s].speed) > .5; }
    for (const b of blocks) if (b.state == 'set') { if (b.h > 0 || b.vh > 0) { b.vh -= (G - Math.min(G * .8, Math.max(0, A * b.i * uc))) * dt; b.h += b.vh * dt; live = true; if (b.h <= 0) { b.h = 0; b.sq.speed -= Math.min(4, Math.abs(b.vh) / 90); b.vh = b.vh < -70 ? -b.vh * .26 : 0; } } b.sq.step(dt); if (Math.abs(b.sq.speed) > .02) live = true; } else if (b.state == 'fall') live = true;
    for (let i = 0; i < 2; i++) { const e = reads[i]; readAt(i); if (e.on) { e.y.to = e.to; e.y.step(dt); e.pop.step(dt); if (Math.abs(e.y.speed) > 1 || Math.abs(e.pop.speed) > .01) live = true; } }
    if (!done && tipped && a * HEAVY > lim * .4) answer_();
    awake = live ? .4 : awake - dt; flyCards(dt);

    // him
    if (state == 'perch') { mah.x = Math.min(mah.x + sv * dt, perch + 26 * ms); sv *= Math.exp(-7 * dt); }
    else if (state == 'run') running(dt);
    else if (state == 'slide') { sv += 1050 * ms * dt; mah.x += dir * sv * dt; if (Math.abs(mah.x) >= reach) dig(); }
    else if (state == 'dig' && !mah.air && Math.abs(sv) > 4) { mah.x += dir * sv * dt; sv *= Math.exp(-26 * dt); }
    const d = Math.sign(a), idle = !mah.cues.length && !mah.air;
    if (state == 'calm' && !mah.air && sent && !busy) {
      if (d * w > .16 && Math.abs(a) > lim * .34 && tipped && free && t - slid > 1.6) slip(d);
      else if (idle) { if (Math.abs(w) > .05) mah.rot.go(clamp(-w * 13, -14, 14), .24, .7); else if (mah.rot.to) mah.rot.go(0, .4, .6);
        const next = clumps.at(-1) || queue[0]?.[1];
        if (next) mah.look(15 * next.i, -3, .1);
        else if (grabbed) mah.lookAt(grabbed.p[0] - px, grabbed.p[1] - py); else if (t - seen < 2.5 && pointer) mah.lookAt(pointer[0] - px, pointer[1] - py);
        else if (reading) mah.look(-6, 14);
        else if (t > glance) { const g = glanceTurn++ % 3; mah.look([15 * HEAVY, -15 * HEAVY, 0][g], [-3, -5, 0][g]); glance = t + [1.1, 1.3, 6][g]; } }
    }
    // The answer is there and the review is on screen: he looks down at it, and it comes.
    if (!read && reading && (state == 'calm' && !mah.air && tipped && !queue.length && !clumps.length && Math.abs(w) < .12 && t - (settled ||= t) > .3 || t - since > 2.2)) { show(); if (state == 'calm' && !mah.air) { mah.look(-7, 14, .12); mah.cue(130, () => { mah.gap.go(-9, .16, .8); mah.sy.go(.93, .18); mah.open.go(1.1, .12); }); mah.cue(520, () => { mah.gap.go(0, .3, .55); mah.sy.go(1, .3, .55); mah.open.go(1, .14); }); glance = t + 4; } }
    mah.step(dt); if (state == 'air' || state == 'row') { if (mah.air && mah.g.parentNode == svg) mah.s = mix(legs.from, legs.to, clamp(mah.air.t / mah.air.T * 1.2)); }
    if (state == 'row' && !mah.air) { mah.x = stand.x(); mah.y = stand.y(); if (!busy && idle) { if (t - seen < 1.6 && pointer) mah.lookAt(...pointer); else if (seen > 0) { seen = -9; mah.look(0, 0, .2); } } }
  };

  /* ---- the picture */
  const round = (g, x, y, W, H, q) => { q = Math.min(q, W / 2, H / 2); g.beginPath(); g.moveTo(x + q, y); g.arcTo(x + W, y, x + W, y + H, q); g.arcTo(x + W, y + H, x, y + H, q); g.arcTo(x, y + H, x, y, q); g.arcTo(x, y, x + W, y, q); g.closePath(); };
  const block = b => {
    if (b.state == 'wait') return; let x, y, turn, sy = 1;
    if (b.state == 'set') { sy = clamp(b.sq.v, .7, 1.2); const [u, v] = home(b); [x, y] = spot(u, v - bh / 2 * (1 - sy)); turn = a + b.jr + (b.i * bend[b.side].v * 2 * uc / half / half); } else { ({ x, y } = b); turn = b.a; }
    c.save(); c.translate(x, y); c.rotate(turn); c.scale(1 / Math.sqrt(sy), sy); c.fillStyle = ink.p[b.c]; round(c, -bw / 2, -bh / 2, bw, bh, Math.min(bw, bh) * .25); c.fill();
    const lh = Math.max(1.6, bh * .115); c.fillStyle = '#fff'; c.globalAlpha = .55; round(c, bw * .03, -bh * .25, bw * .34, lh, lh / 2); c.fill(); c.globalAlpha = 1; round(c, -bw * .37, bh * .13, bw * .5, lh, lh / 2); c.fill(); c.restore();
  };
  const draw = () => {
    frame.setAttribute('transform', `translate(${n(px)} ${n(py)}) rotate(${(a * 180 / Math.PI).toFixed(3)})`); mah.draw(); drawCards(); if (awake <= 0 || !c) return;
    c.clearRect(0, 0, W, F);
    for (const q of clumps) { // a clump turns as one, and lands on the plank wherever that is by now
      const p = clamp(q.t / q.T), e = p * p, [x, y] = spot(q.u, q.v), X = mix(q.x0, q.tx, p) + (x - q.tx) * e, Y = q.y0 - q.vy * q.t + G * q.t * q.t / 2 + (y - q.ty) * e, turn = mix(q.a0, a, p), S = Math.sin(turn), Q = Math.cos(turn);
      for (const b of q.list) { const du = (b.slot.at + b.jx) * (bw + gap), dv = b.slot.row * (bh + gap * .7) + bh / 2 - q.v; b.x = X + du * Q + dv * S; b.y = Y + du * S - dv * Q; b.a = turn; }
    }
    for (const b of blocks) if (b.state != 'set') block(b);
    c.fillStyle = c.strokeStyle = ink.mah; c.lineJoin = c.lineCap = 'round';
    const high = py + th * .7, e = 9 * k; c.lineWidth = e * 2; c.beginPath(); c.moveTo(px, high + e); c.lineTo(px + ph * .62, F + e); c.lineTo(px - ph * .62, F + e); c.closePath(); c.fill(); c.stroke();
    c.lineWidth = th; c.beginPath(); for (let i = -12; i <= 12; i++) { const [x, y] = spot(i / 12 * (half - th / 2), -th / 2 + .6); i == -12 ? c.moveTo(x, y) : c.lineTo(x, y); } c.stroke();
    for (const b of blocks) if (b.state == 'set') block(b);
    for (const e of reads) if (e.on) e.e.style.transform = `translate(${n(e.x)}px,${n(e.y.v - offTop)}px) scale(${e.pop.v.toFixed(3)})`;
  };
  const off = e => { let x = 0, y = 0; for (; e && e != section; e = e.offsetParent) { x += e.offsetLeft; y += e.offsetTop; } return [x, y]; };
  const size = () => {
    W = section.clientWidth; offTop = scale.offsetTop; S = scale.clientHeight; F = offTop + S; const was = small, first = !c, side = matchMedia('(max-height: 520px) and (min-width: 560px) and (orientation: landscape)').matches, A = side ? W * .56 : W; small = A < 640; // A: the part of the page that is his
    canvas.style.top = -offTop + 'px'; canvas.style.height = F + 'px'; canvas.style.bottom = 'auto'; svg.setAttribute('viewBox', `0 0 ${W} ${section.clientHeight}`);
    if (small) { k = clamp(A / 560, .5, 1.1); half = side ? A / 2 - 8 : A / 2 + 44; ms = clamp(A / 740, .42, .8); th = 12; ph = 56; const inner = 96 * ms + 9; gap = 3; bw = Math.max(1, (A / 2 - inner - 5) / 3 - gap); bh = Math.min(bw * .7, S * .13); uc = inner + 1.5 * (bw + gap); slideTo = 22 * ms / .5; } // the plank runs off both edges
    else { k = Math.min((A - 40) / 1190, Math.max(300, S) / 456); half = 575 * k; ms = .84 * k; th = 16 * k; ph = 94 * k; bw = 67 * k; bh = Math.min(bw * .64, S * .088); gap = 4.5 * k; uc = half - 2.5 * (bw + gap) - 6 * k; slideTo = 78 * k; }
    lim = Math.asin(clamp((ph - th - 7 * k) / half, 0, .3)); px = W - A / 2; py = F - ph; perch = Math.min(half - 124 * ms, W - px - 136 * ms); scale.style.setProperty('--n', `${Math.round(small ? clamp(A * .165, 42, 84) : clamp(92 * k, 46, 140))}px`);
    c = sharp(canvas, W, F); poke(); clumps.forEach(q => { q.x0 = q.i < 0 ? -bw * 3 : W + bw * 3; });
    cards.forEach(q => { [q.X, q.Y] = off(q.e); q.w = q.e.offsetWidth; q.h = q.e.offsetHeight; q.small = Math.min(1, (q.text.firstElementChild.offsetHeight + 2 * parseFloat(getComputedStyle(q.text).paddingTop)) / q.h); if (agreed && q.k.to < 1) q.k.set(q.small); q.wk = null; if (q.state == 'fly' || q.state == 'wait') { q.state = 'home'; q.e.classList.add('here'); count.set(SUM); } });
    if (state == 'row' || state == 'air' && mah.g.parentNode == svg) { mah.drop(); mah.air = null; settle(); state = 'row'; busy = false; mah.s = rs(); mah.x = stand.x(); mah.y = stand.y(); } else if (!mah.air) { mah.s = ms; if (state != 'wait') mah.y = 0; if (Math.abs(mah.x) > perch) mah.x = 0; if (/perch|run/.test(state)) { mah.drop(); mah.x = 0; settle(); state = 'calm'; } }
    if (first && quiet.matches) { state = 'calm'; mah.x = mah.y = 0; place(); show(); throwOut(); } else if (quiet.matches || sent && was != small) place(); else if (!sent) lay(); for (const e of reads) { if (e.to != null) e.y.set(e.to); e.w = 0; }
  };
  themed(() => { ink = { p: year.projects.map(p => colour(section, '--' + p.c)), mah: '#111113' }; poke(); });

  /* ---- he comes first, out of the black, and where he lands it turns yellow */
  if (!quiet.matches) { section.classList.add('changed-live'); mah.g.style.visibility = 'hidden'; }
  enter(section, { way: 'climb', place: () => { const [x, y] = spot(perch, 0); return { x, y, s: ms }; }, done(him) { mah.g.style.visibility = ''; mah.take(him); mah.x = perch; mah.y = 0; mah.landed(1.2, 0); slam(); } });
  new IntersectionObserver(([e]) => { reading = e.isIntersecting; since = t; }, { threshold: .35 }).observe(finding);
  toy(section, { size, step, draw });
};
