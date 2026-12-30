/* 9b. Background activity. The columns grow to what was measured; he comes down on the lowest one and falls asleep. Touch him and he looks up for a moment. */
import { Mah, toy, clamp, quiet } from '../kit/mah.js';
import { late } from '../kit/enter.js';
export default section => {
  const stage = section.querySelector('.idle-stage'), svg = section.querySelector('#idle-him'), bar = section.querySelector('li i'), mah = new Mah(svg, .4, 23); svg.replaceChildren(mah.g); if (!quiet.matches) section.classList.add('waits');
  const doze = (ms = 1500) => { mah.look(0, 9, .5); mah.cue(ms * .5, () => mah.open.go(.35, .5)); mah.cue(ms, () => { mah.sleep(true); mah.sy.go(.95, .7, 1); }); }, wake = () => { mah.drop(); mah.sleep(false); mah.sy.go(1, .3, .6); };
  svg.addEventListener('click', e => { if (!e.target.closest('.mah')) return; wake(); if (quiet.matches) return; mah.hop(mah.x, mah.y, { h: 34, wait: 40, eyes: false, land: () => { mah.blink(); doze(1900); } }); });
  section.addEventListener('leave', wake); section.addEventListener('back', () => mah.cue(1200, () => doze()));
  const stand = () => { const a = bar.getBoundingClientRect(), b = stage.getBoundingClientRect(); mah.s = clamp(a.width / 230, .3, .5); mah.x = Math.max(a.left - b.left + 98 * mah.s, a.left - b.left + Math.min(a.width / 2, 98 * mah.s)); mah.y = a.top - b.top; };
  toy(stage, { size(w, h) { svg.setAttribute('viewBox', `0 0 ${w} ${h}`); stand(); if (quiet.matches) mah.sleep(true); }, step(dt) { stand(); mah.step(dt); }, draw() { mah.draw(); }, meet() { section.classList.remove('waits'); if (!quiet.matches) doze(2600); } }); late(section);
};
