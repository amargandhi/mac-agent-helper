/* 8. The small extras: one night, one Mac, one moon, and three things he does there.
   Keep awake: the lid droops, he gets under it and holds it up until the sun is there.
   Speed tests: he runs rings round the Mac and the figures race up.
   VPN: he stamps a tunnel out of the ground. The two apps you chose go through it, the others take the open road. Touch one and it changes its way.
   One unit is 1 px at u = 1. The Mac's own unit is k. Everything on the land has a depth: lower is nearer. */
import { Mah, Spring, el, toy, clamp, mix, n, quiet, chance, RAD } from '../kit/mah.js';
import enter from '../kit/enter.js';

const ease = p => p * p * (3 - 2 * p), part = (v, a, b) => ease(clamp((v - a) / (b - a)));
const DOWN = 612, UP = 104, ORDER = ['awake', 'speed', 'vpn'];

// A four-sided shape with round corners. The lid is one: it gets wider at the top as it comes towards us.
const quad = (p, r) => p.map((c, i) => {
  const a = p[(i + 3) % 4], b = p[(i + 1) % 4], to = q => { const d = Math.hypot(q[0] - c[0], q[1] - c[1]) || 1, f = Math.min(r, d / 2) / d; return `${n(c[0] + (q[0] - c[0]) * f)} ${n(c[1] + (q[1] - c[1]) * f)}`; };
  return `${i ? 'L' : 'M'}${to(a)}Q${n(c[0])} ${n(c[1])} ${to(b)}`;
}).join('') + 'Z';

