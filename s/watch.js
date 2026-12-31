/* 1b. Watch. The app's own entrance, played over the app's own pictures: he stands on the quiet page, leaps to the Macs, wakes each with his weight, is glad,
   leaps to the head of the page, and from where he lands the live edge runs off and opens it (WatchEntrance.swift, WatchBeat). Plays once by itself.
   Then the window is yours: Stop, Start, Replay opening and one agent can be pressed where they are drawn. Everything is in points of the picture, 2360 x 1520 (the final build, 202612302039). */
import { Mah, Spring, toy, el, clamp, mix, n, quiet } from '../kit/mah.js';
import { late } from '../kit/enter.js';
import { root } from '../kit/words.js';
import { macBook, macMini, R } from '../kit/props.js';

const HOME = { x: 451.5, y: 211, s: .401 }, REST = { x: 1363.5, y: 662, s: 1.19 }, EDGE = [410, 2021], TOP = 104, LEFT = 368;
const SET = [ // where a Mac stands on the quiet page, on the stage, and in its row (x, foot, size)
  { rest: [1032, 1103, .47], big: [846, 1122, 1.75], row: [465, 471, .483], w: 236, h: 140, draw: macBook, icon: 't3' },
  { rest: [1364, 1103, .53], big: [1363, 1122, 1.98], row: [465, 713, .545], w: 176, h: 78, draw: macMini, icon: 'codex' },
  { rest: [1696, 1103, .47], big: [1880, 1122, 1.75], row: [465, 955, .483], w: 236, h: 140, draw: macBook, icon: 'claude' }
];

