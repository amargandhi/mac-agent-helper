/* He is the nought. He goes up on a 4 to look for the page, does not see it, and comes back. Touch him or a 4. */
import { Mah, Spring, el, toy, quiet } from './kit/mah.js';
const svg = document.querySelector('svg'), four = [...svg.querySelectorAll('text')], S = 1.46, FLOOR = 432, X = [183, 500, 817];
document.getElementById('him').remove(); const m = new Mah(svg, S, 17); m.x = X[1]; m.y = FLOOR; const sink = four.map(() => new Spring(0, .32, .45)); let at = 1, busy = false, seen = false;
const cap = (() => { const c = document.createElement('canvas').getContext('2d'), s = getComputedStyle(four[0]); c.font = `${s.fontWeight} ${s.fontSize} ${s.fontFamily}`; return c.measureText('4').actualBoundingBoxAscent; })(), TOP = FLOOR - cap;
// Where he stands on a 4: the flat top of the glyph is right of its middle.
const place = i => i == 1 ? [X[1], FLOOR] : [X[i] + 26, TOP];
const go = (i, then) => { busy = true; const [x, y] = place(i), was = at; if (was != 1) sink[was / 2].go(0); at = i; m.hop(x, () => y + (i == 1 ? 0 : sink[i / 2].v), { h: i == 1 ? 46 : 120, wait: 260, land: () => { if (i != 1) { sink[i / 2].speed = 330; } m.cue(420, () => { busy = false; then?.(); }); } }); };
const search = () => { if (busy || quiet.matches) return; m.look(-14, 2); m.cue(520, () => m.look(14, 0)); m.cue(1050, () => m.blink()); m.cue(1300, () => go(2, () => { busy = true; m.look(16, -3); m.cue(650, () => m.look(-16, -3)); m.cue(1300, () => { m.blink(); m.look(0, 0); }); m.cue(1700, () => go(1, () => { busy = true; m.rot.go(-5, .2); m.cue(170, () => m.rot.go(5, .2)); m.cue(340, () => m.rot.go(-3, .2)); m.cue(500, () => m.rot.go(0, .3)); m.cue(900, () => { busy = false; }); })); })); busy = true; };
const hit = (x, w, i) => { const r = el('rect', { class: 'hit', x, y: 60, width: w, height: 380 }, svg); r.addEventListener('click', () => { if (busy || quiet.matches) return; if (i == at) { busy = true; m.joy(3); m.cue(1500, () => { busy = false; }); } else go(i); }); };
hit(50, 270, 0); hit(330, 340, 1); hit(680, 270, 2);
addEventListener('pointermove', e => { if (busy || quiet.matches) return; const b = svg.getBoundingClientRect(), k = 1000 / b.width; m.lookAt((e.clientX - b.left) * k, (e.clientY - b.top) * k); }, { passive: true });
toy(svg, { size() {}, step(dt) { sink.forEach(s => s.step(dt)); m.step(dt); if (at != 1 && !m.air) m.y = TOP + sink[at / 2].v; }, draw() { four.forEach((f, i) => f.setAttribute('transform', `translate(0 ${sink[i].v.toFixed(2)})`)); m.draw(); }, meet() { if (!seen) { seen = true; m.cue(900, search); } } });
