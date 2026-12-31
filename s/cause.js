/* 5. Model, limit or Mac. He bursts out of the floor and stands on the highest reading of the chat you chose. Choose another: the columns move and he goes to what is highest there. No verdict. */
import { Mah, Spring, toy, clamp, n, quiet } from '../kit/mah.js';
import enter from '../kit/enter.js';
import { t } from '../kit/words.js';
// look: the reading that is furthest from an ordinary day, where he goes. v: heights of the columns (failed tool calls: 40% is the top). t: what stands on them:
// failed tool calls, of how many · the limit from, to · processor · memory pressure · heat · agents at once. The same chats as in the list above.
const CHATS = [
  { look: 2, model: 'GPT-6.3 Astra', account: 'Codex', mac: 'mini', v: [8, 31, 100, 94, 78, 83], t: ['3 of 88', '22% → 31%', '100%', '94%', 'Hot', '5'] },
  { look: 1, model: 'Opus 5.5', account: 'Personal', mac: 'Air', v: [6, 100, 34, 41, 24, 17], t: ['1 of 39', '71% → 100%', '34%', '41%', 'Cool', '1'] },
  { look: 0, model: 'Opus 5.5', account: 'Work', mac: 'mini', v: [78, 24, 38, 46, 24, 33], t: ['22 of 71', '12% → 24%', '38%', '46%', 'Cool', '2'] }
];
export default section => {
  const $ = s => section.querySelector(s), stage = $('#cause-stage'), svg = $('#cause-him'), tabs = [...section.querySelectorAll('.cause-chats button')], cols = [...stage.querySelectorAll('li')], facts = [...stage.querySelectorAll('[data-k]')]; svg.replaceChildren();
  const mah = new Mah(svg, .5, 71), H = cols.map((_, i) => new Spring(quiet.matches ? CHATS[0].v[i] : 4, .55, .55)); let now = 0, at = 2, W = 0, head = 110, seated = false, boxes = [], started = quiet.matches;
  const top = i => { const b = boxes[i]; return b ? { x: b.x, y: b.y + b.h - Math.max(5, (b.h - head) * clamp(H[i].v, 0, 104) / 100) } : { x: 0, y: 0 }; };
  const measure = () => { const b = section.getBoundingClientRect(); boxes = cols.map(e => { const r = e.getBoundingClientRect(); return { x: r.left - b.left + r.width / 2, y: r.top - b.top, h: r.height, w: r.width }; }); };
  function choose(k, first) {
    now = k; const c = CHATS[k]; stage.classList.toggle('two-first', c.look < 2); /* on a phone the part he goes to comes first */ measure(); tabs.forEach((b, i) => b.setAttribute('aria-pressed', i == k)); facts.forEach(e => { e.textContent = t(c[e.dataset.k]); }); cols.forEach((e, i) => { e.querySelector('b').textContent = /[a-z]/i.test(c.t[i]) ? t(c.t[i]) : c.t[i]; H[i].go(c.v[i], .5 + i * .04, .55); }); const to = c.look;
    if (quiet.matches) { at = to; H.forEach((h, i) => h.set(c.v[i])); return; } if (to == at && seated) { mah.sy.speed -= 3; return; } if (first) { at = to; return; }
    at = to; seated = false; mah.drop(); mah.air = null; const far = Math.abs(top(to).x - mah.x); mah.hop(() => top(to).x, () => top(to).y, { h: clamp(far * .2, 60, 150), T: clamp(.4 + far / 2200, .42, .7), wait: 200, land: () => { seated = true; H[to].speed -= 160; mah.look(0, 14); mah.cue(650, () => mah.look(0, 0)); } });
  }
  tabs.forEach((b, i) => b.addEventListener('click', () => { started = true; choose(i); const r = b.parentNode; if (r.scrollWidth > r.clientWidth + 2) r.scrollTo({ left: b.offsetLeft - (r.clientWidth - b.offsetWidth) / 2, behavior: quiet.matches ? 'auto' : 'smooth' }); }));
  const film = () => { if (!started) { started = true; const c = CHATS[0]; H.forEach((h, i) => mah.cue(120 + 70 * Math.abs(i - at), () => h.go(c.v[i], .55, .5))); mah.cue(900, () => mah.look(-15, 8)); mah.cue(1500, () => mah.look(14, 8)); mah.cue(2000, () => mah.look(0, 0)); } };
  toy(section, {
    size(w) { W = w; svg.setAttribute('viewBox', `0 0 ${w} ${section.offsetHeight}`); measure(); mah.s = clamp(boxes[2].w / 330, .33, .56); head = 186 * mah.s + 26; stage.style.setProperty('--head', head + 'px'); if (quiet.matches || seated) { const q = top(at); mah.x = q.x; mah.y = q.y; } },
    step(dt) { H.forEach(h => h.step(dt)); if (seated && !mah.air || quiet.matches) { const q = top(at); mah.x = q.x; mah.y = q.y; } mah.step(dt); },
    draw() { cols.forEach((e, i) => { const v = n(clamp(H[i].v, 0, 104)); if (e.last != v || e.mine != (i == at)) { e.last = v; e.mine = i == at; e.style.setProperty('--v', v); e.classList.toggle('in', (boxes[i].h - head) * v / 100 > (i == at ? 74 : 104)); } }); mah.draw(); }
  });
  if (quiet.matches) return; mah.g.style.visibility = 'hidden'; H[2].set(60);
  enter(section, { way: 'climb', place: () => { const q = top(at); return { x: q.x, y: q.y, s: mah.s, floor: boxes[at].y + boxes[at].h }; }, done(him) { mah.g.style.visibility = ''; const s = mah.s; mah.take(him); mah.s = s; seated = true; mah.landed(1.1, 0); H[at].speed -= 200; film(); } });
};