export default section => {
  const svg = section.querySelector('#extras-scene'), box = section.querySelector('.scene'), wrap = section.querySelector('.wrap'), skyBox = section.querySelector('.sky'), chips = [...skyBox.querySelectorAll('button')], told = [...section.querySelectorAll('.told p')];
  svg.replaceChildren();
  const defs = el('defs', {}, svg), shape = (tag, cls, parent, at = {}) => el(tag, { class: cls, ...at }, parent);
  const glass = el('path', {}, el('clipPath', { id: 'extras-glass' }, defs)), wipe = el('path', {}, el('clipPath', { id: 'extras-wipe' }, defs));
  const set = el('g', {}, svg), front = el('g', {}, svg);

  /* ---- the place */
  const stars = el('g', {}, set), r = chance(83), STARS = Array.from({ length: 26 }, () => [r(), r(), mix(1.3, 2.9, r())]);
  const starEls = STARS.map(() => shape('circle', 'star', stars));
  const moon = shape('g', 'moon touch', set), moonDisc = el('circle', {}, moon), craters = [[-.34, -.2, .2], [.3, .3, .27], [.12, -.48, .11]].map(c => [c, shape('circle', 'crater', moon)]);
  // The morning: three flat bands come up behind the hill, and of the sun only a slice over the lid.
  const bands = ['dawn-1', 'dawn-2', 'dawn-3'].map((c, i) => { const e = shape('path', c, set); if (!i) set.append(moon); return e; }), sun = shape('circle', 'sun', set);
  const land = shape('path', 'land touch', set), line = shape('path', 'start', set);
  const behind = el('g', {}, set);
  /* ---- the Mac, in its own unit: 236 wide, 140 high, the middle of its foot at 0 0 */
  const mac = shape('g', 'touch', set), lidG = el('g', {}, mac), back = shape('path', 'case', lidG), dark = shape('path', 'off', lidG), bright = shape('path', 'on', lidG), view = el('g', { 'clip-path': 'url(#extras-glass)' }, lidG), pages = el('g', {}, view), notch = shape('path', 'case', lidG);
  shape('rect', 'deck', mac, { x: -118, y: -18, width: 236, height: 18, rx: 9 }); shape('rect', 'lip', mac, { x: -22, y: -18, width: 44, height: 6, rx: 3 });
  const page = ORDER.map(() => el('g', {}, pages));
  // Keep awake: a chat that goes on being written. [x, y, width, class]
  const ROWS = [[8, -112, 66, 'said'], [-74, -86, 52, 'ink'], [-18, -86, 30, 'pale'], [-74, -73, 34, 'pale'], [-36, -73, 58, 'ink'], [-74, -60, 74, 'ink'], [-74, -47, 26, 'ink'], [-44, -47, 48, 'pale'], [-74, -34, 60, 'ink']];
  const rows = ROWS.map(([x, y, , c]) => shape('rect', c, page[0], { x, y, height: c == 'said' ? 17 : 6.5, rx: c == 'said' ? 8.5 : 3.25 }));
  const tick = el('g', {}, page[0]); shape('circle', 'said', tick, { r: 12 }); shape('path', 'tick', tick, { d: 'M-5.2 .4L-1.6 4L5.4 -3.8' });
  // Speed tests: down and up.
  const figs = [-41, 41].map((x, i) => { shape('path', 'way', page[1], { d: i ? `M${x} -106V-120M${x - 6} -114.500L${x} -120.500L${x + 6} -114.500` : `M${x} -120V-106M${x - 6} -111.500L${x} -105.500L${x + 6} -111.500` }); shape('text', 'unit', page[1], { x, y: -47 }).textContent = 'Mbps'; return shape('text', 'fig', page[1], { x, y: -65 }); });
  // VPN: four apps. The chosen ones have a mark, and what they send takes the tunnel.
  const APPS = [['recipes', 0], ['website', 1], ['weather', 0], ['renders', 1]].map(([c, vpn], i) => {
    const tile = el('g', {}, page[2]), at = [i % 2 ? 24 : -24, i > 1 ? -55 : -100]; shape('rect', c, tile, { x: -18, y: -18, width: 36, height: 36, rx: 10 }); const badge = el('g', {}, tile); shape('circle', 'ring', badge, { r: 10.5 }); shape('circle', 'tun', badge, { r: 8.5 }); shape('path', 'tick', badge, { d: 'M-3.6 .3L-1.1 2.8L3.8 -2.6' });
    return { i, c, vpn: !!vpn, tile, at, badge, seen: new Spring(0, .3, .5), hop: new Spring(0, .3, .4), out: false, x: 0, y: 0, sq: new Spring(1, .3, .45), fly: null, sx: new Spring(0, .5, .9) };
  });
  const road = shape('rect', 'road', set), tube = el('g', {}, set), tubeBack = shape('rect', 'tube', tube), mouth = shape('ellipse', 'mouth', tube), inTube = el('g', {}, tube), shine = shape('rect', 'shine', tube), rim = shape('path', 'hoop', tube), outside = el('g', {}, set);
  for (const b of APPS) { b.g = el('g', { class: 'touch app' }, outside); el('rect', { x: -34, y: -58, width: 68, height: 68, fill: 'transparent' }, b.g); shape('rect', b.c, b.g, { x: -23, y: -46, width: 46, height: 46, rx: 13 }); shape('rect', 'mark', b.g, { x: -11, y: -31, width: 22, height: 5, rx: 2.5 }); shape('rect', 'mark', b.g, { x: -11, y: -21, width: 13, height: 5, rx: 2.5 }); }

  const mah = new Mah(front, 1, 81); mah.g.classList.add('touch'); let layer = front;
  const lid = new Spring(0, .5, .6), roll = new Spring(0, .5, .22), press = new Spring(1, .3, .4), macY = new Spring(0, .3, .5), tun = new Spring(0, .42, .62), slide = new Spring(0, .5, .9), done = new Spring(0, .36, .5), mark = new Spring(0, .3, .6), shown = new Spring(0, .2), up = new Spring(0, .9, .72);
  const springs = [lid, roll, press, macY, tun, slide, done, mark, shown, up];

  let w = 1000, h = 800, u = 1, k = 1.9, cx = 500, F = 700, hz = 480, low = false, tight = false, textB = 300, textT = 80, mouthX = 700, tubeX = 900, moonR = 50, reach = 340;
  let mode = 'awake', acting = false, met = false, lidMode = 'spring', lidV = 0, onBase = false, run = null, work = 0, day = .24, fig = [0, 0], pull = null, tweens = [], side = -1, turn = 0, near = 0, onTube = false, coming = !quiet.matches, over = false, writing = false;

  const at = (ms, fn) => mah.cue(ms, fn);
  const tween = (ms, fn) => tweens.push({ t: 0, ms, fn });
  const depth = y => u * (1 + (y - F) / u * .0012);
  const spot = (d = side) => [tight ? cx + 118 * k + 60 * u : cx + d * reach, F + (tight ? 46 : 34) * u]; // where he rests: beside the Mac, a little nearer to us
  const tubeTop = () => F - 122 * u * tun.v;
  const baseTop = () => F + macY.v - 18 * k * press.v;
  const headTop = () => mah.y - mah.s * (36 + mah.gap.v + 120 * clamp(mah.sy.v, .7, 1.25) + 58 * Math.abs(Math.sin(mah.rot.v * RAD)));
  const underLid = () => Math.acos(clamp(((F + macY.v - headTop()) / k - 14) / 116, .2, 1)) / RAD; // the angle at which the lid's edge lies on his head
  const hop = (x, y, o = {}) => { onBase = onTube = false; over = !!o.over; mah.hop(x, y, { h: 70 * u, ...o }); };
  const watch = (x, y) => mah.lookAt(x, y);
  const thump = (f, d = 0) => { press.speed -= 1.6 * f; roll.speed += 60 * d * f; };

  /* ---- his three acts. Every time is in ms from the press of the button. */
  const acts = {
    awake() {
      const from = Math.sign(mah.x - cx) || -1; side = from;
      work = 0; writing = true; done.go(0, .15); slide.go(0); if (day > .3) { const d0 = day; tween(420, p => { day = mix(d0, .24, ease(p)); }); }
      // the lid gets tired. He sees it, waits a moment to be sure, and goes
      at(120, () => lid.go(13, .5, .8)); at(300, () => watch(cx, F - 130 * k)); at(470, () => { lid.go(24, .26, .45); mah.wide.go(1.16, .12); mah.gap.go(9, .2); mah.rot.go(-5 * -from, .2); });
      at(620, () => { mah.wide.go(1, .3); hop(cx, () => baseTop(), { h: 104 * u, wait: 150, over: true, land() { onBase = true; thump(1); mah.look(0, -13, .1); } }); });
      at(1010, () => { lidMode = 'fall'; lidV = 20; });
      this.held = () => { // it lies on his head
        mah.busyMouth = true; mah.sy.speed -= 6; mah.gap.speed -= 330; roll.speed += 24; mah.open.go(.05, .07);
        at(70, () => { mah.sy.go(.86, .2, .8); mah.gap.go(-12, .2, .8); });
        at(300, () => { mah.open.go(1, .12); mah.look(0, -14, .1); mah.gap.go(43, .5, .62); mah.sy.go(1.05, .4, .7); }); // up it goes: his line stays, his head rises
        at(420, () => { const d0 = day; tween(2700, p => { day = mix(d0, 1, p < .5 ? .5 * Math.pow(2 * p, 1.35) : 1 - .5 * Math.pow(2 - 2 * p, 1.35)); }); });
        at(760, () => { mah.look(0, 0, .2); mah.sy.go(1, .4); });
        at(980, () => { mah.open.go(.5, .5); mah.gap.go(22, .8, 1); mah.rot.go(4, .8, 1); mah.look(3, 5, .5); });  // one
        at(1330, () => { mah.open.go(.2, .4); mah.gap.go(9, .5, 1); mah.rot.go(8, .5, 1); mah.look(5, 9, .4); });
        at(1640, () => { mah.open.go(1, .07); mah.wide.go(1.24, .1); mah.gap.go(50, .22, .55); mah.rot.go(-2, .2, .7); mah.look(0, -3, .08); roll.speed -= 26; }); // caught himself
        at(1860, () => { mah.wide.go(1, .3); mah.rot.go(0, .3); mah.look(-9, 0, .12); }); at(2040, () => mah.look(8, 1, .12));
        at(2200, () => { mah.open.go(.42, .45); mah.look(-2, 6, .4); mah.gap.go(17, .8, 1); mah.rot.go(-5, .8, 1); });  // two
        at(2520, () => { mah.open.go(.1, .4); mah.gap.go(3, .5, 1); mah.rot.go(-9, .5, 1); });
        at(2860, () => { mah.open.go(.6, .2); mah.look(-6, -6, .2); mah.rot.go(-4, .3); });                        // something warm
        at(3050, () => { mah.open.go(1, .1); mah.wide.go(1.14, .14); mah.look(0, -14, .1); mah.rot.go(0, .24); });
        at(3230, () => { mah.sy.go(.84, .18, .9); mah.gap.go(-12, .18, .9); mah.wide.go(1, .2); });
        at(3400, () => { mah.sy.go(1.16, .13, .7); mah.gap.go(66, .13, .8); });
        at(3490, () => { lidMode = 'spring'; lid.set(underLid()); lid.speed = -330; lid.go(0, .46, .5); done.go(1, .4, .5); mah.busyMouth = false; mah.gap.go(0, .3, .5); mah.sy.go(1, .3, .5); });
        at(3780, () => { const s = spot(); hop(s[0], s[1], { h: 84 * u, wait: 130, over: true, land() { at(150, () => { mah.look(0, 0, .12); mah.joy(2, 44); }); at(1250, rest); } }); thump(.7); });
      };
    },
    speed() {
      side = -1; slide.go(1); fig = [0, 0]; const q0 = (tight ? 30 : 150) * RAD, a = (tight ? spot()[0] - cx : reach) / .866, b = 62 * u, cy = F + 2 * u, on = q => [cx + a * Math.cos(q), cy + b * Math.sin(q)], p0 = on(q0);
      { const d0 = day; tween(500, p => { day = mix(d0, .4, ease(p)); }); }
      const away = Math.hypot(mah.x - p0[0], mah.y - p0[1]) > 24 * u, t0 = away ? 560 : 160;
      if (away) hop(p0[0], p0[1], { h: 64 * u, wait: 130, land: () => mark.go(1, .3, .55) }); else { mah.hop(p0[0], p0[1], { h: 20 * u, wait: 60, eyes: false, land: () => mark.go(1, .3, .55) }); }
      at(t0 + 60, () => mah.look(15, 1, .1)); at(t0 + 150, () => { mah.sy.go(.8, .22, .85); mah.gap.go(-14, .2, .9); mah.rot.go(9, .24); mah.lrot.go(0); });
      for (const [i, d] of [[0, -9], [1, 8], [2, -7], [3, 0]]) at(t0 + 330 + i * 75, () => mah.dx.go(d, .09, .8));             // the wriggle
      at(t0 + 620, () => { mah.rot.go(-7, .1); mah.sy.go(.74, .1); });
      const LAPS = 3, END = 30 * RAD, ALL = (tight ? 2 : LAPS) * 2 * Math.PI + q0 - END, OMEGA = 11.4;
      at(t0 + 700, () => { mah.dx.go(0); mah.sy.go(1.1, .12, .7); run = { t: 0, q: 0, v: 0, ph: 0, step(dt) {
        const left = ALL - run.q; run.t += dt; if (!run.skid && left < 1.75) { run.skid = 1; run.v0 = run.v; mah.look(4, 0, .1); }
        if (run.skid) { run.v = Math.max(0, run.v - run.v0 * run.v0 / 2 / 1.72 * dt); if (run.v < .12 || left <= 0) { stop(); return; } } else run.v = Math.min(OMEGA, run.v + (run.t < .5 ? 13 : 9) * dt);
        run.q += run.v * dt; const q = q0 - run.q, [x, y] = on(q), vx = a * Math.sin(q) * run.v, was = mah.x; mah.x = x; mah.vx = vx;
        const f = clamp(vx / (900 * u), -1, 1), hurry = clamp(run.v / OMEGA);
        if (run.skid) { mah.y = y; const g = run.v / run.v0; mah.rot.go(-17 * g - 2, .14, .8); mah.lrot.go(-10 * g, .12, .8); mah.gap.go(13 * g, .16); mah.sy.go(.94, .2); }
        else { run.ph += Math.hypot(vx, b * run.v) * dt / (92 * u) * mix(1.5, .8, hurry); const s = Math.sin(run.ph * Math.PI); mah.y = y - Math.abs(s) * 17 * u; mah.lrot.go(8 * Math.cos(run.ph * Math.PI) * (f || .3), .06, .9); mah.rot.go(17 * f + 3 * s, .13, .8); mah.gap.go(3 + 9 * Math.abs(s), .09, .9); mah.sy.go(1.02 + .04 * Math.abs(s), .1); mah.look(16 * f, 1, .08); }
        run.ground = y; if ((was - cx) * (x - cx) < 0) { roll.speed += (y > F ? 26 : -20) * hurry; press.speed -= .35 * hurry; }
        const p = clamp(run.q / ALL), shake = (Math.sin(run.t * 47) + Math.sin(run.t * 31)) * .5; fig[0] = DOWN * Math.pow(clamp(p / .62), .8) * (p < .6 ? 1 + .035 * shake : 1); fig[1] = UP * Math.pow(clamp((p - .5) / .47), .8) * (p > .5 && p < .95 ? 1 + .05 * shake : 1);
      } }; });
      const stop = () => { run = null; side = 1; fig = [DOWN, UP]; mah.vx = 0; mah.y = on(END)[1]; mah.lrot.go(0, .16, .7); mah.rot.go(11, .15, .6); mah.gap.go(-7, .13); mah.sy.go(.9, .12); thump(.3);
        at(130, () => { mah.rot.go(0, .4, .5); mah.gap.go(0, .34, .5); mah.sy.go(1, .34, .5); }); at(330, () => watch(cx - 10 * u, F - 95 * k)); at(620, () => mah.blink()); at(900, () => { mah.look(0, 0, .14); mark.go(0, .2); mah.joy(1, 50); }); at(1500, rest); };
    },
    vpn() {
      side = 1; slide.go(2); { const d0 = day; tween(620, p => { day = mix(d0, .52, ease(p)); }); }
      for (const b of APPS) { if (b.out) b.out = false; b.fly = null; b.seen.go(0, .15, 1); } const again = onTube && Math.abs(mah.x - tubeX) < 30 * u, up = 96 * u;
      const land = () => { onTube = true; tun.go(1, .4, .5); thump(.9, .4); mah.look(-13, 9, .1); };
      if (again) hop(tubeX, () => tubeTop(), { h: 40 * u, wait: 70, eyes: false, land }); else hop(tubeX, () => tubeTop(), { h: up, wait: 120, over: true, land });
      const T = again ? 420 : 160 + Math.sqrt(8 * up / 3200) * 1000;
      // one after the other they come out of the screen. A nod for each one that is chosen
      APPS.forEach((b, i) => { const t = T + 330 + i * 330; at(t, () => mah.lookAt(cx + b.at[0] * k, F + b.at[1] * k)); if (b.vpn) at(t + 30, () => { b.seen.go(1, .3, .45); mah.gap.go(-13, .1, .9); mah.rot.go(-7, .14); at(110, () => { mah.gap.go(0, .3, .5); mah.rot.go(0, .3, .6); }); }); at(t + 110, () => send(b)); });
      at(T + 2050, () => { mah.look(0, 0, .14); mah.blink(); }); at(T + 2250, () => { const y = mah.y; onTube = false; mah.hop(mah.x, () => tubeTop(), { h: 44 * u, wait: 60, eyes: false, land() { onTube = true; tun.speed -= 3; } }); at(130, () => mah.rot.go(9, .2)); at(320, () => mah.rot.go(0, .3)); }); at(T + 2900, rest);
    }
  };

  /* ---- the four apps on their way. A leap to where the way begins, then on to its place. */
  const slot = b => mix(mouthX + 50 * u, w - Math.max(24, 44 * u), b.i / 3), laneY = b => b.vpn ? F - 14 * u : F + 76 * u;
  const send = b => { b.out = true; b.hop.speed += 90; b.x = cx + b.at[0] * k; b.y = F + b.at[1] * k + 18 * k; b.sq.set(.75); b.sq.go(1); outside.append(b.g); go(b, b.vpn ? mouthX - 4 * u : Math.min(slot(b), mouthX + 40 * u), 60 * u); };
  const go = (b, x1, up) => { const y1 = laneY(b), h = Math.max(0, b.y - y1) + up; b.fly = { x0: b.x, y0: b.y, x1, y1, h, T: Math.sqrt(2 * h / 3200) + Math.sqrt(2 * Math.max(4, y1 - b.y + h) / 3200), t: 0 }; };
  const stepApp = (b, dt) => {
    b.seen.step(dt); b.hop.step(dt); b.sq.step(dt); if (!b.out) return; const f = b.fly;
    if (f) { f.t += dt; const top = f.y0 - f.h, t1 = Math.sqrt(2 * f.h / 3200); b.x = mix(f.x0, f.x1, clamp(f.t / f.T)); b.y = top + 1600 * (f.t - t1) ** 2; b.sq.go(1.08, .14);
      if (f.t >= f.T) { b.fly = null; b.y = f.y1; b.sq.speed -= 7; b.sq.go(1, .3, .45); (b.vpn ? inTube : outside).append(b.g); b.sx.set(b.x); b.sx.speed = (f.x1 - f.x0) / f.T; if (b.vpn) tun.speed -= 1.2; } }
    else { b.sx.go(slot(b)); b.sx.step(dt); b.x = b.sx.v; b.y = laneY(b); }
  };
  const change = b => { // it takes the other way
    b.vpn = !b.vpn; b.seen.go(b.vpn ? 1 : 0, .3, .45); b.hop.speed += 90; if (quiet.matches) { b.x = slot(b); b.y = laneY(b); b.sx.set(b.x); (b.vpn ? inTube : outside).append(b.g); return; }
    outside.append(b.g); go(b, slot(b), (b.vpn ? 40 : 90) * u); if (!acting) { near = mah.t; mah.lookAt(slot(b), laneY(b)); mah.wide.go(1.12, .12); at(260, () => mah.wide.go(1, .3)); }
  };
  APPS.forEach(b => b.g.addEventListener('click', e => { e.stopPropagation(); change(b); }));

  /* ---- starting, stopping, resting */
  const calm = () => { mah.drop(); mah.air = null; tweens = []; run = null; mah.busyMouth = false; mah.sleep(false); mah.vx = 0; mah.nextBlink = mah.t + 1.5; for (const [s, v] of [['gap', 0], ['rot', 0], ['sy', 1], ['lrot', 0], ['dx', 0], ['wide', 1]]) mah[s].go(v, .24, .8); if (lidMode != 'spring' || lid.to) { if (lidMode != 'spring') { lid.set(lid.v); lidMode = 'spring'; } lid.go(0, .34, .6); } onBase = over = false; mark.go(0, .16); };
  const rest = () => { acting = false; };
  const play = () => { calm(); acting = true; if (mode != 'vpn') { tun.go(0, .24, 1); APPS.forEach(b => { b.out = false; b.fly = null; }); } if (mode != 'awake') done.go(1, .2); acts[mode](); };
  // The finished picture, at once: Reduce Motion, and a new size of the page.
  const settle = () => { calm(); acting = false; lid.set(0); side = mode == 'awake' ? -1 : 1; const s = spot(); mah.x = s[0]; mah.y = s[1]; mah.look(0, 0); slide.set(ORDER.indexOf(mode)); work = 1; done.set(1); fig = [DOWN, UP]; mark.set(0); { const on = mode == 'vpn'; tun.set(on ? 1 : 0); onTube = on; if (on) { mah.x = tubeX; mah.y = tubeTop(); } for (const b of APPS) { b.out = on; b.fly = null; b.seen.set(b.vpn ? 1 : 0); b.sq.set(1); b.x = slot(b); b.y = laneY(b); b.sx.set(b.x); (b.vpn ? inTube : outside).append(b.g); } } day = mode == 'awake' ? 1 : mode == 'speed' ? .4 : .52; };
  const film = () => { let any = false; for (const f of section.querySelectorAll('.film')) { const on = f.dataset.piece == mode && !!f.querySelector('mah-motion:not([style])'); f.hidden = !on; any ||= on; } box.style.visibility = any ? 'hidden' : ''; return any; };
  const choose = m => { mode = m; chips.forEach(b => b.setAttribute('aria-pressed', b.dataset.x == m)); told.forEach(p => { p.hidden = p.dataset.x != m; }); const filmed = film(); if (filmed) section.querySelector(`.film[data-piece=${m}] mah-motion`).restart?.(); if (coming) return; quiet.matches || filmed ? settle() : play(); };
  chips.forEach(b => b.addEventListener('click', () => { choose(b.dataset.x); const q = b.getBoundingClientRect(), s = svg.getBoundingClientRect(); if (!quiet.matches && !coming) watch(q.left + q.width / 2 - s.left, q.top + q.height / 2 - s.top); }));
  for (const f of section.querySelectorAll('.film')) new MutationObserver(film).observe(f, { childList: true, subtree: true, attributes: true, attributeFilter: ['style'] }); // a film that is ready takes its act over

  /* ---- touch: him, the Mac, the moon, the land */
  const where = e => { const b = svg.getBoundingClientRect(); return [e.clientX - b.left, e.clientY - b.top]; };
  const busy = () => acting || coming || mah.air || quiet.matches;
  mah.g.addEventListener('click', () => {
    if (quiet.matches || coming) return; if (busy()) { mah.wide.go(1.2, .1); mah.cue(260, () => mah.wide.go(1, .2)); return; }
    acting = true; const c = turn++ % 3; mah.look(0, 0, .08);
    if (onTube) { onTube = false; mah.hop(mah.x, () => tubeTop(), { h: 70 * u, wait: 90, eyes: false, land() { onTube = true; tun.speed -= 4; } }); }
    else if (c == 0) mah.joy(2, 50);
    else if (c == 1) { mah.hop(mah.x, mah.y, { h: 120 * u, wait: 160, eyes: false }); at(330, () => mah.look(0, 13, .1)); at(620, () => mah.look(0, 0, .1)); }
    else { mah.rot.go(-14, .3, .5); mah.look(-8, -3); at(300, () => { mah.rot.go(14, .3, .5); mah.look(8, -3); }); at(620, () => { mah.rot.go(0, .3, .5); mah.look(0, 0); mah.blink(); }); }
    at(1000, rest);
  });
  mac.addEventListener('click', e => {
    if (mode == 'vpn') { const [x, y] = where(e), b = [...APPS].sort((p, q) => Math.hypot(cx + p.at[0] * k - x, F + p.at[1] * k - y) - Math.hypot(cx + q.at[0] * k - x, F + q.at[1] * k - y))[0]; thump(.5); if (b.out) change(b); return; }
    if (busy()) { if (!quiet.matches) roll.speed += 30; return; } acting = true; const d = Math.sign(mah.x - cx) || -1; watch(cx, F - 90 * k);
    if (mode == 'awake') { // shut it, and he stamps it open again
      lidMode = 'fall'; lidV = 90; at(330, () => { mah.wide.go(1.2, .1); mah.rot.go(8 * d, .16); mah.gap.go(9, .16); });
      at(620, () => { mah.wide.go(1, .2); mah.hop(mah.x, mah.y, { h: 66 * u, wait: 130, eyes: false, land() { thump(1); lidMode = 'spring'; lid.set(lid.v); lid.speed = -420; lid.go(0, .5, .45); at(260, () => { mah.look(0, 0); mah.blink(); }); at(520, rest); } }); });
    } else if (mode == 'speed') play();
  });
  land.addEventListener('click', e => {
    if (busy()) return; const [x, y] = where(e); acting = true; const tx = clamp(x, 100 * u, w - 100 * u), ty = clamp(y, F + 20 * u, F + 62 * u), d = Math.abs(tx - mah.x);
    hop(tx, ty, { h: clamp(d * .24, 26 * u, 120 * u), wait: 150, land() { side = tx < cx ? -1 : 1; thump(.4); at(260, () => { mah.look(0, 0); rest(); }); } });
  });
  // The moon is yours: pull it over the sky and the night goes by.
  moon.addEventListener('pointerdown', e => { if (e.button || coming) return; const [x] = where(e); pull = x - moonAt()[0]; tweens = []; if (acting && mode == 'awake') { calm(); rest(); lid.go(0); done.go(1); const s = spot(); if (Math.abs(mah.x - s[0]) > 20) hop(s[0], s[1], { wait: 60 }); } moon.setPointerCapture(e.pointerId); });
  moon.addEventListener('pointermove', e => { if (pull === null) return; const [x] = where(e), [a, b] = sky(); day = clamp((x - pull - a) / (b - a), .12, 1); if (!acting) watch(...moonAt()); });
  const drop = () => { if (pull === null) return; pull = null; if (day > .64 && day < .995) { const d0 = day, d1 = day > .8 ? 1 : .62; tween(500, p => { day = mix(d0, d1, ease(p)); }); } if (!acting && day > .8) { acting = true; mah.joy(2, 44); at(900, rest); } }; moon.addEventListener('pointerup', drop); moon.addEventListener('pointercancel', drop);
  section.addEventListener('pointermove', e => { if (busy() || e.pointerType == 'touch') return; near = mah.t; watch(...where(e)); }, { passive: true });

  /* ---- numbers that follow from the time of night */
  // It is large and low. While the VPN is shown it stands behind him, so that a black lid is seen against it, and when he brings the night it comes down with him.
  const sky = () => { const a = tight ? w * .2 : w * .47; return [a, a + (tubeX - a) / .52]; };
  const moonAt = (at = day) => { const [a, b] = sky(), set = hz + 40 * u + moonR, top = F - 226 * u, x = mix(a, b, at), y = mix(set, top, Math.sin(Math.PI * clamp(at)) ** .5); if (up.v > .999 || quiet.matches) return [x, y];
    const him = coming && section.querySelector('.enter .mah')?.mah; if (him) carry = [him.x, him.y - 84 * him.s]; const q = up.v; return [mix(carry[0], x, clamp(q * 1.6)), mix(carry[1], y, q)]; };

  let carry = [0, 0];
  const size = (W, H) => {
    w = W; h = H; const b = wrap.getBoundingClientRect(), t = box.getBoundingClientRect(), sb = skyBox.getBoundingClientRect(); textB = Math.max(b.bottom, sb.bottom) - t.top; textT = Math.min(section.querySelector('h2').getBoundingClientRect().top, sb.top) - t.top;
    low = h < 560 && w > 640;                                // a phone on its side: the words on the left, the scene on the right
    u = low ? clamp(Math.min(w / 1360, (h - 120) / 330), .42, .9) : clamp(Math.min(Math.max(w / 1310, Math.min(1.2, w / 640)), (h - textB) / 430), .42, 1.9); tight = !low && w < 900; k = (tight ? 1.85 : 1.9) * u;
    cx = low ? w * .6 : tight ? (w - (236 * k + 156 * u)) / 2 + 118 * k : w > 1000 ? w * .46 : w / 2; F = h - Math.max(96 * u, 58, low ? 0 : h * .095); hz = F - 236 * u; if (low) hz = clamp(textB + 9, hz, F - 128 * u); /* the line stands on one colour */ const room = w - cx; mouthX = cx + 118 * k + (tight ? -16 : 34) * u; tubeX = Math.min(mix(mouthX, w, .56), w - 104 * u); moonR = 132 * u; reach = Math.min(344 * u, room - 108 * u);
    svg.setAttribute('viewBox', `0 0 ${n(w)} ${n(h)}`);
    const hill = `M0 ${n(hz + 34 * u)}Q${n(w / 2)} ${n(hz - 34 * u)} ${n(w)} ${n(hz + 34 * u)}V${n(h)}H0Z`; land.setAttribute('d', hill);
    STARS.forEach(([x, y, q], i) => { const X = x * w, Y = 20 + y * (hz - 40), e = starEls[i]; e.setAttribute('cx', n(X)); e.setAttribute('cy', n(Y)); e.setAttribute('r', n(q * Math.max(.75, Math.min(1.3, u)))); const [mx, my] = moonAt(.24), [m2, y2] = moonAt(.4), [m3, y3] = moonAt(.52), bite = Math.min(Math.hypot(X - mx, Y - my), Math.hypot(X - m2, Y - y2), Math.hypot(X - m3, Y - y3)) < moonR * 1.3; e.style.display = bite || X > sb.left - t.left - 10 && X < sb.right - t.left + 10 && Y > sb.top - t.top - 10 && Y < sb.bottom - t.top + 10 || X < b.right - t.left && Y > b.top - t.top - 14 && Y < textB + 36 && X < Math.max(w * .47, 560) ? 'none' : ''; });
    moonDisc.setAttribute('r', n(moonR)); for (const [[x, y, q], e] of craters) { e.setAttribute('cx', n(x * moonR)); e.setAttribute('cy', n(y * moonR)); e.setAttribute('r', n(q * moonR)); }
    const rx = 22 * u, y0 = F - 122 * u, H2 = 122 * u; for (const [e, y, q] of [[tubeBack, y0, H2], [shine, y0 + 14 * u, 9 * u]]) { e.setAttribute('x', n(e == shine ? mouthX + 40 * u : mouthX)); e.setAttribute('y', n(y)); e.setAttribute('width', n(w - mouthX + 60)); e.setAttribute('height', n(q)); if (e == shine) e.setAttribute('rx', n(q / 2)); }
    mouth.setAttribute('cx', n(mouthX)); mouth.setAttribute('cy', n(y0 + H2 / 2)); mouth.setAttribute('rx', n(rx)); mouth.setAttribute('ry', n(H2 / 2)); mouth.setAttribute('stroke-width', n(9 * u)); rim.setAttribute('d', `M${n(mouthX)} ${n(y0)}A${n(rx)} ${n(H2 / 2)} 0 0 1 ${n(mouthX)} ${n(y0 + H2)}`); rim.setAttribute('stroke-width', n(9 * u));
    road.setAttribute('x', n(mouthX - 30 * u)); road.setAttribute('y', n(F + 44 * u)); road.setAttribute('width', n(w - mouthX + 90 * u)); road.setAttribute('height', n(42 * u)); road.setAttribute('rx', n(21 * u));
    if (!met && !quiet.matches) { side = -1; const s = spot(); mah.x = s[0]; mah.y = s[1]; mah.g.style.visibility = 'hidden'; } else if (!coming) settle();
  };

  const meet = him => { // he has pulled the night down over the page, and everything on it shakes
    if (met) return; met = true; coming = false; up.go(1); mah.g.style.visibility = ''; if (quiet.matches) { settle(); return; } mah.take(him); side = -1; const s = spot(); mah.x = s[0]; mah.y = s[1]; acting = true; press.speed -= 1.6; lid.speed += 60; roll.speed += 26;
    at(260, () => mah.look(14, -4, .1)); at(560, () => { mah.blink(); mah.look(0, 0); }); at(680, () => choose(mode));
  };
  if (!quiet.matches) enter(section, { way: 'blind', place: () => { side = -1; const [x, y] = spot(); return { x, y, s: depth(y) }; }, sheet(d) { if (d) { wipe.setAttribute('d', d); if (!set.hasAttribute('clip-path')) { set.setAttribute('clip-path', 'url(#extras-wipe)'); } } else set.removeAttribute('clip-path'); }, done: meet });

  toy(box, {
    size, meet() { if (quiet.matches) meet(); },
    step(dt) {
      for (const t of [...tweens]) { t.t += dt * 1000; t.fn(clamp(t.t / t.ms)); if (t.t >= t.ms) tweens = tweens.filter(o => o != t); }
      if (run) run.step(dt);
      if (onBase && !mah.air) { mah.x = cx; mah.y = baseTop(); } if (onTube && !mah.air) { mah.x = tubeX; mah.y = tubeTop(); } for (const b of APPS) stepApp(b, dt);
      const a = mah.air, ground = run ? run.ground : a ? mix(a.y0, typeof a.y1 == 'function' ? a.y1() : a.y1, clamp(a.t / a.T)) : mah.y; mah.s = depth(clamp(ground, F - 80 * u, F + 90 * u));
      mah.step(dt); for (const s of springs) s.step(dt);
      if (lidMode == 'fall') { lidV += 330 * dt; lid.v += lidV * dt; const stop = onBase ? underLid() : 76; if (lid.v >= stop) { lid.v = stop; if (onBase) { lidMode = 'held'; acts.held(); } else { lidMode = 'shut'; press.speed -= 1; } } lid.to = lid.v; lid.speed = 0; }
      else if (lidMode == 'held') { lid.v = lid.to = underLid(); lid.speed = 0; }
      if (mode == 'awake' && writing && lid.v < 46 && work < 1) work = Math.min(1, work + dt / 4.4);
      const want = !onBase && !onTube && !over && ground < F - 6 * u ? behind : front; if (want != layer) { layer = want; want.appendChild(mah.g); }
      if (near && !acting && mah.t - near > 2.6) { near = 0; mah.look(0, 0, .3); }
    },
    draw() {
      const [mx, my] = moonAt(); moon.setAttribute('transform', `translate(${n(mx)} ${n(my)})`);
      // three bands, one after the other, bent like the hill. The first ends over the heading, the second starts under the words: all of them lie on one colour. On a phone on its side the words are beside the scene, so only the blue one comes
      const rose = Math.min(hz - 50 * u, Math.max(hz * .64, low ? 0 : textB + 14)), tops = [textT - 14 - 44 * u, rose, mix(rose, hz, .52)]; bands.forEach((e, i) => { const q = low && i ? 0 : part(day, .5 + i * .1, .8 + i * .1), y = mix(hz + 40 * u, tops[i], q), a = 44 * u; e.style.display = q ? '' : 'none'; e.setAttribute('d', `M0 ${n(y + a)}Q${n(w / 2)} ${n(y - a)} ${n(w)} ${n(y + a)}V${n(h)}H0Z`); });
      starEls.forEach((e, i) => e.setAttribute('opacity', n(1 - part(day, .52 + i * .013, .56 + i * .013))));
      { const R = 178 * u * k / 1.9 / u, q = part(day, .74, 1), up = F - 140 * k - 46 * k / 1.9; sun.setAttribute('r', n(R)); sun.setAttribute('cx', n(cx)); sun.setAttribute('cy', n(mix(F, up + R, q))); }
      line.setAttribute('d', `M${n(cx - reach + 112 * u)} ${n(F + 2 * u)}h${n(13 * u)}l${n(-26 * u)} ${n(64 * u * clamp(mark.v, 0, 1.2))}h${n(-13 * u)}Z`); line.style.display = mark.v < .02 || tight ? 'none' : '';
      { const v = tun.v, on = v > .01; tube.style.display = road.style.display = on ? '' : 'none'; if (on) { tube.setAttribute('transform', `translate(0 ${n(F * (1 - v))}) scale(1 ${v.toFixed(4)})`); road.setAttribute('transform', `translate(${n((1 - clamp(v)) * (w - mouthX + 60))} 0)`); } }
      for (const b of APPS) { b.g.style.display = b.out ? '' : 'none'; if (b.out) { const q = b.sq.v, s = u * (tight ? .92 : 1); b.g.setAttribute('transform', `translate(${n(b.x)} ${n(b.y)}) scale(${n(s / Math.sqrt(q))} ${n(s * q)})`); } b.tile.setAttribute('transform', `translate(${b.at[0]} ${n(b.at[1] - Math.max(0, b.hop.v))})`); b.badge.setAttribute('transform', `translate(16 -15) scale(${n(Math.max(0, b.seen.v))})`); }
      // the Mac
      const a = lid.v * RAD, c = Math.cos(a), top = -14 - 126 * c, W = 93 * (1 + .27 * Math.sin(a)), f = q => mix(93, W, q), iy = top + 10 * c;
      mac.setAttribute('transform', `translate(${n(cx)} ${n(F + macY.v)}) scale(${n(k / Math.sqrt(press.v))} ${n(k * press.v)})`); lidG.setAttribute('transform', `rotate(${n(roll.v)} 0 -14)`);
      back.setAttribute('d', quad([[-W, top], [W, top], [93, -4], [-93, -4]], 17 * Math.max(.3, c))); const g = quad([[-(W - 10), iy], [W - 10, iy], [f(0) - 10, -10], [-(f(0) - 10), -10]], 8 * Math.max(.4, c)); for (const e of [dark, bright, glass]) e.setAttribute('d', g);
      const nw = 21 * W / 93; notch.setAttribute('d', `M${n(-nw)} ${n(iy - 1)}H${n(nw)}V${n(iy + 5 * c)}Q${n(nw)} ${n(iy + 10 * c)} ${n(nw - 6)} ${n(iy + 10 * c)}H${n(6 - nw)}Q${n(-nw)} ${n(iy + 10 * c)} ${n(-nw)} ${n(iy + 5 * c)}Z`);
      const lightOn = 1 - part(lid.v, 37, 53); bright.style.opacity = view.style.opacity = n(lightOn);
      pages.setAttribute('transform', `translate(0 -14) scale(${n(1 + .13 * Math.sin(a))} ${n(c)}) translate(0 14)`);
      page.forEach((p, i) => { const x = (i - slide.v) * 190; p.style.visibility = Math.abs(x) > 185 ? 'hidden' : ''; p.setAttribute('transform', `translate(${n(x)} 0)`); });
      if (page[0].style.visibility != 'hidden') { rows.forEach((e, i) => { const p = clamp(work * (ROWS.length + 1) - i, 0, 1); e.setAttribute('width', n(ROWS[i][2] * p)); e.style.display = p ? '' : 'none'; if (!i) e.setAttribute('x', n(74 - 66 * p)); }); const d = clamp(work >= .96 ? done.v : 0, 0, 1.25); tick.setAttribute('transform', `translate(58 -41) scale(${n(d)})`); }
      if (page[1].style.visibility != 'hidden') figs.forEach((e, i) => { const v = String(Math.max(0, Math.round(fig[i]))); if (e.textContent != v) e.textContent = v; });
      mah.draw();
    }
  });
};
