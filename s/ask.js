/* 7. Built for any agent to query. The question is a card that falls on his head. He runs with it to the Mac that knows and stamps, and that Mac lights up and says it.
   The words are the page's own text (ask.html). Here they only move, and at rest nothing is turned or stretched. */
import { Mah, Spring, el, toy, clamp, mix, n, quiet, chance, RAD } from '../kit/mah.js';
import enter from '../kit/enter.js';
import { macBook, macMini, tint, PALE } from '../kit/props.js';

const G = 3200, r = chance(23), ease = p => p * p * (3 - 2 * p), turn = (x, y, a) => [x * Math.cos(a) - y * Math.sin(a), x * Math.sin(a) + y * Math.cos(a)];
const COLOURS = ['weather', 'recipes', 'website', 'renders'], LEFT = [['claude', 59], ['peach', 38], ['codex', 51]], NIGHT = '#2b2b31'; // a screen that sleeps
const ROOM = 0, PAST = 1, MOST = 2; // the three questions, in the order of the buttons

/* A Mac takes his weight in its own way. sag: how far down it is pressed, tip: rocking on its feet. */
const BODY = {
  air: { w: 236, h: 140, big: 1, foot: 100, sag: [.46, .2], soft: 1.7, rest: .035, tip: [.55, .22], rock: 30 },
  mini: { w: 176, h: 78, big: 1.1, foot: 48, sag: [.4, .17], soft: 5.4, rest: .07, tip: [.42, .2], rock: 62 },
  pro: { w: 236, h: 140, big: 1.1, foot: 104, sag: [.15, .5], soft: .5, rest: .004, tip: [.2, .6], rock: 3 }
};
class Mac {
  constructor(kind, parent, name) {
    Object.assign(this, BODY[kind]); this.kind = kind; this.g = el('g', { class: 'mac' }, parent); this.g.innerHTML = kind == 'mini' ? macMini(0, 0, 1, 1) : macBook(0, 0, 1, 0);
    this.name = el('text', { class: 'name' }, parent); this.name.textContent = name; const box = this.g.firstElementChild;
    if (kind == 'mini') { this.lamp = box.lastElementChild; this.body = box.children[2]; } else { this.glass = box.children[1]; this.screen = el('g', {}); this.glass.after(this.screen); }
    this.sag = new Spring(0, ...this.sag); this.tip = new Spring(0, ...this.tip); this.lit = new Spring(0, .16, 1); this.know = new Spring(0, .3, .5);
  }
  grow() { return 1 + .06 * this.know.v; }
  top() { return this.y - this.h * this.s * this.grow() * (1 - this.sag.v); }
  // a point of the drawing (0, 0 = the middle of the bottom edge), on the page
  at(x, y) { const a = this.sag.v, t = this.tip.v * RAD, f = (t < 0 ? -1 : 1) * this.foot, [X, Y] = turn(x * (1 + a * .4) - f, y * (1 - a), t); return [this.x + (X + f) * this.s * this.grow(), this.y + Y * this.s * this.grow()]; }
  hit(k, side = 0) { this.sag.speed += this.hitBy(k); this.tip.speed += this.rock * side * k; }
  hitBy(k) { return this.soft * k; }
  step(dt) { this.sag.step(dt); this.tip.step(dt); this.lit.step(dt); this.know.step(dt); }
  draw() {
    const a = this.sag.v, t = this.tip.v, f = (t < 0 ? -1 : 1) * this.foot;
    this.g.setAttribute('transform', `translate(${n(this.x)} ${n(this.y)}) scale(${(this.s * this.grow()).toFixed(4)}) rotate(${n(t)} ${f} 0) scale(${(1 + a * .4).toFixed(4)} ${(1 - a).toFixed(4)})`);
    const l = clamp(this.lit.v), q = clamp(this.know.v);
    if (this.lamp) { if (q !== this.was) { this.was = q; this.body.setAttribute('fill', tint(PALE, '#ffffff', q)); this.lamp.setAttribute('fill', tint('#ffffff', '#2fb344', q)); this.lamp.setAttribute('r', n(3.3 + 2.3 * q)); } }
    else if (l !== this.was) { this.was = l; this.glass.setAttribute('fill', tint(NIGHT, '#fafafc', l)); this.screen.setAttribute('opacity', n(l)); }
  }
}

