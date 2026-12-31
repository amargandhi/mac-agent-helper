/* His way into a coloured section, tied to the scroll and to no timer. There is one of him: the one who comes in is the one who stood in the section before.
   1. The section's upper edge is well inside the window. He looks down from where he stands, crouches and leaps over the edge, in one arc, and where he lands the ground spreads.
        way 'drop'    off his hill and down, eyes on the floor, the lid trailing behind the line                             (keep)
        way 'climb'   he has dived into his year ('leave', find.js); his eyes come up over the lower edge, a look round, and he bursts out: the ground spreads from that hole (changed)
        way 'thrown'  his tank spurts and throws him, head over heels                                                        (ask)
        way 'blind'   he leaps down with the edge of the night between lid and line and pulls it over the page               (extras)
      Nobody to be seen up there (you scrolled fast): he comes from above.
   2. Is his own place in sight, he lands on it at once. Else he stands on the lower edge of your window while you scroll on, and steps over when his floor is there.
   3. He is handed over in mid-move: done(him) and the section goes on.
   enter(section, { way, place: () => ({ x, y, s, floor }), landed(x, y), sheet(path), done(him) })
     place: where he belongs, inside the section. landed: the ground starts to spread. sheet: way 'blind', the shape of the night, frame by frame ('' = all of it).
   4. Later, by the scroll alone: as soon as he is to be seen here he leaves the section before, and when this one has gone down out of sight he hops in again up there.
      The section before hears 'leave' and 'back' (events on the section). preventDefault() = it does the going and coming itself.
   If the ground is there already (a slow script, a page opened half way) he simply stands in his place. */
import { Mah, Spring, el, toy, clamp, mix, n, quiet, fall, splash } from './mah.js';
const PULL = 3200, LOW = 16, // how far his line stays above the lower edge of the window
  arc = (up, deep) => { const q = 8 * deep + 16 * up; return (q + Math.sqrt(Math.max(0, q * q - 64 * deep * deep))) / 32; }; // the h of kit/mah.js for a leap that first goes `up` and ends `deep` px lower
// him in a section, and where his line is in the window
const him = s => [...s?.querySelectorAll('.mah') || []].filter(g => g.mah && !g.closest('.enter')).at(-1)?.mah;
const where = m => { const c = m.g.parentNode.getScreenCTM?.(); return c ? { x: c.a * m.x + c.c * (m.y + m.oy) + c.e, y: c.b * m.x + c.d * (m.y + m.oy) + c.f, s: m.s * Math.hypot(c.a, c.b) } : null; };

// For a section that needs no spreading ground (get): he is not there before he has gone out of the window in the section above. Then he drops in. Scroll back up to the other one and he has gone from here again.
export const late = (section, land, scene) => {
  const m = him(section), old = him(section.previousElementSibling); if (!m || !old || quiet.matches) return; let away = false, first = land;
  const look = () => {
    // In a tall window the previous scene may never scroll out of sight.
    // Hand over once the final menu fits, and reverse it on the way back.
    const ready = scene && scene.getBoundingClientRect().bottom <= innerHeight;
    if (scene) section.previousElementSibling.classList.toggle('handed-over', ready);
    const p = where(him(section.previousElementSibling) || old);
    const hide = !ready && p && p.y > (away ? 60 : 110);
    if (!p || hide === away) return;
    away = hide; section.classList.toggle('him-away', away);
    if (away) m.gone(true); else { m.back(-(m.y + 20 * m.s), first); first = null; }
  };
  look(); addEventListener('scroll', look, { passive: true });
  if (scene) addEventListener('resize', look);
};

// For a section that brings him itself (find): as soon as he is to be seen here, he goes from the section before, and comes back there when this one is out of sight.
export const one = section => {
  const before = section.previousElementSibling; if (!before || quiet.matches) return; let away = false;
  const look = () => { const m = him(before), me = him(section); if (!m || !me) return; const top = section.getBoundingClientRect().top, d = section.getBoundingClientRect().top - (where(m)?.y ?? 0) + 200 * m.s; if (!away && top < innerHeight * .62) { away = true; m.leave(Math.max(60, d)); } else if (away && top > innerHeight * .9) { away = false; m.back(-(m.y + 20 * m.s)); } };
  look(); addEventListener('scroll', look, { passive: true });
};