export default section => {
  const $ = s => section.querySelector(s), win = $('.watch-win'), slide = $('.watch-slide'), svg = $('#watch-film'), pics = Object.fromEntries([...win.querySelectorAll('picture')].map(p => [p.dataset.s, p])), keys = [...win.querySelectorAll('.watch-do')];
  svg.replaceChildren(); const cover = el('rect', { class: 'cover', y: TOP, height: 1520 - TOP }, svg), patch = el('rect', { class: 'cover', x: 1230, y: 466, width: 268, height: 204 }, svg), stage = el('g', {}, svg), edge = el('g', { class: 'edge' }, svg); el('rect', { x: -2, y: 357, width: 4, height: 841 }, edge); el('path', { d: 'M0 346L11 357L0 368L-11 357Z' }, edge);
  const spot = el('rect', { class: 'cover', x: 404, y: 142, width: 96, height: 76 }, svg), mah = new Mah(svg, REST.s, 77), run = new Spring(0, .62, 1), go = new Spring(0, .5, .86);
  const macs = SET.map(m => { const g = el('g', {}, stage); return { ...m, g, on: new Spring(0, .2), dip: new Spring(0, .3, .4), lit: -1 }; });
  const img = k => pics[k].querySelector('img'); img('live').loading = 'eager'; // it is hidden at first, and a lazy picture that is hidden never comes
  let grow = null, now = '', film = 0, playing = false, seen = false, landed = quiet.matches || !section.previousElementSibling, pointer = null;

  /* the state that is seen, and the buttons that are drawn in it */
  const BUTTONS = { rest: ['start'], live: ['stop', 'replay', 'pick'], picked: ['stop', 'replay', 'pick'], stopped: ['again'] };
  const show = (s, focus) => {
    now = win.dataset.now = s; for (const k in pics) pics[k].hidden = k != s && !(playing && k == 'rest'); if (s != 'live') pics.live.hidden = s != 'live' && !playing;
    for (const b of keys) { b.hidden = !BUTTONS[s].includes(b.dataset.do) || playing; if (b.dataset.do == 'pick') b.setAttribute('aria-pressed', s == 'picked'); }
    spot.style.display = s == 'rest' || playing ? 'none' : ''; patch.style.display = s == 'rest' ? '' : 'none'; if (focus) win.querySelector(`[data-do=${focus}]`)?.focus({ preventScroll: true });
  };
  const place = p => { mah.x = p.x; mah.y = p.y; mah.s = p.s; };
  const clear = () => { film++; grow = null; playing = false; mah.drop(); mah.air = null; stage.style.display = cover.style.display = edge.style.display = 'none'; pics.live.style.clipPath = ''; };
  const quietly = () => { clear(); place(HOME); mah.look(0, 0); show('live'); };

  /* ---- the entrance */
  const top = i => { const m = macs[i], [x, y, s] = m.big; return { x, y: y - m.h * s + m.dip.v }; };
  function play(focus) {
    if (quiet.matches) { quietly(); if (focus) win.querySelector('[data-do=stop]').focus({ preventScroll: true }); return; }
    const again = now != 'rest'; clear(); playing = true; const id = film, live = fn => () => { if (id == film) fn(); }, at = (ms, fn) => mah.cue(ms, live(fn));
    for (const k in pics) pics[k].hidden = k != 'live'; pics.live.style.clipPath = 'inset(0 100% 0 0)'; pics.rest.hidden = false; for (const b of keys) b.hidden = true; spot.style.display = patch.style.display = 'none';
    macs.forEach(m => { m.on.set(0); m.dip.set(0); m.lit = -1; }); go.set(0).go(1); run.set(0); stage.style.display = cover.style.display = ''; edge.style.display = 'none';
    if (again) mah.look(0, 13); slide.scrollTo?.({ left: slide.scrollWidth > slide.clientWidth ? 250 : 0, behavior: 'smooth' });
    const on = i => { macs[i].on.go(1); macs[i].dip.speed += 520; }, hop = (i, wait, then) => mah.hop(() => top(i).x, () => top(i).y, { h: i ? 250 : 300, T: i ? .44 : .5, wait, land: live(() => { if (grow) { mah.s = grow[1]; grow = null; } on(i); then(); }) });
    grow = [mah.s, 2.1, mah.air]; hop(0, 260, () => at(150, () => hop(1, 170, () => at(150, () => hop(2, 170, () => at(330, () => { mah.joy(2, 58); at(1020, leave); })))))); mah.look(-12, 12);
    const leave = () => { grow = [mah.s, HOME.s, mah.air]; go.go(2, .62, .95); mah.look(-14, -8); mah.hop(HOME.x, HOME.y, { h: 210, T: .78, wait: 190, eyes: false, land: live(() => {
      grow = null; mah.s = HOME.s; run.set(0).go(1, .74, 1); edge.style.display = ''; mah.look(16, 4); at(980, () => { clear(); place(HOME); show('live', focus && 'stop'); mah.look(16, 5); mah.cue(420, () => mah.look(0, 0)); }); }) }); };
  }
  const begin = () => { if (seen && landed && now == 'rest' && !playing) { mah.look(0, 0); mah.cue(650, () => mah.look(0, 13)); mah.cue(1150, () => now == 'rest' && !playing && play()); } };

  win.addEventListener('click', e => { // one place for all buttons in the picture
    const b = e.target.closest('.watch-do'); if (!b) return; const by = e.detail == 0, d = b.dataset.do;
    if (d == 'start' || d == 'replay') return play(by); if (d == 'stop') { show('stopped', by && 'again'); mah.look(16, 2); mah.cue(500, () => mah.blink()); mah.cue(800, () => mah.look(0, 0)); }
    if (d == 'again') { show('live', by && 'stop'); if (!quiet.matches) mah.joy(1, 40); } if (d == 'pick') { show(now == 'picked' ? 'live' : 'picked', by && 'pick'); mah.look(14, 13); mah.cue(900, () => mah.look(0, 0)); }
  });
  section.addEventListener('pointermove', e => { pointer = [e.clientX, e.clientY]; }, { passive: true });

  if (quiet.matches || !section.animate) quietly(); else { clear(); place(REST); show('rest'); }
  if (innerWidth <= 760) slide.scrollLeft = now == 'rest' ? 330 : 140;
  // Observe the visible frame. On a phone most of the 900px picture is off to the side.
  const io = new IntersectionObserver(es => { if (es.at(-1).isIntersecting) { io.disconnect(); seen = true; for (const k of ['picked', 'stopped']) img(k).loading = 'eager'; img('live').decode?.().catch(() => {}).then(begin); } });
  toy(win, {
    size() {},
    step(dt) {
      run.step(dt); go.step(dt); if (grow && mah.air && mah.air != grow[2]) mah.s = grow[0] * (grow[1] / grow[0]) ** clamp(mah.air.t / mah.air.T); /* the same share in every frame, so nobody sees him swell, and never in the leap before (grow[2]) */ for (const m of macs) { m.on.step(dt); m.dip.step(dt); }
      if (!playing && now != 'rest' && pointer && !mah.cues.length && !quiet.matches) { const r = win.getBoundingClientRect(), k = 2360 / r.width; mah.lookAt((pointer[0] - r.left) * k, (pointer[1] - r.top) * k); }
      mah.step(dt);
    },
    draw() {
      if (playing) {
        const p = go.v, x = run.v > 0 ? mix(EDGE[0], 2360, clamp(run.v)) : LEFT; cover.setAttribute('x', n(x)); cover.setAttribute('width', n(Math.max(0, 2360 - x))); pics.live.style.clipPath = run.v > 0 ? `inset(0 ${n(100 - x / 23.6)}% 0 0)` : 'inset(0 100% 0 0)';
        edge.setAttribute('transform', `translate(${n(Math.min(x, EDGE[1]))} 0)`); edge.style.opacity = x > EDGE[1] ? 0 : 1; cover.style.opacity = n(clamp(p * 5));
        for (const m of macs) { const a = p <= 1 ? m.rest : m.big, b = p <= 1 ? m.big : m.row, q = p <= 1 ? clamp(p, 0, 1.2) : p - 1, lit = Math.round(clamp(m.on.v) * 12) / 12, X = mix(a[0], b[0], q), Y = mix(a[1], b[1], q), s = mix(a[2], b[2], q), z = 1 - clamp(m.dip.v / 260, -.12, .2);
          if (m.lit != lit) { m.lit = lit; const book = m.draw == macBook, card = lit ? `<g opacity="${lit}">${book ? R(62, 35, 112, 64, 14, '#e1e1e6') : ''}<image href="${root}media/${m.icon}.webp" x="${book ? 74 : 54}" y="${book ? 48 : 30}" width="${book ? 38 : 32}" height="${book ? 38 : 32}"/>${R(book ? 124 : 92, book ? 52 : 35, book ? 36 : 25, book ? 9 : 7, 3.500, '#111113')}${R(book ? 124 : 92, book ? 70 : 49, book ? 24 : 16, book ? 9 : 7, 3.500, '#a2a2a8')}</g>` : ''; m.g.innerHTML = book ? m.draw(0, 0, 1, lit, card) : m.draw(0, 0, 1, lit) + `<g transform="translate(${-m.w / 2} ${-m.h})">${card}</g>`; }
          m.g.setAttribute('transform', `translate(${n(X)} ${n(Y)}) scale(${n(s)} ${(s * z).toFixed(3)})`); }
        if (run.v > .2 && stage.style.display != 'none') stage.style.display = 'none'; // the same Macs are drawn in the rows now
      }
      mah.draw();
    }
  });
  io.observe(slide); late(section, () => { landed = true; begin(); }); if (!section.classList.contains('him-away')) landed = true; // up in the menu bar he is out of sight at once, and then nobody has to land here
};
