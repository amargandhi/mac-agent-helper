/* 9. Home. He stands on the name, sees the free place beside the notch, leaps, gets small on the way, and is the icon there.
   Then he greets his neighbours and puts out the panel, like a tongue. Tap him: he swallows it again, and puts it out again.
   Once, after it is shut, he drops out of the bar, sits down on the sun (on a narrow page on Download or Coming soon), and goes back. Tap the name and he comes down again.
   His landing brings the year and the sun up behind it all. Tap the moon and he sleeps, tap the Wi-Fi and its waves go out. */
import { Mah, Spring, el, toy, clamp, mix, n, quiet } from '../kit/mah.js';
import { late } from '../kit/enter.js';
import year from '../kit/year.js';
import { local, here } from '../kit/words.js';

const PULL = 3200, soft = p => p * p * (3 - 2 * p);

export default section => {
  const $ = s => section.querySelector(s), box = $('#get-scene'), svg = $('#get-bar'), icon = $('#get-icon'), panel = $('#get-panel'), week = $('#get-week'), title = $('#get-title');
  svg.replaceChildren();
  const lip = el('path', { class: 'get-lip' }), strip = el('path', { class: 'get-strip' }, svg), menus = el('g', { class: 'get-menus' }, svg); svg.append(lip);
  const bars = (svg.dataset.menus || '').split(' / ').map(w => { const e = el('text', {}, menus); e.textContent = w; return e; });

  /* ---- his neighbours. One unit is 1 px in a bar 80 px high. */
  const kick = () => new Spring(0, .4, .42), sign = (wide, hit) => { const g = el('g', { class: 'get-sign' }, svg), s = { g, wide, dx: kick(), dy: kick(), turn: kick(), x: 0 }; const r = el('rect', { class: 'get-hit', x: -wide / 2 - 11, y: -30, width: wide + 22, height: 60 }, g); r.addEventListener('click', e => { e.stopPropagation(); hit?.(s); }); return s; };
  const moon = sign(30, () => nap(!mah.asleep)), wifi = sign(36, () => { greet(wifi, 1, true); }), battery = sign(46, () => { battery.dy.speed += 130; charge.go(1, .5, 1); look(battery, 900); mah.cue(1300, () => charge.go(.72, .8)); }), clock = sign(60, () => { clock.dy.speed += 130; look(clock, 700); });
  const find = sign(30, () => { find.turn.speed += 420; look(find, 700); }), control = sign(34, () => { control.dy.speed += 130; look(control, 700); knobs.go(knobs.to ? 0 : 1); }), knobs = new Spring(0, .34, .7);
  el('circle', { class: 'line', 'stroke-width': 3.4, cx: -3, cy: -3, r: 10 }, find.g); el('path', { class: 'line', 'stroke-width': 3.6, d: 'M4.600 4.600L13 13' }, find.g);
  for (const y of [-14, 2]) el('rect', { class: 'full', x: -16, y, width: 32, height: 12.5, rx: 6.25 }, control.g); const knob = [0, 1].map(i => el('circle', { class: 'hole', cy: i ? 8.25 : -7.75, r: 3.9 }, control.g));
  el('path', { class: 'full line', 'stroke-width': 2, d: 'M-3 -14.500A14 14 0 1 0 14 4.700A12 12 0 0 1 -3 -14.500Z' }, moon.g);
  const waves = [el('circle', { class: 'full', cy: 11.5, r: 3.6 }, wifi.g), el('path', { class: 'line', 'stroke-width': 4.6, d: 'M-8.500 3.700A12 12 0 0 1 8.500 3.700' }, wifi.g), el('path', { class: 'line', 'stroke-width': 4.6, d: 'M-16.500 -4.700A23.300 23.300 0 0 1 16.500 -4.700' }, wifi.g)], lit = waves.map(() => new Spring(0, .14, 1));
  el('path', { class: 'line', 'stroke-width': 3, d: 'M-15 -10.500H12A6 6 0 0 1 18 -4.500V4.500A6 6 0 0 1 12 10.500H-15A6 6 0 0 1 -21 4.500V-4.500A6 6 0 0 1 -15 -10.500Z' }, battery.g); el('rect', { class: 'full', x: 20.5, y: -3.5, width: 3, height: 7, rx: 1.5 }, battery.g);
  const cell = el('rect', { class: 'full', x: -17, y: -6.5, height: 13, rx: 2.8 }, battery.g), charge = new Spring(.72, .5, 1), hour = el('text', { y: 8 }, clock.g); let told = '';
  const signs = [moon, wifi, battery, find, control, clock];
  const time = () => { const d = new Date(), f = o => d.toLocaleString('en-GB', o), t = f({ hour: '2-digit', minute: '2-digit' }), all = W < 760 ? t : local ? `${here({ weekday: 'short', day: 'numeric', month: 'short' }, d)}  ${t}` : `${f({ weekday: 'short' })} ${d.getDate()} ${f({ month: 'short' })}  ${t}`; if (all == told) return false; told = all; hour.textContent = all; return true; };

  /* ---- the name: letters that feel his weight */
  const words = title.textContent.trim().split(' '); title.setAttribute('aria-label', title.textContent.trim()); title.replaceChildren();
  const letters = []; words.forEach((w, i) => { if (i) title.append(' '); const o = document.createElement('span'); o.className = 'word'; o.setAttribute('aria-hidden', 'true'); for (const c of w) { const e = document.createElement('i'); e.textContent = c; o.append(e); letters.push({ e, c, tall: /[A-Zl]/.test(c), s: new Spring(1, .34, .38), y: new Spring(0, .36, .5), last: '' }); } title.append(o); });

  const mah = new Mah(svg, 1, 52), rest = { room: new Spring(0, .44, .72), dip: new Spring(0, .42, .36), pill: new Spring(0, .4, .4) }, soon = $('.get-soon .pill'), ready = !$('[data-ready]').hidden, pill = ready ? $('.pill') : soon; // where he sits down
  let W = 0, H, u, L, B, big, small, slot, seat, shutX, seen1 = [], sat = false, at = 'name', fly = null, busy = false, film = 'wait', seen = 0, sees = 0, pointer = null, target = null, under = [], reach = [];
  const open = () => panel.classList.contains('open');

  /* ---- where things stand */
  function size(w, h) {
    if (w == W && h == H) return; W = w; H = h; const tight = w < 760, side = parseFloat(getComputedStyle(title.parentNode).marginLeft), right = parseFloat(getComputedStyle(title.parentNode).marginRight);
    const bs = getComputedStyle(box); svg.setAttribute('viewBox', `0 0 ${w} ${h}`); L = parseFloat(bs.paddingTop); B = parseFloat(bs.rowGap); u = B / 80; small = B * .72 / 186;
    told = ''; time(); clock.wide = hour.getBBox().width || 100; clock.g.querySelector('.get-hit').setAttribute('x', -clock.wide - 11); clock.g.querySelector('.get-hit').setAttribute('width', clock.wide + 22);
    // He is the first one beside the notch, the others follow him to the edge of the screen.
    const mw = 192 * small, nw = (tight ? 150 : 190) * u, pad = Math.max(14, Math.min(w * .02, 46), side - 64), nx = tight ? w / 2 - mw / 2 - 15 * u - nw : w / 2 - nw / 2; slot = { x: tight ? w / 2 : nx + nw + 26 * u + mw / 2, y: L + B * .855 };
    const from = slot.x + mw / 2, row = tight ? [moon, wifi, battery, clock] : signs.slice();
    const space = () => (w - pad - from - row.reduce((t, s) => t + s.wide * u, 0)) / row.length;
    let gap = space();
    while (gap < 12 * u && row.length > 2) {
      row.splice(-2, 1); // Drop the sign before the clock, keeping the moon and clock.
      gap = space();
    }
    gap = Math.min(gap, 40 * u); let x = w - pad; for (const s of signs) s.g.style.display = row.includes(s) ? '' : 'none'; for (const s of [...row].reverse()) { s.x = s == clock ? x : x - s.wide * u / 2; x -= s.wide * u + gap; } shutX = Math.max(slot.x, moon.x - 40 * u); seen1 = row;
    // the black edge of the screen, with the notch
    const nh = L + B * .84, r = 26 * u, q = 15 * u, k = 9 * u;
    lip.setAttribute('d', `M0 -2H${w}V${n(L + r)}Q${w} ${L} ${n(w - r)} ${L}H${n(nx + nw + k)}Q${n(nx + nw)} ${L} ${n(nx + nw)} ${n(L + k)}V${n(nh - q)}Q${n(nx + nw)} ${n(nh)} ${n(nx + nw - q)} ${n(nh)}H${n(nx + q)}Q${n(nx)} ${n(nh)} ${n(nx)} ${n(nh - q)}V${n(L + k)}Q${n(nx)} ${L} ${n(nx - k)} ${L}H${n(r)}Q0 ${L} 0 ${n(L + r)}Z`);
    menus.setAttribute('transform', `translate(${n(pad)} ${n(L + B / 2 + 9.2 * u)}) scale(${n(u)})`); let mx = 0; for (const e of bars) { e.style.display = ''; e.setAttribute('x', n(mx)); const ww = e.getBBox().width; e.style.display = pad + (mx + ww + 24) * u > nx ? 'none' : ''; mx += ww + 38; }
    // the name, and the two tall letters he stands on
    const b = box.getBoundingClientRect(), cs = getComputedStyle(title), c = document.createElement('canvas').getContext('2d'); c.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`; const M = c.measureText('H'), fs = parseFloat(cs.fontSize);
    for (const q of letters) { const r = q.e.offsetLeft, t = q.e.offsetTop; q.x = side + r + q.e.offsetWidth / 2; q.wide = q.e.offsetWidth; q.top = h + t; q.h = q.e.offsetHeight; } // the title starts where the scene ends
    const hAt = letters.length - words.at(-1).length, one = letters[hAt], two = letters[hAt + 2], up = M.actualBoundingBoxAscent || fs * .705, asc = M.fontBoundingBoxAscent || fs * .95, desc = M.fontBoundingBoxDescent || fs * .24;
    const base = one.top + (one.h - asc - desc) / 2 + asc; reach = { up, base }; const l = c.measureText('l').actualBoundingBoxAscent || up; two.flat = clamp(up / l, .9, 1);
    big = clamp(Math.min((h - L - B) * .77 / 186, w * .4 / 192), .46, 1.12); seat = { x: (one.x - one.wide / 2 + two.x + two.wide / 2) / 2, y: base - up }; under = [hAt, hAt + 1, hAt + 2];
    place();
    const pw = panel.offsetWidth, px = clamp(slot.x - pw / 2, Math.min(side, w - pw - side), Math.max(side, w - pw - side)); panel.style.left = n(px) + 'px'; panel.style.top = n(L + B + 10) + 'px'; panel.style.setProperty('--from', n(slot.x - px) + 'px'); panel.style.setProperty('--neck', n(mw / pw));
    icon.style.cssText = `left:${n(slot.x - Math.max(mw / 2 + 6, 24))}px;top:${n(L + B / 2 - Math.max(B * .46, 24))}px;width:${n(Math.max(mw + 12, 48))}px;height:${n(Math.max(B * .92, 48))}px`;
  }
  function place() { const f = fly; fly = null; if (f) then(0, f.land); const p = spot(at); mah.x = p.x; mah.y = p.y; mah.s = p.s; }
  const spot = k => { if (k == 'bar') return { ...slot, s: small }; if (k == 'name') return { ...seat, s: big }; const b = box.getBoundingClientRect(); if (W >= 1000) { const q = land.getBoundingClientRect(), R = sun.r.baseVal.value; return { x: q.left - b.left + sun.cx.baseVal.value, y: q.top - b.top + sun.cy.baseVal.value - R + 2, s: clamp(R / 215, .2, .5) }; } const r = pill.getBoundingClientRect(); return { x: r.left - b.left + r.width / 2, y: r.top - b.top, s: Math.min(.56, r.width / 290) }; };

  /* ---- his moves. t in ms from now. Numbers from the set-up film "He moves into your menu bar". */
  const say = o => { for (const k in o) mah[k].go(...o[k]); }, then = (ms, f) => mah.cue(ms, f);
  const look = (s, ms = 600) => { mah.lookAt(s.x, L + B / 2 + 14); sees = seen + ms / 1000; };
  const blink = () => { mah.open.go(.05, .09); then(105, () => mah.asleep || mah.open.go(1, .13)); };
  function throwTo(to, land) {
    const home = to == 'bar', a = { x: mah.x, y: mah.y, s: mah.s }, z = spot(to), over = home ? 10 + 18 * u : 26, rise = Math.max(0, a.y - z.y) + over, top = a.y - rise, down = z.y - top;
    fly = { t: 0, a, v: Math.sqrt(2 * PULL * rise), T: Math.sqrt(2 * rise / PULL) + Math.sqrt(2 * down / PULL), up: Math.sqrt(2 * rise / PULL), home, z, land }; at = to;
  }
  // Up: he is sure, a deep crouch, and off. A little too high, then down into his place.
  function goHome(wait = 0) {
    busy = true; icon.disabled = false; const dir = Math.sign(slot.x - mah.x) || 1;
    then(wait, () => { say({ sy: [.84, .22, .9], gap: [-12, .22, .9], rot: [-7 * dir, .26] }); press(.955); });
    then(wait + 150, () => { say({ sy: [.71, .3, .9], gap: [-14, .3], rot: [-9 * dir, .3] }); press(.9); });
    then(wait + 440, () => { say({ sy: [1.26, .15, .8], gap: [26, .16, .8], rot: [12 * dir, .18], dx: [7 * dir, .18] }); press(1, .3); });
    then(wait + 490, () => {
      if (at == 'name') hop(1); throwTo('bar', () => {
        mah.sy.v = Math.min(mah.sy.v, .9); say({ sy: [.7, .085, .9], gap: [-14, .085, .9], rot: [0, .1], lrot: [0, .1], open: [.05, .08], dx: [0, .2] }); rest.dip.speed += 330 * u; shove(); grow(slot.x);
        then(95, () => say({ sy: [1, .34, .42], gap: [0, .34, .5] })); then(140, () => mah.open.go(1, .13)); then(170, () => mah.look(0, 0)); home();
      });
      const T = fly.T * 1000, R = fly.up * 1000; say({ gap: [42, .2, .8], sy: [1.17, .26, .8], lrot: [-11 * dir, .2, .8] });
      then(R * .4, () => say({ gap: [-6, .3, .8], sy: [.9, .3], rot: [5 * dir, .3], lrot: [0, .24], dx: [0, .3] })); then(R * .8, () => mah.look(0, 11)); then(T * .62, () => { moon.dy.speed += 210; moon.turn.speed -= 170; }); // the moon ducks
      mah.nextBlink = mah.t + 3; then(T - 100, () => say({ gap: [6, .16], sy: [1.05, .16], rot: [0, .16] }));
    });
  }
  // Down again: a look over the edge, a small hop, and the whole weight on the name.
  function comeDown() {
    if (busy || at != 'bar') return; close(true); sat = true; wake(); busy = true; const dir = Math.sign(seat.x - slot.x) || -1; mah.look(12 * dir, 13);
    then(170, () => say({ sy: [.8, .2, .9], gap: [-13, .2, .9], rot: [7 * dir, .24] }));
    then(400, () => { say({ sy: [1.16, .16, .8], gap: [22, .18, .8], rot: [10 * dir, .24] }); rest.dip.speed += 120 * u; moon.dy.speed -= 40; wifi.dy.speed -= 40;
      throwTo('name', () => { const s = letters[under[1]]; say({ sy: [.74, .1, .9], gap: [-14, .1, .9], rot: [0, .12], lrot: [0, .1], open: [.05, .08] }); for (const i of under) letters[i].s.speed -= 3.4; hop(1.25); shake(seat.x);
        then(100, () => say({ sy: [1, .4, .4], gap: [0, .36, .5] })); then(170, () => { mah.open.go(1, .14); mah.look(0, 0); }); then(110, sink); then(700, () => { busy = false; }); });
      then(fly.T * 380, () => say({ gap: [30, .3], sy: [1.08, .3], rot: [-4 * dir, .4], lrot: [6 * dir, .3] })); then(fly.T * 1000 - 90, () => say({ lrot: [0, .12], rot: [0, .16] })); });
  }
  const SINK = .93, sink = () => { for (const i of under) letters[i].s.go(SINK, .3, .5); };
  const press = (to, resp = .22) => { if (at == 'pill') { rest.pill.go(to == 1 ? 0 : 5, resp); if (to == 1) rest.pill.speed -= 160; return; } for (const i of under) letters[i].s.go(to, resp, .8); if (to == 1) for (const i of under) letters[i].s.go(at == 'name' && !fly ? SINK : 1, .34, .34); };
  // the other letters hop, the near ones first
  const hop = a => { const c = under[1]; letters.forEach((q, i) => { const d = Math.abs(i - c); if (d < 2) return; then(26 * d, () => { q.y.speed -= 300 * a * Math.exp(-d * .16) * clamp(reach.up / 66, .5, 1.1); }); }); };
  const shove = () => { [[moon, 1, 0, 1], [wifi, 1, 34, .7], [battery, 1, 62, .5], [find, 1, 84, .4], [control, 1, 100, .3], [clock, 1, 116, .2]].forEach(([s, d, wait, k]) => then(wait, () => { s.dx.speed += 150 * d * k; s.dy.speed += 120 * k; s.turn.speed += 120 * d * k * (s == clock ? 0 : 1); })); };
  // He nods to a neighbour and it answers in its own way.
  function greet(s, dir, alone) {
    if (at != 'bar' || fly || alone && busy) return; wake(); sees = seen + .62; mah.look(17 * dir, 0, .1); say({ rot: [7 * dir, .24], dx: [8 * dir, .24] });
    then(80, () => { say({ gap: [-9, .16], sy: [.9, .16], rot: [11 * dir, .2] }); mah.look(15 * dir, 6); }); then(215, () => { say({ gap: [3, .24], sy: [1.02, .24] }); mah.look(17 * dir, -2);
      if (s == moon) { moon.turn.speed += 330; moon.dy.speed += 90; } else lit.forEach((q, i) => then(75 * i, () => { q.go(1, .12); then(150, () => q.go(0, .32)); })); });
    then(330, () => say({ rot: [4 * dir, .3], gap: [0, .3], sy: [1, .3] })); if (alone) then(560, calm);
  }
  const calm = () => { say({ rot: [0, .32], gap: [0, .32], sy: [1, .3], dx: [0, .3], lrot: [0, .3] }); mah.look(0, 0); };
  function home() { // the moon, the Wi-Fi, a wriggle: this is his place. Then he lets the panel out.
    icon.disabled = false; if (film == 'done') { then(420, () => { busy = false; if (panelWanted) show(); panelWanted = false; }); return; }
    film = 'done'; then(470, () => greet(moon, 1)); then(1000, () => greet(wifi, 1)); then(1430, () => { calm(); then(120, blink); }); then(1720, () => { busy = false; if (!skipped) show(); });
  }
  let panelWanted = false, skipped = false, pillAt = '';

  /* ---- the panel: he ducks and it comes out from under his line like a tongue, long first, then wide. Shut, he swallows it. */
  let tongue = null; const flip = on => { panel.classList.toggle('open', on); icon.setAttribute('aria-expanded', on); };
  function slide(on, done) {
    tongue?.cancel(); if (quiet.matches || !panel.animate) return done?.(); const k = parseFloat(getComputedStyle(panel).getPropertyValue('--neck')) || .2; if (!on) panel.classList.add('going');
    tongue = panel.animate(on ? [{ transform: `scale(${k * .8}, .02)`, borderRadius: '90px / 22px', easing: 'cubic-bezier(.3,.1,.3,1)' }, { transform: `scale(${k}, .74)`, borderRadius: '110px / 30px', offset: .3, easing: 'cubic-bezier(.3,0,.2,1)' }, { transform: 'scale(1.035, 1.03)', offset: .66, easing: 'ease-in-out' }, { transform: 'scale(.992, .994)', offset: .84, easing: 'ease-in-out' }, { transform: 'none' }]
      : [{ transform: 'none', easing: 'cubic-bezier(.4,0,.6,1)' }, { transform: `scale(${k}, .8)`, borderRadius: '110px / 30px', offset: .46, easing: 'cubic-bezier(.6,0,1,.7)' }, { transform: `scale(${k * .7}, .02)`, borderRadius: '90px / 22px' }], { duration: on ? 560 : 300, fill: on ? 'none' : 'forwards' });
    tongue.onfinish = () => { panel.classList.remove('going'); tongue = null; done?.(); };
  }
  function show() { if (open() || at != 'bar') return; wake(); if (quiet.matches) { flip(true); return; }
    mah.look(0, 13); say({ gap: [-13, .12, .9], sy: [.8, .12, .9] }); rest.dip.go(-5 * u, .12, .9);
    then(130, () => { flip(true); slide(true); say({ gap: [21, .14, .7], sy: [1.05, .16, .7] }); rest.dip.go(0, .42, .36); rest.dip.speed += 210 * u; }); then(420, () => say({ gap: [0, .3, .5], sy: [1, .32, .5] })); sees = seen + 1.35; then(1050, () => { mah.look(0, 0); blink(); }); }
  function close(quick) { if (!open()) return; row(null); if (quiet.matches) { flip(false); return; }
    mah.look(0, 13, .1); sees = seen + 1.3; say({ gap: [20, .12, .8] }); flip(false); slide(false, () => { if (fly) return; say({ gap: [-14, .09, .9], sy: [.8, .1, .9], open: [.05, .08] }); rest.dip.speed += 120 * u;                     // gulp
      then(110, () => say({ gap: [6, .16], sy: [1.08, .16] })); then(240, () => { say({ gap: [0, .3, .5], sy: [1, .3, .5] }); mah.open.go(1, .13); mah.look(0, 0); }); if (!quick && !sat) then(900, () => sitDown()); }); }
  // Once: he drops out of the bar on to the sun, which gives under him (the words stand at the left there), or on a narrow page on to Download, looks round, looks at you, and goes back.
  function sitDown() {
    if (sat || busy || at != 'bar' || open() || fly || mah.asleep) return; if (box.getBoundingClientRect().top + spot('pill').y > innerHeight - 40) return; sat = true; busy = true; mah.look(-8, 14);
    then(260, () => say({ sy: [.8, .2, .9], gap: [-13, .2, .9] })); then(480, () => { say({ sy: [1.16, .16, .8], gap: [20, .18, .8] }); rest.dip.speed += 120 * u;
      throwTo('pill', () => { rest.pill.speed += 330; rest.pill.go(3, .4, .4); shake(mah.x, .5); say({ sy: [.76, .1, .9], gap: [-14, .1, .9], rot: [0, .12], lrot: [0, .1], open: [.05, .08] });
        then(100, () => say({ sy: [1, .4, .4], gap: [0, .36, .5] })); then(180, () => { mah.open.go(1, .14); mah.look(0, 0); }); then(700, () => { mah.look(0, 14); say({ rot: [7, .3] }); }); then(1250, () => { mah.look(0, 0); say({ rot: [0, .3] }); }); then(1450, blink); then(2050, () => mah.look(5, -14)); goHome(2250); });
      then(fly.T * 380, () => say({ gap: [26, .3], sy: [1.08, .3], rot: [5, .4], lrot: [-6, .3] })); then(fly.T * 1000 - 90, () => say({ lrot: [0, .12], rot: [0, .16] })); });
  }
  const used = week.textContent, row = li => { for (const e of panel.querySelectorAll('li')) e.classList.toggle('on', e == li); week.textContent = li ? `${li.children[1].textContent} · ${words2.replace('#', li.dataset.days)}` : used; }, words2 = week.dataset.days || 'Resets in # days';
  panel.addEventListener('pointerover', e => { if (e.pointerType == 'mouse') row(e.target.closest('li')); }); panel.addEventListener('pointerleave', e => e.pointerType == 'mouse' && row(null)); panel.addEventListener('click', e => { const li = e.target.closest('li'); row(li && (!li.classList.contains('on') || matchMedia('(hover: hover)').matches) ? li : null); });
  icon.addEventListener('click', () => { if (film == 'wait' || film == 'run') return hurry(); if (busy && !open()) return; if (at != 'bar') { panelWanted = true; return goHome(); } open() ? close() : show(); });
  document.addEventListener('click', e => { if (open() && !e.target.closest('#get-panel, #get-icon, a, button, summary, #get-stays')) close(); });
  document.addEventListener('keydown', e => { if (e.key == 'Escape' && open()) close(); });
  let hurried = false; const hurry = () => { if (fly || film == 'done' || hurried) return; hurried = true; mah.drop(); film = 'run'; rest.room.to || rest.room.go(1); goHome(60); };

  /* ---- small answers */
  function nap(on) { if (at != 'bar' || busy) return; close(true); mah.sleep(on); moon.turn.speed += on ? 330 : -330; moon.dy.speed += 90; if (on) { say({ gap: [-9, .7], sy: [.97, .7] }); mah.look(0, 4, .4); } else { say({ gap: [12, .2, .6], sy: [1.05, .2] }); then(180, calm); } }
  const wake = () => { if (mah.asleep) { mah.sleep(false); calm(); } };
  title.addEventListener('click', () => { if (film != 'done') return hurry(); if (at == 'bar') quiet.matches || comeDown(); else if (!busy) goHome(); });
  title.style.cursor = 'pointer';
  const perk = () => { if (busy || quiet.matches) return; wake(); say({ gap: [13, .18, .6], sy: [1.06, .2] }); then(170, () => say({ gap: [0, .34, .5], sy: [1, .3] })); };
  for (const a of [...section.querySelectorAll('.pill'), soon]) { a.addEventListener('pointerenter', perk); a.addEventListener('focus', perk); }
  soon.addEventListener('click', e => { e.stopPropagation(); if (film != 'done') return hurry(); if (quiet.matches || busy || at != 'bar') return; sat = false; open() ? close() : sitDown(); }); // called, he comes
  const point = (x, y) => { const b = box.getBoundingClientRect(); return { x: x - b.left, y: y - b.top }; };
  addEventListener('pointermove', e => { pointer = [e.clientX, e.clientY]; target = null; }, { passive: true });
  section.addEventListener('focusin', e => { if (e.target != icon && e.target.matches(':focus-visible')) target = e.target; });

  /* ---- the year on his Mac. Every column is one or two weeks of chats, as on the first picture of the page. */
  const land = $('#get-hills'), sun = el('circle', {}), rise = new Spring(0, .9, .62); let hills = [], hw = 0, hh = 0, grown = false, hover = -1, sunAt = '';
  function plant(w, h) {
    if (w == hw && h == hh) return; hw = w; hh = h; land.replaceChildren(sun); land.setAttribute('viewBox', `0 0 ${w} ${h}`); const old = hills, top = h / 1.9;
    const N = clamp(Math.round(w / 30), 15, 52), step = w / N, gap = step * .14, by = Array.from({ length: N }, (_, i) => year.weeks[52 - N + i].by), most = Math.max(...by.map(q => q.reduce((a, b) => a + b, 0)));
    const left = w >= 1000, dale = i => { const at = (i + .5) / N * w, x = left ? at : Math.abs(at - w / 2), half = left ? Math.max(w * .5, 640) : Math.min(330, w * .46), k = soft(clamp((x - half * .7) / (half * .8))); return mix(w < 760 ? .8 : w < 1000 ? .52 : .24, 1, k); }; // low where the words stand: at the left, or in the middle
    hills = by.map((q, i) => { const g = el('g', {}, land); let y = h + gap * .5; q.forEach((v, p) => { const t = v / most * top * dale(i); if (t < 3) return; const k = Math.max(t, gap + 6); y -= k; el('rect', { x: n(i * step + gap / 2), y: n(y), width: n(step - gap), height: n(k - gap), rx: n(Math.min(step * .24, (k - gap) / 2)), style: `fill:var(--${year.projects[p].c})` }, g); });
      return { g, x: i * step + step / 2, tall: h - y, up: new Spring(grown ? 1 : old[i]?.up.v ?? 0, .5, .56), wait: 0, last: '' }; });
    // the sun stands behind the slope at the right of the words. On a narrow page it is at the left and stays under the last line of them.
    const r = clamp(w * (left ? .053 : .062), 30, 120), cx = w * (left ? .665 : .13), low = hills.filter(q => Math.abs(q.x - cx) < r).reduce((a, q) => Math.max(a, q.tall), 0), line = $('#get-stays > summary > span').getBoundingClientRect(), box = land.getBoundingClientRect(), under = line.left - box.left < cx + r + 8 && line.right - box.left > cx - r - 8 ? line.bottom - box.top + 10 + r : 0; sun.setAttribute('r', n(r)); sun.setAttribute('cx', n(cx)); rise.y0 = h + r + 10; rise.y1 = Math.max(r + 4, h - low - r * (left ? .3 : .42), section.classList.contains('told') ? 0 : under); sunAt = ''; drawHills();
  }
  const drawHills = () => { const y = n(mix(rise.y0, rise.y1, rise.v) + (W >= 1000 ? rest.pill.v * 1.7 : 0)); if (y !== sunAt) sun.setAttribute('cy', sunAt = y); for (const q of hills) { const t = `translate(0 ${n((1 - q.up.v) * (q.tall + 4))})`; if (t != q.last) q.g.setAttribute('transform', q.last = t); } };
  const grow = x => { if (grown) return shake(x, .5); grown = true; for (const q of hills) q.wait = .09 + Math.abs(q.x - x) * .00082; mah.cue(520, () => rise.go(1)); };
  sun.addEventListener('click', e => { e.stopPropagation(); rise.speed -= 2.2; });
  const shake = (x, a = 1) => { for (const q of hills) { const d = Math.abs(q.x - x); q.kick = .06 + d * .0008; q.a = a * Math.exp(-d / (W * .7)); } };
  toy(land, { size: plant, step(dt) { rise.step(dt); for (const q of hills) { if (q.wait > 0 && (q.wait -= dt) <= 0) q.up.go(1); if (q.kick > 0 && (q.kick -= dt) <= 0) q.up.speed += 230 * q.a / (q.tall + 20); q.up.step(dt); } }, draw: drawHills });
  addEventListener('pointermove', e => { const over = e.target.closest?.('#get-hills g'), i = over ? hills.findIndex(q => q.g == over) : -1; if (i != hover) { hover = i; if (i > -1 && grown) for (const [k, a] of [[i, 1], [i - 1, .45], [i + 1, .45]]) if (hills[k]) hills[k].up.speed += 330 * a / (hills[k].tall + 20); } }, { passive: true });
  land.addEventListener('click', e => { e.stopPropagation(); close(); shake(e.clientX, 1.3); });
  $('#get-stays').addEventListener('toggle', e => { if (e.target.id == 'get-stays') section.classList.toggle('told', e.target.open); }, true);

  toy(box, {
    size, step(dt) {
      seen += dt; if (!(seen * 2 % 1 > dt * 2) && time()) { const w = W; W = 0; size(w, H); }
      if (fly) {
        const f = fly, z = f.z; f.t += dt; const p = clamp(f.t / f.T), t = Math.min(f.t, f.T);
        mah.x = mix(f.a.x, z.x, f.home ? 1 - (1 - p) ** 1.75 : p); mah.y = f.a.y - f.v * t + PULL * t * t / 2; mah.s = mix(f.a.s, z.s, f.home ? soft(clamp(p * 1.04)) : soft(p));
        if (p >= 1) { fly = null; mah.x = z.x; mah.y = z.y; mah.s = z.s; f.land(); }
      } else if (at == 'bar') { mah.x = slot.x; mah.y = slot.y + rest.dip.v * .9; } else if (at == 'pill') { const p = spot('pill'); mah.x = p.x; mah.y = p.y; } else { mah.x = seat.x; const k = Math.min(letters[under[0]].s.v, letters[under[2]].s.v); mah.y = seat.y + reach.up * (1 - k); }
      if (!busy && !quiet.matches && seen > sees && !mah.asleep) { let q = null; if (target?.isConnected) { const b = target.getBoundingClientRect(); q = point(b.left + b.width / 2, b.top + b.height / 2); } else if (pointer) q = point(...pointer); if (q) mah.lookAt(q.x, q.y); }
      mah.step(dt); rest.room.step(dt); rest.dip.step(dt); rest.pill.step(dt); knobs.step(dt); charge.step(dt); for (const q of lit) q.step(dt); for (const s of signs) { s.dx.step(dt); s.dy.step(dt); s.turn.step(dt); } for (const q of letters) { q.s.step(dt); q.y.step(dt); }
    },
    draw() {
      const d = L + B + rest.dip.v, b = L + B, x = slot.x, w = 118 * u;
      strip.setAttribute('d', `M0 ${L}H${W}V${b}H${n(Math.min(W, x + w))}C${n(x + w * .55)} ${b} ${n(x + w * .5)} ${n(d)} ${n(x)} ${n(d)}S${n(x - w * .55)} ${b} ${n(x - w)} ${b}H0Z`);
      for (const s of seen1) { const sx = s == moon ? mix(shutX, moon.x, rest.room.v) : s.x; s.g.setAttribute('transform', `translate(${n(sx + s.dx.v * u)} ${n(L + B / 2 + s.dy.v * u)}) rotate(${n(s.turn.v)}) scale(${n(u)})`); }
      lit.forEach((q, i) => { waves[i].style.color = q.v > .02 ? `color-mix(in srgb, #0a66c8 ${Math.round(clamp(q.v) * 100)}%, var(--get-sign))` : ''; }); cell.setAttribute('width', n(32 * charge.v)); knob[0].setAttribute('cx', n(9.6 - 19.2 * knobs.v)); knob[1].setAttribute('cx', n(-9.6 + 19.2 * knobs.v)); const pt = W >= 1000 || Math.abs(rest.pill.v) < .05 ? '' : `0 ${n(rest.pill.v)}px`; if (pt != pillAt) pill.style.translate = pillAt = pt;
      for (const q of letters) { const f = q.flat && at == 'name' && !fly ? q.flat : 1, t = Math.abs(q.s.v - 1) + Math.abs(q.y.v) + (1 - f) < .002 ? '' : `translateY(${n(q.y.v)}px) scaleY(${(q.s.v * f).toFixed(4)})`; if (t != q.last) q.e.style.transform = q.last = t; }
      mah.draw();
    }
  });

  /* ---- once, when the name and the bar can both be seen */
  function start() {
    if (film != 'wait') return; if (quiet.matches) { film = 'done'; at = 'bar'; rest.room.set(1); rise.set(1); place(); flip(true); mah.draw(); for (const q of hills) { q.up.set(1); q.wait = 0; } drawHills(); return; }
    film = 'run'; busy = true; mah.look(0, 0); sink();
    then(260, () => { rest.room.go(1); battery.dx.speed += 14; then(150, () => { moon.dy.speed += 60; }); });
    const dir = Math.sign(slot.x - seat.x) || 1; then(400, () => { mah.lookAt(slot.x, slot.y); mah.gx.go(clamp(mah.gx.to * 1.5, -16, 16), .1); mah.gy.go(-13, .1); }); then(640, () => say({ gap: [14, .26, .8], rot: [7 * dir, .28], sy: [1.04, .26], dx: [6 * dir, .26] })); then(900, blink); goHome(1090);
  }
  const io = new IntersectionObserver(es => { const e = es.at(-1); if (e.intersectionRatio > .82 || e.intersectionRect.height > innerHeight * .74) { io.disconnect(); start(); } }, { threshold: [0, .3, .5, .7, .83, 1] }); io.observe(box); late(section, sink, box);
  quiet.addEventListener?.('change', () => { if (quiet.matches && film != 'done') { film = 'wait'; mah.drop(); fly = null; start(); } });
};