export default (section, { way = 'drop', place, landed, sheet, done }) => {
  const svg = el('svg', { class: 'over enter', 'aria-hidden': 'true' }), turner = el('g', {}, svg), mah = new Mah(turner, 1, 11), top = () => section.getBoundingClientRect().top;
  let rest = null, phase = 'wait', x = 0, last = null, speed = 0, t, moving = false, still = 0, turn = 0, home = false, peek = null, night = null, from = null, away = false;
  const before = section.previousElementSibling, old = () => him(before), under = m => before.getBoundingClientRect().bottom - where(m).y + 200 * m.s;
  const there = () => { const p = place(); mah.x = p.x; mah.y = p.y; mah.s = p.s; phase = night ? 'night' : 'done'; section.style.overflow = ''; if (!night) t?.end(); if (night) svg.style.visibility = 'hidden'; else svg.remove(); done(mah); pair(true); };
  // One of him. Seen here: gone from up there. Out of sight here: back up there.
  const send = kind => !before.dispatchEvent(new Event(kind, { cancelable: true })), gone = on => { away = on; before.classList.toggle('him-away', on); };
  const pair = now => {
    if (/wait|crouch|fall|peek/.test(phase)) return; const m = old(), me = phase == 'done' || phase == 'night' ? him(section) || mah : mah; if (!m) return; const p = where(me); if (!p) return; const head = p.y - 190 * p.s - innerHeight;
    if (!away && head < 60) { gone(true); if (!send('leave')) now ? m.gone(true) : m.leave(under(m)); } else if (away && head > 110) { gone(false); if (!send('back')) m.back(under(m)); }
  };
  if (!quiet.matches && before) { let waiting = false; addEventListener('scroll', () => { if (!waiting) { waiting = true; requestAnimationFrame(() => { waiting = false; pair(); }); } }, { passive: true }); }
  if (quiet.matches) return; // the section shows its finished picture itself
  if (!section.classList.contains('dry')) return queueMicrotask(there);
  section.entering = true; section.append(svg);
  // the lowest place he can stand on now: his floor, or the edge of the window
  const edge = () => { const p = place(); return Math.max(150 * p.s, Math.min(p.floor ?? p.y, innerHeight - LOW - top())); }, seen = () => { const p = place(); return innerHeight - LOW - top() >= (p.floor ?? p.y) + 2; };
  // beside the words: his own place if it is free, else the side with more room
  const lane = () => {
    const p = place(), b = section.getBoundingClientRect(), half = 104 * p.s, W = b.width, words = [...section.querySelectorAll('h2, .lead, .chips button, .asks button, .seg, h3')].filter(e => e.offsetWidth).flatMap(e => { const r = document.createRange(); r.selectNodeContents(e); return [...r.getClientRects()]; }).filter(r => r.top - b.top < innerHeight * .6);
    const side = 26 + half, cost = x => words.reduce((a, r) => a + Math.max(0, Math.min(r.right - b.left, x + half) - Math.max(r.left - b.left, x - half)), 0);
    let best = p.x, least = cost(p.x) - 24; for (const q of [W * .5, W - side - W * .06, W - side, side]) if (cost(q) < least) { best = q; least = cost(q); } return clamp(best, side, W - side);
  };
  // On a narrow page the words are as wide as the page. When the scrolling stops and he stands on them, he hops to the nearest free place above.
  const words = () => { const b = section.getBoundingClientRect(); return [...section.querySelectorAll('h2, h3, p, button')].filter(e => e.offsetWidth).flatMap(e => { const r = document.createRange(); r.selectNodeContents(e); return [...r.getClientRects()]; }).map(r => [r.left - b.left, r.top - b.top, r.right - b.left, r.bottom - b.top]); };
  const aside = () => {
    const s = mah.s, half = 98 * s, W = section.offsetWidth, all = words(), free = (q, y) => !all.some(r => r[0] < q + half && r[2] > q - half && r[1] < y + 4 && r[3] > y - 184 * s); if (free(x, mah.y)) return;
    for (let y = mah.y; y > 190 * s; y -= 10) for (const q of [W - half - 14, W - half - 5, W / 2, half + 14]) if (free(q, y)) { rest = y; x = q; mah.look(0, -10); mah.hop(q, () => Math.min(rest, edge()), { h: 60 * s, wait: 90, eyes: false, land: () => { mah.look(0, 0); mah.blink(); } }); return; }
  };
  // He is down. The faster he came, the flatter he gets.
  const down = (k, dir = 0) => {
    turn = 0; mah.s = place().s; section.style.overflow = ''; mah.landed(k, dir); mah.sy.speed -= 3 * k; mah.open.go(.06, .07); mah.cue(150, () => { mah.open.go(1, .12); mah.wide.go(1, .3); mah.look(0, 0); });
    if (night) night.free = true; else splash(section, mah.x, mah.y - 4); landed?.(mah.x, mah.y); if (home) there(); else phase = 'ride';
  };
  const go = () => {
    const p = place(), W = section.offsetWidth; home = seen(); mah.s = p.s; phase = 'fall';
    const m = !from && old(), at = m && where(m), up_there = at && at.y > 40 && at.y - 186 * at.s < innerHeight && m.g.getClientRects().length;
    if (way == 'climb' && !from) { from = { climb: true }; if (m) { gone(true); const own = send('leave'); if (!own) m.leave(under(m)); if (up_there) { phase = 'crouch'; let left = 1000; const gone_ = () => { left -= 40; left > 0 && m.g.getClientRects().length && Math.abs((where(m)?.y ?? -99) - innerHeight / 2) < innerHeight / 2 + 60 ? mah.cue(40, gone_) : go(); }; mah.cue(own ? 300 : 240, gone_); return; /* not before the other one is under the ground */ } } }
    if (up_there) { // from where he stands: a look down, a crouch, and over the edge
      phase = 'crouch'; mah.take(m); mah.s = at.s; from = { m, s: at.s, room: at.y - 120 * at.s }; gone(true); m.gone(true); section.style.overflow = 'visible'; mah.open.go(1, .1); mah.wide.go(1.08, .12); mah.look(0, 14, .08); mah.rot.go(0, .16); mah.lrot.go(0, .12);
      mah.cue(50, () => { mah.sy.go(.76, .15, .9); mah.gap.go(-14, .14, .9); }); mah.cue(180, go); return; }
    if (m) { gone(true); send('leave'); m.gone(true); }
    if (way == 'climb') { mah.x = x = clamp(home ? p.x : lane(), 110 * p.s, W - 110 * p.s); peek = { deep: new Spring(230 * p.s, .34, .72) }; peek.deep.go(66 * p.s); phase = 'peek'; mah.y = Math.min(innerHeight - top(), section.offsetHeight) + peek.deep.v; mah.look(0, -12); mah.gap.set(0); const late = top() < innerHeight * .35, T = late ? 170 : 430; // late: the page is there already, only his eyes and out
      if (!late) { mah.cue(120, () => mah.look(-15, -4, .08)); mah.cue(250, () => mah.look(15, -4, .08)); } mah.cue(T - 80, () => { mah.look(0, -13, .08); peek.deep.go(110 * p.s, .14, 1); });
      mah.cue(T, () => { splash(section, x, mah.y - 40 * p.s); home = seen(); const to = home ? () => place().y : edge, up = Math.max(80 * p.s, Math.min(210 * p.s, edge() * .4)); phase = 'fall'; mah.x = x; mah.hop(() => home ? place().x : x, to, { h: home ? Math.max(up, (mah.y - place().y) * .3 + 34 * p.s) : up, wait: 0, eyes: false, land: () => down(1.1) }); mah.cue(120, () => mah.look(0, 12, .12)); });
      return; }
    if (from) { // off he goes
      const f = from; from.fly = true; send('leave'); const [x0, y0] = [mah.x, mah.y]; x = home ? p.x : lane(); const to = home ? { x: () => place().x, y: () => place().y } : { x: () => x, y: edge }, deep = to.y() - y0, up = Math.max(34 * f.s, Math.min((way == 'thrown' ? 150 : 74) * f.s, f.room)), T = clamp(Math.sqrt(2 * up / PULL) + Math.sqrt(2 * Math.max(up, up + deep) / PULL), .4, 1.05) * (way == 'blind' ? 1.12 : 1);
      if (way == 'blind') night = { e: y0, sag: new Spring(70, .3, .8), v: 0, was: getComputedStyle(section).backgroundColor, h2: section.querySelector('h2') };
      mah.sy.go(1.16, .12, .8); mah.gap.go(20, .14, .8); mah.wide.go(1.1, .1); mah.air = { x0, y0, x1: to.x, y1: to.y, h: arc(up, deep), T, t: 0, land: () => down(1.25, Math.sign(x - x0)) }; return;
    }
    const to = home ? { x: () => place().x, y: () => place().y } : { x: () => x, y: edge }; x = home ? p.x : lane(); mah.y = -20 * p.s; const deep = to.y() - mah.y; mah.x = way == 'thrown' ? clamp(x + (x > W / 2 ? -1 : 1) * Math.min(W * .62, 900), W * .06, W * .94) : x;
    mah.look(0, 13, .1); mah.gap.set(8); mah.wide.set(1.1); if (way == 'blind') night = { e: mah.y, sag: new Spring(70, .3, .8), v: 0, was: getComputedStyle(section).backgroundColor, h2: section.querySelector('h2') };
    const slow = way == 'blind' ? 1.45 : 1; mah.air = { x0: mah.x, y0: mah.y, x1: to.x, y1: to.y, h: way == 'blind' ? 0 : deep / 4, T: way == 'thrown' ? clamp(Math.sqrt(2 * deep / PULL) * 1.12, .4, .8) : clamp(Math.sqrt(2 * deep / PULL), .3, .66) * slow, t: 0, land: () => down(1.25, way == 'thrown' ? Math.sign(x - mah.air?.x0 || 0) : 0) };
  };
  // On the way down his line pulls and his lid trails: further open, longer and with wider eyes the faster he goes.
  const falling = dt => {
    const a = mah.air; if (!a) return; const p = a.t / a.T; if (phase == 'fall' && from?.s) mah.s = mix(from.s, place().s, clamp(p * 1.3)); const v = Math.abs((mah.y - (a.last ?? mah.y)) / dt); a.last = mah.y; if (phase != 'fall') return;
    if (way == 'thrown') { turn = 360 * Math.sign(x - a.x0 || 1) * (p < .82 ? p / .82 : 1); mah.gap.go(p < .8 ? 12 : 26, .12, .8); mah.look(p < .8 ? 0 : 10 * Math.sign(x - a.x0), p < .8 ? 0 : 13, .1); mah.sy.go(p < .8 ? .96 : 1.12, .14, .8); return; }
    if (way == 'blind') { mah.gap.go(-8, .12, .9); mah.sy.go(1.05 + .06 * Math.sin(p * 9), .12); mah.rot.go(5 * Math.sin(p * 11), .12); mah.wide.go(1.14, .1); return; }
    mah.gap.go(clamp(6 + v * .022, 6, 42), .1, .85); mah.sy.go(1 + clamp(v / 9000, 0, .17), .1, .9); mah.wide.go(1 + clamp(v / 7000, 0, .22), .12); mah.lrot.go(3 * Math.sin(mah.t * 21), .1); mah.look(0, 14, .1);
  };
  // The night hangs from his mouth. When he lets go it runs down to the end of the section.
  const pull = dt => {
    const q = night, W = section.offsetWidth, H = section.offsetHeight, g = section.querySelector(':scope > .ground'); if (!g) { night = null; return; }
    if (!q.free) q.e = mah.y - 10 * mah.s; else { q.v += 5200 * dt; q.e += q.v * dt; q.sag.go(-30, .3, .5); } q.sag.step(dt);
    const e = q.e, up = e - q.sag.v * (q.free ? 1 : clamp(e / 200)), px = clamp(mah.x, 40, W - 40), d = `M0 0H${W}V${n(up)}Q${n(mix(W, px, .55))} ${n(e)} ${n(px)} ${n(e)}Q${n(mix(0, px, .45))} ${n(e)} 0 ${n(up)}Z`;
    g.style.visibility = 'visible'; g.style.clipPath = `path("${d}")`; sheet?.(d);
    if (!q.on && e > q.h2.offsetTop + q.h2.offsetHeight * .4 + (q.h2.offsetParent == section ? 0 : q.h2.offsetParent?.offsetTop || 0)) { q.on = true; section.dataset.ground = g.dataset.ground; section.classList.remove('dry'); section.classList.add('wet'); section.style.background = q.was; section.dispatchEvent(new Event('ground')); }
    if (q.free && up > H + 20 && e > H + 40) { night = null; section.style.background = ''; section.classList.remove('wet'); g.remove(); sheet?.(''); if (phase == 'night') { phase = 'done'; t.end(); svg.remove(); } }
  };
  // His floor is here. A look to his place, and over.
  const over = () => {
    const p = place(), dx = p.x - mah.x, dir = Math.sign(dx), far = Math.abs(dx); phase = 'over'; mah.landed(clamp(Math.abs(speed) / 900, .25, .9), 0);
    if (far < 12 * p.s && Math.abs(p.y - mah.y) < 4) { mah.cue(90, () => there()); return; }
    const up = clamp(far * .3, 70 * p.s, Math.max(90 * p.s, p.over ?? innerHeight * .34)); mah.cue(110, () => mah.look(16 * dir, 0, .1));
    mah.hop(() => place().x, () => place().y, { h: up, T: Math.max(fall(up), far / 1900), wait: 250, eyes: false, land: there });
  };
  t = toy(section, {
    size() {},
    step(dt) {
      if (phase == 'done') return; const y = top();
      // Keep the entrance within one heading's scroll distance on tall screens.
      // A jump to a section can pass the whole approach in a single frame.
      const visible = innerHeight - y;
      if (phase == 'wait') {
        if (visible < Math.min(180, innerHeight * .25) || y <= -section.offsetHeight) return;
        if (y < -innerHeight * .3) splash(section, 0, 0, true);
        section.classList.contains('dry') ? go() : there();
      }
      // Keep the jump, but reveal the content as soon as the reader reaches it.
      // The night scene draws its own moving edge.
      if (way != 'blind' && section.classList.contains('dry') && visible >= Math.min(520, innerHeight * .65)) {
        splash(section, mah.x || section.offsetWidth * .6, Math.min(visible, section.offsetHeight), y <= 0);
      }
      if (phase == 'crouch' && from?.m) { const q = where(from.m), b = section.getBoundingClientRect(); if (q) { mah.x = q.x - b.left; mah.y = q.y - b.top; } }
      if (phase == 'peek') { peek.deep.step(dt); mah.y = Math.min(innerHeight - y, section.offsetHeight) + peek.deep.v; }
      if (phase == 'fall' || phase == 'ride') { const e = edge(); if (last != null) speed += ((e - last) / dt - speed) * Math.min(1, dt * 9); last = e;
        if (phase == 'ride') { if (rest != null && y + rest < 90) rest = null; if (!mah.air) mah.y = rest == null ? e : Math.min(rest, e); if (rest == null && still > .4 && !mah.air && mah.t > .6 && section.offsetWidth < 760) aside(); if (Math.abs(speed) > 30 && mah.t > .6) { mah.gap.go(clamp(speed * .012, -8, 15), .22, .7); mah.rot.go(clamp(speed * .004, -4, 4) * (x < section.offsetWidth / 2 ? 1 : -1), .3); mah.look(0, clamp(speed * .03, -10, 12)); moving = true; } else if (moving) { moving = false; mah.gap.go(0, .32, .5); mah.rot.go(0, .4, .6); mah.look(0, 0); }
          const p = place(), low = innerHeight - y; still = Math.abs(speed) < 20 ? still + dt : 0;
          if (mah.t > .75 && (low >= (p.floor ?? p.y) + 2 || still > .6 && low > p.y + 20 && y < innerHeight * .3)) over(); } }
      if (phase != 'night') mah.step(dt); falling(dt); if (night) pull(dt);
    },
    draw() { if (phase == 'wait' || phase == 'done' || phase == 'night' || phase == 'crouch' && !from?.m) { svg.style.visibility = 'hidden'; return; } svg.style.visibility = ''; mah.draw(); turner.setAttribute('transform', turn ? `rotate(${n(turn)} ${n(mah.x)} ${n(mah.y - 92 * mah.s)})` : ''); }
  });
};