export default section => {
  const svg = section.querySelector('#ask-stage'), box = section.querySelector('.replies'), said = section.querySelector('#ask-said'), title = section.querySelector('h2'), asks = section.querySelector('.asks');
  const buttons = [...asks.children], names = svg.dataset.names.split(' / ');
  svg.replaceChildren(); const land = el('rect', { class: 'floor', x: 0 }, svg), back = el('g', {}, svg), front = el('g', { class: 'him' }, el('svg', { class: 'over', 'aria-hidden': 'true' })); section.append(front.parentNode); // Macs, then words, then him
  const air = new Mac('air', back, names[0]), pro = new Mac('pro', back, names[2]), mini = new Mac('mini', back, names[1]), macs = [air, mini, pro], KNOWS = [mini, pro, pro], mah = new Mah(front, 1, 71);
  let W = 0, H = 0, floor = 0, mode = 'wide', on = pro, asked = -1, here = false, clock = 0, job = null, until = 0, pointer = -9, last = [0, 0], typing = null, aim = pro;

  /* ---------- the words */
  const replies = [...box.children].map((node, i) => {
    const [cmd, ans, why] = node.children, code = cmd.querySelector('code'), text = code.textContent, spans = [...why.querySelectorAll('span')];
    const words = [cmd, ans, ...(spans.length ? spans : [why])].map(e => ({ e, mac: { air, pro }[e.dataset.mac], mode: 'off', x: 0, y: 0, k: 1, rot: 0, sq: new Spring(0, .26, .42), hx: 0, hy: 0, w: 1, h: 1 }));
    code.setAttribute('aria-label', text); const type = i => { if (i >= text.length) { code.textContent = text; return; } code.replaceChildren(text.slice(0, i), document.createElement('i'), Object.assign(document.createElement('span'), { className: 'to-come', textContent: text.slice(i) })); };
    return { node, words, cmd: words[0], ans: words[1], why: words.slice(2), text, type, says: ans.textContent + ' ' + why.textContent };
  });
  box.classList.add('live');
  const show = (w, up) => { w.e.classList.toggle('up', up); if (!up) w.mode = 'off'; };
  const rest = w => { w.mode = 'rest'; w.x = w.hx; w.y = w.hy; w.k = 1; w.rot = 0; };
  const draw = w => { if (w.mode == 'off') return; const q = w.sq.v, still = w.mode == 'rest' && Math.abs(q) < .002 && Math.abs(w.sq.speed) < .02, x = w.x - w.w / 2, y = w.y - w.h / 2;
    const s = still ? `translate(${Math.round(x)}px,${Math.round(y)}px)` : `translate(${n(x)}px,${n(y + w.h * q / 2)}px) rotate(${n(w.rot)}deg) scale(${(w.k * (1 + q * .25)).toFixed(4)},${(w.k * (1 - q)).toFixed(4)})`; if (s != w.was) w.e.style.transform = w.was = s; };
  // From where it is to its place, on one true arc.
  const send = (w, { rise = 20, spin = 0, land } = {}) => { const y1 = w.hy, up = Math.max(0, w.y - y1) + rise, down = Math.max(0, y1 - w.y) + rise; Object.assign(w, { mode: 'fly', from: [w.x, w.y, w.k, w.rot], T: Math.sqrt(2 * up / G) + Math.sqrt(2 * down / G), t: 0, spin, land }); };
  const crown = () => { const sy = clamp(mah.sy.v, .7, 1.25), rot = mah.rot.v * RAD, l = mah.lrot.v * RAD, gap = Math.max(mah.gap.v, -14 + 84 * Math.abs(Math.sin(rot - l))), [x, y] = turn(0, -120 * sy, rot); return [mah.x + (mah.dx.v + (27 + gap) * Math.sin(l) * .85 + x) * mah.s, mah.y + (-36 - gap - 96 * Math.abs(Math.sin(l)) + y) * mah.s, mah.rot.v]; };
  const inside = (x, w) => clamp(x, w.w / 2 + 10, W - w.w / 2 - 10);
  const moveWord = (w, dt) => {
    w.sq.step(dt);
    if (w.mode == 'fly') { w.t += dt; const p = clamp(w.t / w.T), [x0, y0, k0, r0] = w.from; w.x = mix(x0, w.hx, p); w.y = mix(y0, w.hy, p) - G * w.T * w.T / 2 * p * (1 - p); w.k = mix(k0, 1, ease(clamp(p * 1.2))); w.rot = mix(r0, 0, p) + w.spin * Math.sin(p * Math.PI); if (p >= 1) { rest(w); w.land?.(); } }
    else if (w.mode == 'slide') { w.t += dt; const p = clamp(w.t / .17), [x0, y0, , r0] = w.from; w.x = x0 - (x0 + w.w / 2 + 70) * p * p; w.y = y0 + 26 * p * p; w.rot = r0 - 3.2 * Math.sin(p * 1.5); if (p >= 1) show(w, false); }
    else if (w.mode == 'sink') { w.t += dt; const p = clamp(w.t / .13), e = p * p, [x, y] = w.mac.at(0, -w.mac.h * .5); w.x = mix(w.from[0], x, e); w.y = mix(w.from[1], y, e); w.k = 1 - .92 * e; if (p >= 1) show(w, false); }
    else if (w.mode == 'hat') { // a loose thing on his head: it lags, tips, leaves his head when he drops, and lands again
      const [hx, hy, a] = crown(), head = (hy - (w.last ?? hy)) / dt, body = Math.min(0, (mah.y - (w.under ?? mah.y)) / dt); w.last = hy; w.under = mah.y; w.vy += G * dt; w.y += w.vy * dt;
      const sit = hy - w.h / 2 + 1 - Math.abs(Math.sin((w.rot - a) * RAD)) * 76 * mah.s; if (w.y >= sit) { const bang = w.vy - head; w.y = sit; if (bang > 160) { w.touched?.(bang); w.touched = null; w.vy = Math.max(head - bang * .16, body - 90); w.tilt.speed += w.lean * bang * .04; w.sq.speed += Math.min(2.6, bang * .004); w.lean *= -1; } else w.vy = Math.max(Math.min(head, w.vy), body - 70); w.tilt.go(a, .42, .34); }
      if (!w.touched) { w.side.go(inside(hx, w)); w.side.step(dt); w.x = w.side.v; } w.tilt.step(dt); w.rot = clamp(w.tilt.v, -22, 22);
    }
  };
  // The old answer makes room: it tips and slides off to the left, over nothing, and what a Mac said goes back into it. All of it is gone in a fifth of a second.
  const told = () => replies.some(q => q.words.some(w => w.mode != 'off'));
  const clear = () => { let i = 0; for (const q of replies) for (const w of q.words) if (w.mode != 'off') Object.assign(w, { mode: w.mac ? 'sink' : 'slide', t: -.012 * i++, from: [w.x, w.y, w.k, w.rot] }); };

  /* ---------- the three pictures on the Pro, and the Air asleep ---------- */
  const FOUND = 13, chats = el('g', {}, pro.screen), found = []; // FOUND: the signing of 14 April, pink as in the year and in the search
  const tallest = 0, bars = el('g', {}, pro.screen), levels = LEFT.map(() => new Spring(0, .4, .62));
  { const up = Array(9).fill(0); for (let i = 0; i < 27; i++) { const c = i % 9, h = 8 + r() * 13, p = COLOURS[Math.floor(r() * 4)], x = 45 + c * 16.4, y = 116 - up[c] - h; up[c] += h + 2.4; found.push({ e: el('rect', { x: n(x), y: n(y), width: 14, height: n(h), rx: 3, style: `fill:var(--${i == FOUND ? 'renders' : p})` }, chats), x: x + 7, y: y + h / 2, c, hop: new Spring(0, .3, .32) }); } }
  chats.append(found[FOUND].e); let chatsIn = new Spring(1, .24, 1), dim = new Spring(0, .2, 1), wave = -1;
  const pillars = LEFT.map(([c], i) => { const x = 52 + i * 47; el('rect', { x, y: 40, width: 38, height: 74, rx: 6, style: `fill:var(--${c});opacity:.17` }, bars); return el('rect', { x, width: 38, rx: 6, style: `fill:var(--${c})` }, bars); });
  const screens = mode => { chatsIn.go(mode == 'left' ? 0 : 1); dim.go(mode == 'found' ? 1 : 0); found[FOUND].hop.go(mode == 'found' ? 9 : 0, .32, .4); levels.forEach((l, i) => mode == 'left' ? mah.cue(quiet.matches ? 0 : i * 55, () => l.go(LEFT[i][1], .42, .55)) : l.go(0, .2, 1)); };
  const drawScreens = () => {
    const v = clamp(chatsIn.v); chats.setAttribute('opacity', n(v)); bars.setAttribute('opacity', n(1 - v));
    found.forEach((b, i) => { b.e.setAttribute('transform', `translate(0 ${n(-b.hop.v)})`); if (i != FOUND) b.e.setAttribute('opacity', n(1 - .8 * clamp(dim.v))); });
    pillars.forEach((p, i) => { const h = Math.max(0, levels[i].v * .74); p.setAttribute('y', n(114 - h)); p.setAttribute('height', n(h)); });
  };
  // It sleeps with a small bubble of light at its nose.
  const bubble = el('circle', { cx: 118, fill: '#fff' }, air.g.firstElementChild); let breath = 0, gone = 0, held = 0;
  const pop = () => { if (gone <= 0) { gone = 1.9; } breath = 0; };
  const sleepAir = dt => { if (gone > 0) gone -= dt; else if (held > 0) held -= dt; else breath += dt; };
  const drawAir = () => {
    const away = gone > 0 ? 1.9 - gone : 9, b = .5 - .5 * Math.cos(breath * 1.9); if (away < .13) { bubble.setAttribute('r', n(mix(bubble.size ?? 6, 17, away / .13))); bubble.setAttribute('opacity', n(.9 - away * 6.5)); return; }
    if (gone > 0) { bubble.setAttribute('opacity', 0); return; } const s = quiet.matches ? 8.5 : 1.5 + 9 * b; bubble.size = s; bubble.setAttribute('opacity', .92); bubble.setAttribute('r', n(s)); bubble.setAttribute('cy', n(18.5 + s));
  };


  /* ---------- how he moves */
  const settle = () => { mah.sy.go(1, .32, .55); mah.gap.go(0, .32, .55); mah.rot.go(0, .36, .7); mah.lrot.go(0, .3); mah.dx.go(0, .3); mah.wide.go(1, .24); mah.open.go(1, .13); };
  const shut = ms => { mah.open.go(.05, .07); mah.cue(ms, () => mah.open.go(1, .13)); };
  const light = m => { for (const q of macs) { q.know.go(q == m ? 1 : 0, q == m ? .3 : .2, q == m ? .5 : 1); if (q != air) q.lit.go(q == m ? 1 : 0, .18, 1); } };
  // One leap on to a Mac, over what stands in between. On the same one it is a jump on the spot.
  function* leap(to, wait) {
    const X = to.x, x0 = mah.x, y0 = mah.y, Y = to.y - to.h * to.s, dir = Math.sign(Math.round(X - x0)), from = on; aim = to; let h = Math.max(dir ? 46 * mah.s : 74 * mah.s, Math.abs(X - x0) * .1 + Math.max(0, y0 - Y) * .55);
    for (const m of macs) if (m != from && m != to && (m.x - x0) * (m.x - X) < 0) for (const side of [-1, 1]) { const p = (m.x + side * (m.w / 2 - 16) * m.s - x0) / (X - x0 || 1); if (p > .04 && p < .96) h = Math.max(h, (y0 - (m.y - m.h * m.s) + 14 * mah.s - (y0 - Y) * p) / (4 * p * (1 - p))); }
    let down = false; mah.hop(() => to.x, () => to.top(), { h, wait, eyes: false, land: () => { down = true; } }); mah.cue(wait * .4, () => mah.look(16 * dir, dir ? 5 : 12, .09)); // his eyes go first
    mah.cue(wait * .3, () => { from.sag.speed += from.hitBy(.18); }); mah.cue(wait, () => { from.hit(.3, 0); from.sag.go(0); on = null; });
    yield () => down; on = to; mah.vx = 0; to.sag.go(to.rest); to.hit(clamp(h / (100 * mah.s), .8, 1.25), dir * .8);
  }
  const birth = (w, i) => { // where on the Mac a line comes from
    const m = w.mac || KNOWS[i]; return m == mini ? m.at(0, -40) : m == air ? m.at(0, -90) : i == PAST ? m.at(found[FOUND].x - 118, found[FOUND].y - 147) : i == MOST ? m.at(52 + tallest * 47 + 19 - 118, -84) : m.at(0, -100);
  };
  const speak = i => { if (said.textContent != replies[i].says) said.textContent = replies[i].says; };

  function* fetch(i, first) {
    const q = replies[i], { cmd, ans } = q, to = KNOWS[i]; speak(i);
    // he stamps, the Mac under him jumps, and that throws the old answer out. Only then the new question is typed
    if (told()) { if (on && !mah.air) { mah.look(-13, 3, .1); mah.sy.go(.8, .1, .9); mah.gap.go(-11, .1, .9); yield .07; mah.sy.go(1, .26, .5); mah.gap.go(0, .26, .5); mah.gap.speed += 260; on.hit(on == pro ? 3.4 : 1.2, -.9); shut(90); } clear(); screens(''); light(null); yield () => !told(); } else { screens(''); light(null); }
    for (const w of q.words) { show(w, false); w.sq.set(0); } replies.forEach(o => o.node.classList.toggle('on', o == q)); // the same question once more: its words are needed now
    if (mah.air) yield () => !mah.air; settle();
    // the question is typed right over his head
    let typed = 0; const t0 = clock, speed = q.text.length / .3, look = () => { const p = typed / q.text.length; mah.lookAt(cmd.x + (p - .5) * cmd.w * .7, cmd.y - 40 * mah.s); }; q.type(0); show(cmd, true); cmd.mode = 'held'; cmd.rot = 0; cmd.k = 1; cmd.x = inside(mah.x, cmd); cmd.y = Math.max(cmd.h / 2 + 8, crown()[1] - cmd.h / 2 - 40 * mah.s); cmd.sq.set(.5); cmd.sq.go(0, .22, .5);
    typing = () => { typed = Math.min(q.text.length, Math.floor((clock - t0) * speed)); q.type(typed); look(); if (typed >= q.text.length) typing = null; }; mah.gap.go(7, .3); mah.rot.go(-3, .3);
    yield () => !typing;
    // it falls on him, and that is his crouch
    let got = false; Object.assign(cmd, { mode: 'hat', vy: 60, last: undefined, under: undefined, lean: Math.sign(to.x - mah.x) || 1, tilt: new Spring(0, .42, .34), side: new Spring(cmd.x, .13, .8), touched: bang => { got = true; mah.sy.go(1, .3, .5); mah.sy.speed -= 6.5 * clamp(bang / 700, .6, 1); mah.gap.go(-6, .2, .8); mah.gap.speed -= 300; mah.rot.go(0, .3, .5); on && on.hit(.5); shut(110); } });
    yield () => got; yield first ? .14 : .05;
    yield* leap(to, first ? 160 : 100);
    // he stamps. The Mac lights up and says it, and the card goes up to its place over the answer
    light(to); screens(i == PAST ? 'found' : i == MOST ? 'left' : ''); shut(120); yield .03; cmd.vy = 0; send(cmd, { rise: 26, spin: -6, land: () => { cmd.sq.speed += 3; } }); mah.sy.speed += 2; mah.gap.speed += 200; mah.look(0, -14, .09);
    const say = (w, rise, spin, bump) => { [w.x, w.y] = birth(w, i); w.k = .08; w.rot = 0; show(w, true); send(w, { rise, spin, land: () => { w.sq.speed += bump; } }); (w.mac || to).sag.speed += to.hitBy(.1); };
    yield .02; say(ans, to == mini ? 10 : 30, mode == 'phone' || to == mini ? 4 : -4, 4.6); mah.wide.go(1.14, .12); yield .2;
    for (const w of q.why) { say(w, 22, 3, 3); if (w.mac) w.mac.hit(.35, 0); yield .11; }
    mah.lookAt(ans.hx, ans.hy); yield .5; mah.wide.go(1, .3); mah.blink(); yield .5; settle(); mah.look(0, 0, .2); job = null;
  }
  const run = g => { job = g; until = 0; }, direct = () => { while (job && (typeof until == 'function' ? until() : clock >= until)) { const j = job, v = j.next(); if (job != j) break; if (v.done) { job = null; break; } until = typeof v.value == 'function' ? v.value : clock + (v.value || 0); } };

  /* ---------- the picture */
  const still = i => { // everything in its place, at once
    job = typing = null; mah.drop(); mah.air = null; asked = i; const q = replies[i]; replies.forEach(o => { o.node.classList.toggle('on', o == q); o.type(1e3); o.words.forEach(w => { show(w, false); w.sq.set(0); }); });
    q.words.forEach(w => { rest(w); show(w, true); }); on = KNOWS[i]; on.sag.set(on.rest); mah.x = on.x; mah.y = on.top(); settle(); mah.look(0, 0); screens(i == PAST ? 'found' : i == MOST ? 'left' : ''); light(on); macs.forEach(m => { m.know.set(m.know.to); m.lit.set(m.lit.to); }); speak(i);
  };
  const head = i => { buttons.forEach((b, j) => b.setAttribute('aria-pressed', j == i)); const b = buttons[i]; if (asks.scrollWidth > asks.clientWidth + 2) asks.scrollTo({ left: b.offsetLeft - (asks.clientWidth - b.offsetWidth) / 2, behavior: quiet.matches ? 'auto' : 'smooth' }); };
  const ask = i => {
    asked = i; head(i);
    if (quiet.matches) { still(i); t.draw(); return; } speak(i); if (!here) return; mah.drop(); if (mah.air) mah.air.land = () => { on = aim; aim.sag.go(aim.rest); aim.hit(.8); mah.vx = 0; }; mah.open.go(1, .12); run(fetch(i)); // in the air already: he lands where he was going
  };
  const arrive = him => { // he has just come down on the Pro (kit/enter.js), head over heels. It gives, rocks, and wakes for a moment; the Air gets a fright in its sleep
    if (here) return; here = true; front.style.visibility = ''; mah.take(him); on = pro; mah.x = pro.x; mah.y = pro.top(); mah.landed(1, 1); mah.cue(150, settle); pro.sag.go(pro.rest); pro.sag.speed += 3; pro.tip.speed += 58; mini.sag.speed += .8; air.hit(.5, .5); pop(); pro.lit.go(.9, .07); mah.cue(300, () => job && asked < 1 && pro.lit.go(0, .3)); const from = clock, seen = () => section.getBoundingClientRect().top + floor < innerHeight + 24;
    run((function* () { yield .34; mah.look(-15, 7, .1); yield .3; mah.look(-9, 11, .1); yield () => seen() || clock - from > 1.9; mah.look(0, 0, .12); yield .1; yield* fetch(Math.max(0, asked), true); })()); // he looks along the Macs, and waits until they are there
  };

  const t = toy(section, {
    size(w, h) {
      if (Math.abs(w - W) < 1 && Math.abs(h - H) < 1) return; W = w; H = h; const b = section.getBoundingClientRect(), wrap = title.getBoundingClientRect(), side = wrap.left - b.left, list = asks.getBoundingClientRect(), low = h <= 520 && w >= 560 || h <= 700 && w >= 1000, phone = !low && w < 760; mode = low ? 'low' : phone ? 'phone' : 'wide';
      const L = low ? w * .475 : phone ? 14 : side, R = low ? w - side * .8 : phone ? w - 14 : w - side, top = low ? 62 : list.bottom - b.top + (phone ? 10 : 32), wide = Math.max(R - L, low || phone ? 0 : Math.min(w * .86, 1900)), x0 = (L + R - wide) / 2, band = low ? 44 : phone ? 84 : clamp(h * .11, 92, 124);
      floor = h - band; land.setAttribute('y', n(floor)); land.setAttribute('width', n(w)); land.setAttribute('height', n(band + 4)); section.style.setProperty('--band', band + 'px'); section.style.setProperty('--wide', (low ? R - L : phone ? w - 36 : Math.min(w - side - 60, 1640)) + 'px'); section.style.setProperty('--label', (phone ? 116 : low ? 100 : 260) + 'px');
      // as large as the width and the tallest answer allow
      const upright = h > w * 1.2, above = k => phone || upright || k == mini, gaps = low ? [8, 6] : phone ? [10, 8] : [14, 16], tall = [];
      const shape = phone ? { units: 672, gap: -9 } : { units: 690 + 2 * (low ? 16 : 34), gap: 0 }, big = phone ? .9 : 1.15; let s = wide / shape.units, m = Math.min(phone ? .92 : low ? .8 : 1.32, big * s);
      const put = () => { // the Macs and he at this size, and then how high the answers are beside them
        macs.forEach(k => { k.s = s * k.big; k.y = floor + (k == mini ? 12 : 6) * s; }); const used = macs.reduce((a, k) => a + k.w * k.s, 0), gap = phone ? shape.gap * s : (wide - used) / 2, x = phone ? (w - used - 2 * gap) / 2 : x0; air.x = x + 118 * air.s; pro.x = x + used + 2 * gap - 118 * pro.s; mini.x = air.x + 118 * air.s + gap + 88 * mini.s; mah.s = m;
        section.style.setProperty('--label', Math.max(84, Math.min(low || phone ? 116 : 260, w - 12 - mini.x - 104 * m)) + 'px');
        replies.forEach((q, i) => { above(KNOWS[i]) ? q.node.style.removeProperty('--wide') : q.node.style.setProperty('--wide', Math.round(pro.x - 96 * m - 26 - (low ? L : side)) + 'px'); for (const o of q.words) { o.w = o.e.offsetWidth; o.h = o.e.offsetHeight; } tall[i] = q.cmd.h + gaps[0] + q.ans.h + (q.why[0].mac ? 0 : gaps[1] + q.why[0].h); });
      };
      // what is in the way: 1 = he, 2 = the Macs
      const short = i => { const k = KNOWS[i], him = k.y - k.h * k.s - 186 * m; if (above(k)) return him - (phone ? 12 : 22) - tall[i] >= top ? 0 : 1; return him <= top - 40 ? 1 : low || air.y - air.h * air.s - 24 - tall[i] >= top ? 0 : 2; };
      for (let i = 0; i < 50; i++) { put(); const bad = Math.max(0, short(0), short(1), short(2)); if (!bad || s < .3) break; if (bad == 2) { s *= .97; m = Math.min(m, big * s); } else { m *= .97; if (m < (phone ? .8 : .52) * s) s *= .97; } }
      macs.forEach(k => { k.name.setAttribute('x', n(k.x)); k.name.setAttribute('y', n(floor + (low ? 24 : phone ? 27 : 33))); });
      replies.forEach((q, i) => { const k = KNOWS[i], head = k.y - k.h * k.s - 186 * m; let y;
        if (above(k)) { y = Math.max(top, (top + head - tall[i]) / 2 + (head - tall[i] - top) * .12); y = Math.min(y, head - (phone ? 10 : 18) - tall[i]); } else { const under = air.y - air.h * air.s, room = under - top; y = top + Math.max(0, (room - tall[i]) * .46); }
        const put = o => { o.hx = (low ? L : side) + o.w / 2; o.hy = y + o.h / 2; }; put(q.cmd); y += q.cmd.h + gaps[0]; put(q.ans); y += q.ans.h + gaps[1];
        for (const o of q.why) if (o.mac) { const e = o.mac, half = 104 * m, near = e == air ? mini.x - half - o.w / 2 - 6 : mini.x + half + o.w / 2 + 6; o.hx = clamp(e == air ? Math.min(e.x, near) : Math.max(e.x, near), o.w / 2 + 12, w - o.w / 2 - 12); o.hy = e.y - e.h * e.s - o.h / 2 - (phone || low ? 7 : 14); } else put(o);
      });
      if (quiet.matches) { here = true; still(Math.max(0, asked)); } else if (here) still(Math.max(0, asked)); else { mah.x = pro.x; mah.y = pro.top(); front.style.visibility = 'hidden'; } // a new window size: the finished picture, no film again
    },
    step(dt) {
      clock += dt; macs.forEach(m => m.step(dt)); chatsIn.step(dt); dim.step(dt); levels.forEach(l => l.step(dt)); for (const b of found) b.hop.step(dt); if (quiet.matches) { mah.step(dt); return; }
      typing?.(); direct(); mah.step(dt); if (on && !mah.air) { const [x, y] = on.at(0, -on.h); mah.x = x; mah.y = y; mah.lrot.go(on.tip.v, .13, 1); }
      for (const q of replies) for (const w of q.words) if (w.mode != 'off') moveWord(w, dt); sleepAir(dt);
      if (!job && here) { if (clock - pointer < 1.4) mah.lookAt(...last); else if (pointer > 0) { pointer = -9; mah.look(0, 0, .2); } }
    },
    draw() { macs.forEach(m => m.draw()); drawScreens(); drawAir(); mah.draw(); for (const q of replies) for (const w of q.words) draw(w); }
  });
  if (!quiet.matches) enter(section, { way: 'thrown', place: () => ({ x: pro.x, y: pro.top(), s: mah.s, floor: pro.top() }), done: arrive });

  /* ---------- the hand: him, and each Mac answers for itself */
  buttons.forEach((b, i) => b.addEventListener('click', () => ask(i)));
  section.addEventListener('pointermove', e => { const s = section.getBoundingClientRect(); last = [e.clientX - s.left, e.clientY - s.top]; pointer = clock; }, { passive: true });
  for (const m of macs) {
    let down = false; const side = e => clamp((e.clientX - section.getBoundingClientRect().left - m.x) / (m.w / 2 * m.s), -1, 1);
    m.g.addEventListener('pointerdown', e => { down = true; if (quiet.matches) return; m.sag.go((on == m ? m.rest : 0) + m.hitBy(.02) + .004); m.sag.speed += m.hitBy(.35); m.tip.speed += m.rock * side(e) * .8; });
    const up = () => { if (!down) return; down = false; m.sag.go(on == m ? m.rest : 0); }; for (const k of ['pointerup', 'pointercancel', 'pointerleave']) m.g.addEventListener(k, up);
    m.g.addEventListener('click', () => { if (m != air) { ask(m == mini ? ROOM : asked == PAST ? MOST : PAST); return; } if (quiet.matches) return; pop(); air.lit.go(.5, .08); mah.cue(300, () => air.lit.go(0, .7)); const w = replies[ROOM].why.find(w => w.mac == air && w.mode == 'rest'); if (w) w.sq.speed -= 5; if (!job && here) { mah.look(-15, 5); pointer = clock; } });
  }
  front.addEventListener('click', () => { if (!job && here && !quiet.matches && !mah.air) { const at = on; on = null; at.hit(.3); at.sag.go(0); mah.hop(() => at.x, () => at.top(), { h: 64 * mah.s, wait: 90, eyes: false, land: () => { on = at; at.sag.go(at.rest); at.hit(1); } }); mah.cue(130, () => mah.rot.go(9, .2)); mah.cue(320, () => mah.rot.go(0, .24)); } });
};
