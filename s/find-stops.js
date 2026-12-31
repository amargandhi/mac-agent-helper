/* What stopped them (find.js, the third try). He stamps on the year. What went well sinks into the ground, every chat that was stopped flies onto one of four heaps:
   one block, one chat. The number stands on its heap and he sits on the number you chose, first on the one a person can do something about.
   Touch a heap: he hops over, a chat jumps out of it, and what got it going again stands there. */
import { Spring, clamp, mix, n, quiet, chance } from '../kit/mah.js';
import { t as word } from '../kit/words.js';
const G = 3200, ORDER = ['Going in circles', 'Stopped by error', 'Allowance all used', 'Waiting for you'], TALL = .715, PROJECTS = ['weather', 'recipes', 'website', 'renders'], UNDER = 13, OVER = 11; // TALL: the height of a figure for its font size. UNDER, OVER: the air between heap and number, number and him

export default ({ section, field, mah, all, why, name, tokens, projects, show }) => {
  const r = chance(17), box = document.createElement('div'); box.className = 'find-heaps'; box.setAttribute('role', 'group'); box.setAttribute('aria-label', name); box.hidden = true; field.after(box);
  const key = document.createElement('p'); key.className = 'find-key'; for (const p of projects) { const k = document.createElement('span'), d = document.createElement('i'); d.className = 'dot'; d.style.background = `var(--${p.c})`; k.append(d, word(p.name)); key.append(k); }
  let w = 0, ground = 0, s = 1, roof = 0, clear = 0, cw = 26, ch = 13, fig = 60, sinking = [], t = 0, at = -1, away = false, down = false, dive = null, theta = 0;
  const api = { on: false }, H = ORDER.map((k, i) => {
    const e = document.createElement('button'), b = document.createElement('b'), l = document.createElement('span'), mine = all.filter(q => q.c.result == k); e.type = 'button'; l.textContent = word(k); const m = document.createElement('small'), sum = mine.reduce((t, q) => t + q.c.tokens, 0); m.textContent = word('{n} tokens', { n: sum >= 1000 ? (sum / 1000).toFixed(1) + 'B' : Math.round(sum) + 'M' }); l.append(m); e.append(b, ' ', l); box.append(e); e.onclick = () => choose(i);
    e.addEventListener('pointerenter', ev => { if (ev.pointerType == 'mouse' && i != at && api.on && !mah.air) mah.lookAt(H[i].x, seat(i)); }); e.addEventListener('pointerleave', () => { if (!mah.air) mah.look(0, 0, .2); });
    return { k, e, b, mine, x: 0, top: 1, now: 0, got: 0, cells: [], blocks: [], sq: new Spring(1, .3, .42), num: new Spring(1, .3, .4), split: new Spring(0, .1, .9), drop: new Spring(0, .3, .34), y: new Spring(0, .26, .6), chat: mine.find(q => q.c.title == why[k].title && q.c.a == (why[k].by || 'claude')) || mine.find(q => q.c.title == why[k].title) || mine[0] };
  });

  box.append(key);
  // head first: his drawing turned about its middle, only while he dives here
  const upright = mah.draw; mah.draw = function () { upright.call(this); if (theta) this.g.setAttribute('transform', `translate(${n(this.x)} ${n(this.y)}) scale(${n(this.s)}) rotate(${n(theta)} 0 -88)`); };

  /* The heaps are as large as the place allows: a is how steep they are. In layers, one for each project. */
  const layout = () => {
    const small = w < 700, wide = small ? w - 24 : Math.min(w * .915, 1400), gap = clamp(w * .045, 8, 80), root = H.map(h => Math.sqrt(h.mine.length)), him = 172 * s; fig = clamp(w * .05, 36, 84); let a = small ? 1.6 : 1.25;
    do { a -= .05; cw = clamp((wide - gap * 3) / root.reduce((p, q) => p + Math.ceil(q / (a * .74)), 0), 4, 56); ch = cw * (small ? .62 : .5); } while (a > .25 && !root.every((q, i) => Math.ceil(a * q) * ch + fig * TALL + him < ground - (small ? Math.max(clear, roof) : i >= 2 ? clear : roof) - 4 - UNDER - OVER));
    const cols = root.map(q => Math.ceil(q / (a * .74))); let x = (w - cols.reduce((p, q) => p + q * cw, 0) - gap * 3) / 2;
    H.forEach((h, i) => {
      const N = cols[i], c = Array(N).fill(0), like = c.map((_, j) => a * root[i] * (1 - Math.abs((j + .5) / N * 2 - 1) ** 2.3) ** .8 + r() * .5);
      for (let q = 0; q < h.mine.length; q++) { let best = 0; for (let j = 1; j < N; j++) if (like[j] - c[j] > like[best] - c[best]) best = j; c[best]++; }
      h.x = x + N * cw / 2; const half = fig * .3 * String(h.mine.length).length / cw; h.top = Math.max(...c.slice(Math.floor(N / 2 - half), Math.ceil(N / 2 + half))); x += N * cw + gap;
      h.cells = c.flatMap((m, j) => Array.from({ length: m }, (_, row) => ({ row, x: (j + .5) * cw - N * cw / 2 + (r() - .5) * 2.4, tilt: (r() - .5) * 7 }))).sort((p, q) => p.row - q.row || Math.abs(p.x) - Math.abs(q.x)); h.blocks.forEach((q, j) => { q.cell = h.cells[j]; });
      const e = Math.max(N * cw, small ? 88 : 150); h.e.style.left = n(h.x - e / 2) + 'px'; h.e.style.width = n(e) + 'px'; h.off = ground - h.top * ch - fig * TALL - UNDER - OVER; h.e.style.top = n(h.off) + 'px';
    });
    box.style.top = field.offsetTop + 'px'; box.style.height = ground + 'px'; box.style.setProperty('--fig', fig + 'px');
  };
  const high = h => h.full ? h.top * ch * h.sq.v : h.y.v, seat = i => ground - high(H[i]) - UNDER - fig * TALL * clamp(H[i].num.v, .5, 1.3) - OVER;
  const place = (q, h) => [h.x + q.cell.x, ground - (q.cell.row + .5) * ch * h.sq.v, cw - (cw > 14 ? 3 : 2), ch - (ch > 9 ? 3 : 1.6)];

  const on = i => clamp(H[i].x, 100 * s + 8, w - 100 * s - 8); // all of him on the page
  /* He is on it: the heap gives, the number too, and one chat jumps out. */
  const press = i => H.forEach((h, j) => h.e.setAttribute('aria-pressed', j == i));
  const tell = (i, calm) => show(H[i].chat, why[H[i].k], calm ? null : [H[i].x + 44 * s, seat(i) + fig * TALL, cw * 1.6, ch * 1.6]);
  const land = i => { const h = H[i]; h.sq.speed -= 2.1; h.num.speed -= 5; mah.lastG = seat(i); mah.vy = 0; mah.flying = 0; mah.look(0, 0, .2); down = true; if (!h.told) tell(i); h.told = true; };
  const go = (i, wait, up = clamp(Math.abs(H[i].x - mah.x) * .13, 40 * s, 120 * s)) => {
    at = i; press(i); down = false; mah.drop(); mah.rot.go(0); mah.open.go(1, .1); const y0 = mah.y, y1 = seat(i), rise = Math.max(0, y0 - y1) + up, T = Math.sqrt(2 * rise / G) + Math.sqrt(2 * (rise + y1 - y0) / G);
    mah.hop(on(i), () => seat(i), { h: G * T * T / 8, T, wait, land: () => land(i) });
  };
  const choose = i => {
    if (away) return; const same = i == at; if (!same) H[i].told = false; if (quiet.matches) { at = i; press(i); down = true; mah.x = on(i); mah.y = seat(i); tell(i, true); return; }
    if (!mah.air) { go(i, 170, same ? 46 * s : undefined); return; }
    if (!same) { const a = mah.air; at = i; press(i); Object.assign(a, { x0: mah.x, y0: mah.y, x1: on(i), y1: () => seat(i), h: 12 * s, t: 0, T: clamp(Math.abs(H[i].x - mah.x) / 1500, .25, .55), land: () => land(i) }); } // in the air already: he turns
  };

  /* seen: what of the year stands on the screen now, [block, x, y, width, height, colour] */
  api.enter = (seen, colours) => {
    api.on = true; away = down = false; t = 0; at = -1; box.hidden = false; section.classList.add('find-piled'); const here = new Map(seen.map(q => [q[0], q])); layout();
    for (const h of H) {
      Object.assign(h, { told: false, now: 0, got: 0, full: false }); h.sq.set(1); h.num.set(1); h.y.set(0); const first = h == H[0];
      h.blocks = [...h.mine].sort((p, q) => PROJECTS.indexOf(p.c.p.c) - PROJECTS.indexOf(q.c.p.c) || here.has(q) - here.has(p)).map((b, j, l) => {
        const v = here.get(b), left = r() > clamp(h.x / w, .2, .8);
        return { fill: colours[b.c.p.c], cell: h.cells[j], x0: v ? v[1] + v[3] / 2 : left ? -40 : w + 40, y0: v ? v[2] + v[4] / 2 : ground - (30 + r() * 120) * s, w0: v ? v[3] : cw, h0: v ? v[4] : ch, here: !!v, up: (60 + r() * 90) * Math.max(.7, s), wait: .3 + j / l.length * (first ? .34 : .85) + r() * .07, T: .42 + r() * .16, spin: (r() - .5) * 500, p: 0 };
      });
    }
    if (quiet.matches) { for (const h of H) { for (const q of h.blocks) q.p = 1; h.now = h.top; h.got = h.mine.length; h.full = true; } choose(0); return; }
    sinking = seen.filter(q => q[0].stop < 0).map(q => ({ x: q[1], y: q[2], w: q[3], h: q[4], fill: q[5], wait: .3 + Math.abs(q[1] - mah.x) / w * .3, v: 0, o: 0 }));
    // the stamp that does it, then in one great arc onto the first heap
    mah.vy = 0; mah.drop(); mah.air = null; mah.open.go(1, .1); mah.look(0, 13, .1); if (mah.y > ground + 4) { t = .3; go(0, 0, 150 * s); return; }
    mah.hop(mah.x, mah.y, { h: 56 * s, T: .2, wait: 90, eyes: false, land: () => { mah.look(0, 13); mah.cue(40, () => go(0, 120, 90 * s)); } });
  };
  api.leave = () => {
    if (!api.on) return; api.on = false; at = -1; dive = null; theta = 0; section.classList.remove('find-piled'); box.hidden = true; mah.drop(); mah.air = null; mah.g.style.display = ''; mah.vy = 0; mah.flying = 0; for (const [k, v] of [['open', 1], ['rot', 0], ['lrot', 0], ['gap', 0], ['sy', 1]]) mah[k].go(v, .2);
    for (const h of H) { if (!quiet.matches) for (const q of h.blocks) if (q.p > 0) { const [x, y, W, K] = q.at || place(q, h); sinking.push({ x: x - W / 2, y: y - K / 2, w: W, h: K, fill: q.fill, wait: r() * .12, v: 0, o: 0 }); } h.blocks = []; }
  };
  /* Off to the next section, and back. A look down, a crouch, a half turn in the air and head first into the heap: number and blocks go aside for him and fall back behind him.
     Back again he bursts out through the top of it. */
  const DEEP = () => ground + 196 * s;
  api.away = () => {
    if (away) return; away = true; mah.drop(); mah.air = null; mah.vy = 0; if (at < 0) at = 0; mah.look(0, 14, .08); mah.cue(50, () => { mah.sy.go(.74, .13, .9); mah.gap.go(-14, .12, .9); H[at].num.go(.9, .12); });
    mah.cue(180, () => { H[at].num.go(1, .3); H[at].num.speed += 2; dive = { v: -Math.sqrt(2 * G * 34 * s), dir: at >= 2 ? -1 : 1, t: 0 }; dive.T = -dive.v / G + .12; mah.sy.go(1.15, .12, .8); mah.gap.go(8, .14); mah.wide.go(1.12, .12); });
  };
  api.back = () => {
    if (!away) return; away = false; down = false; const i = at = Math.max(0, at); mah.drop(); mah.air = null; theta = 0; mah.g.style.display = ''; mah.x = on(i); mah.y = Math.max(mah.y, ground); mah.open.go(1, .1); mah.look(0, -14, .1); mah.sy.go(1.15, .12); mah.gap.go(10, .14);
    dive = { up: true, v: -Math.sqrt(2 * G * (mah.y - seat(i) + 68 * s)) };
  };
  const diving = dt => {
    const q = dive; if (!q) return; q.v += G * dt; mah.y += q.v * dt; mah.x += (on(at) - mah.x) * Math.min(1, dt * 14);
    if (!q.up) { q.t += dt; const p = clamp(q.t / q.T); theta = q.dir * 180 * p * p * (3 - 2 * p); if (mah.y >= DEEP()) { dive = null; theta = 0; mah.wide.set(1); mah.sy.set(1); mah.gap.set(0); mah.g.style.display = 'none'; } return; }
    if (q.v > 0 && mah.y >= seat(at)) { dive = null; mah.y = seat(at); mah.landed(1.1, 0); land(at); }
  };
  // how far a thing at height y has to go aside for him, 0 or 1: open just before he is there, shut as soon as he has passed
  const aside = y => +(!!dive && y > mah.y - 196 * s && y < mah.y + 26 * s && mah.y > seat(at) + 8);
  let last = ''; api.size = (W, g, S, top, side) => {
    const all_ = [W, g, S].join(); if (api.on && all_ == last) return; last = all_;    w = W; ground = g; s = S; roof = top; clear = side; if (!api.on) return; layout(); if (!quiet.matches) { t = 9; for (const h of H) for (const q of h.blocks) q.p = 1; }
    if (!away && at >= 0) { const l = mah.air?.land; mah.air = null; mah.x = on(at); mah.y = seat(at); l?.(); }
  };
  api.step = dt => {
    for (const q of sinking) { q.wait -= dt; if (q.wait < 0) { q.v += 3400 * dt; q.o += q.v * dt; } } if (sinking.length) sinking = sinking.filter(q => q.y + q.o < ground + 4); if (!api.on) return; t += dt;
    for (const h of H) {
      let got = 0, row = 0; for (const q of h.blocks) { if (q.p < 1 && t > q.wait) { q.p = Math.min(1, (t - q.wait) / q.T); if (q.p == 1) h.sq.speed -= .11; } if (q.p == 1) { got++; row = Math.max(row, q.cell.row + 1); } }
      h.sq.step(dt); h.num.step(dt); h.got = got; h.y.go(Math.min(row, h.top) * ch * h.sq.v).step(dt); if (!h.full && got == h.blocks.length && Math.abs(h.y.v - h.top * ch * h.sq.v) < 1) h.full = true;
    }
    diving(dt);
    for (const h of H) { // number and blocks aside, and back with a bounce
      const mine = h == H[at], num = mine ? aside(seat(at) + fig * TALL * .6) : 0; if (num != h.split.to) { h.split.go(num, num ? .1 : .3, num ? .9 : .55); if (num) h.drop.speed += 460; } if (h.split.to || Math.abs(h.split.v) + Math.abs(h.split.speed) > .001) h.split.step(dt); if (Math.abs(h.drop.v) + Math.abs(h.drop.speed) > .1) h.drop.step(dt);
      for (const q of h.blocks) { const o = mine && (dive || q.o?.v) && Math.abs(q.cell.x) < 210 * s ? aside(ground - (q.cell.row + .5) * ch) : 0; if (!q.o) { if (!o) continue; q.o = new Spring(0, .1, .9); } if (o != q.o.to) q.o.go(o, o ? .09 : .3 + .1 * Math.abs(Math.sin(q.cell.x)), o ? .9 : .42); q.o.step(dt); if (!o && Math.abs(q.o.v) + Math.abs(q.o.speed) < .004) q.o = null; }
    }
    if (!mah.air && down && !away) { mah.x = on(at); mah.ride(dt, seat(at), 0, 0, k => { H[at].num.speed -= 2 * k; }); }
  };
  const one = (c, x, y, W, K, turn, fill) => { c.fillStyle = fill; c.save(); c.translate(x, y); if (turn) c.rotate(turn * Math.PI / 180); c.beginPath(); c.roundRect(-W / 2, -K / 2, W, K, Math.min(6, K / 2.3, W / 2.3)); c.fill(); c.restore(); };
  api.draw = c => {
    if (sinking.length) { c.save(); c.beginPath(); c.rect(0, -400, w, ground + 401.5); c.clip(); for (const q of sinking) one(c, q.x + q.w / 2, q.y + q.o + q.h / 2, q.w, q.h, 0, q.fill); c.restore(); } if (!api.on) return;
    for (const h of H) for (const q of h.blocks) {
      if (!q.p && !q.here) continue; const [x, y, W, K] = place(q, h); if (q.p == 1) {
        q.at = null; const o = q.o?.v || 0; if (!o) { one(c, x, y, W, K, q.cell.tilt, q.fill); continue; }
        const d = q.cell.x || .1, go = Math.sign(d) * Math.max(0, 108 * s + cw / 2 - Math.abs(d) * .45); one(c, x + go * o, Math.min(ground - K / 2, y - Math.abs(o) * (10 + 16 * Math.abs(Math.sin(d * 7))) * s * 1.6), W, K, q.cell.tilt + Math.sign(d) * o * 24, q.fill); continue; // pushed out and up a little, tipped outwards
      }
      const p = q.p, e = clamp(p * 1.6); q.at = [mix(q.x0, x, p), mix(q.y0, y, p) - 4 * q.up * p * (1 - p), mix(q.w0, W, e), mix(q.h0, K, e)]; one(c, ...q.at, q.spin * p * (1 - p) + q.cell.tilt * p, q.fill);
    }
    for (const h of H) { const text = String(h.got), k = clamp(h.num.v, .5, 1.3), y = `translateY(${n(ground - high(h) - UNDER - fig * TALL - h.off + h.drop.v)}px) scale(${n(2 - k)},${n(k)})`; if (h.b.textContent != text) { h.b.replaceChildren(...[...text].map(x => { const e = document.createElement('i'); e.textContent = x; return e; })); h.e.classList.toggle('on', !!h.got); } if (h.b.last != y) h.b.style.transform = h.b.last = y; const o = n(h.split.v); if (o != h.was) { h.was = o; [...h.b.children].forEach((e, i, l) => { const d = i < l.length / 2 ? -1 : 1; e.style.transform = o ? `translate(${n(d * o * (112 * s - fig * .1))}px, ${n(-Math.abs(o) * 6)}px) rotate(${n(d * o * 14)}deg)` : ''; }); } }
  };
  return api;
};
