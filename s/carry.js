/* 9. Three Macs on one wire. He takes a chat from one, goes over the wire with it on his head and lets it fall into the next. Touch a Mac and he goes there. */
import { Mah, Spring, toy, el, clamp, mix, n, quiet } from '../kit/mah.js';
import { one } from '../kit/enter.js';
import { macBook, macMini, chatCard } from '../kit/props.js';
const TINT = ['weather', 'renders', 'recipes', 'website'];
export default section => {
  const stage = section.querySelector('.carry-stage'), svg = section.querySelector('#carry-scene'); svg.replaceChildren();
  const ground = el('line', { class: 'floor' }, svg), wires = [0, 1].map(() => el('path', { class: 'wire' }, svg)), macs = ['air', 'mini', 'pro'].map((k, i) => { const g = el('g', { class: 'mac' }, svg); g.innerHTML = k == 'mini' ? macMini(0, 0, 1, 1) : macBook(0, 0, 1, 1); g.addEventListener('click', () => go(i)); return { g, h: k == 'mini' ? 78 : 140, w: k == 'mini' ? 176 : 236, sag: new Spring(0, .3, .32), x: 0 }; });
  const card = el('g', {}, svg), mah = new Mah(svg, .5, 41), push = new Spring(0, .3, .35), lag = new Spring(0, .26, .4), tip = new Spring(0, .34, .35); let W = 0, H = 0, k = 1, at = 1, to = 1, u = 1, v = 0, step = 0, tint = 0, fall = null, wait = 1.2, dir = 1;
  const paint = () => { card.innerHTML = chatCard(92, 58, `var(--${TINT[tint % 4]})`); }; paint();
  const top = i => H - 6 - macs[i].h * k * (1 - macs[i].sag.v), edge = i => macs[i].w * k / 2 - 14 * k;
  const line = i => { const a = macs[i], b = macs[i + 1]; return [a.x + edge(i), top(i) + 5, b.x - edge(i + 1), top(i + 1) + 5]; };
  const wireY = (i, x) => { const [x0, y0, x1, y1] = line(i), q = clamp((x - x0) / (x1 - x0)), p = clamp((mah.x - x0) / (x1 - x0), .001, .999), on = mah.x > x0 && mah.x < x1 ? push.v * 4 * p * (1 - p) : 0; return mix(y0, y1, q) + 9 * k * 4 * q * (1 - q) + on * (q < p ? q / p : (1 - q) / (1 - p)); };
  const under = x => { for (let i = 0; i < 3; i++) if (Math.abs(x - macs[i].x) <= edge(i)) return top(i); return wireY(x < macs[1].x ? 0 : 1, x) - 2; };
  const go = i => { if (quiet.matches || i == at && v == 0) { macs[i].sag.speed += 2; if (v == 0 && !quiet.matches && !mah.air) mah.hop(mah.x, mah.y, { h: 46 * mah.s, wait: 60, land: () => { macs[at].sag.speed += 1.6; } }); return; } to = i; wait = 0; };
  toy(section, {
    size(w) { W = stage.clientWidth; H = stage.clientHeight; svg.setAttribute('viewBox', `0 0 ${W} ${H}`); k = clamp(W / 1080, .4, 1.12); mah.s = clamp(k * .62, .34, .62); macs.forEach((m, i) => { m.x = [macs[0].w * k / 2, W / 2, W - macs[2].w * k / 2][i]; }); ground.setAttribute('x1', 0); ground.setAttribute('x2', W); ground.setAttribute('y1', H - 5); ground.setAttribute('y2', H - 5); mah.x = macs[at].x; mah.y = top(at); },
    step(dt) {
      for (const m of macs) m.sag.step(dt); push.step(dt); lag.step(dt); tip.step(dt);
      if (!quiet.matches && !mah.air) {
        if (v == 0 && (wait -= dt) <= 0) { if (to == at) { if (at == 2) dir = -1; if (at == 0) dir = 1; to = at + dir; } v = Math.sign(to - at) * 1; mah.look(15 * v, 6); mah.gap.go(4, .2); }
        if (v) {
          const goal = macs[to].x, left = Math.abs(goal - mah.x), speed = Math.min(300 * k + 60, 80 + left * 4), onWire = !macs.some((m, i) => Math.abs(mah.x - m.x) < edge(i)); mah.x += Math.sign(goal - mah.x) * Math.min(left, speed * dt); step += dt * speed / (64 * k + 20);
          mah.y = under(mah.x) - Math.abs(Math.sin(step * Math.PI)) * 9 * mah.s; mah.rot.go(-6 * v * Math.sin(step * Math.PI * .5) + 5 * v, .2); push.go(onWire ? 24 * k + 10 : 0); if (Math.floor(step) != Math.floor(step - dt * speed / (64 * k + 20))) { push.speed += 90 * k; mah.sy.speed -= .7; tip.speed += 40 * (Math.floor(step) % 2 ? 1 : -1); }
          if (left < 1.5) { at = to; v = 0; wait = 2.6; macs[at].sag.speed += 1.4; mah.rot.go(0, .3, .5); mah.look(0, 12); fall = { t: 0, x: mah.x, y: mah.y - 158 * mah.s }; mah.cue(700, () => { mah.look(0, 0); mah.blink(); }); }
        } else mah.y = top(at);
      }
      if (fall && (fall.t += dt) > .75) { if (!fall.done) { fall.done = true; tint++; paint(); macs[at].sag.speed += 1; mah.sy.speed -= 2.4; } if (fall.t > .95) fall = null; } mah.step(dt); if (quiet.matches) { mah.x = macs[at].x; mah.y = top(at); }
    },
    draw() {
      wires.forEach((w, i) => { const [x0, , x1] = line(i); let d = ''; for (let j = 0; j <= 30; j++) { const x = mix(x0, x1, j / 30); d += (j ? 'L' : 'M') + n(x) + ' ' + n(wireY(i, x)); } w.setAttribute('d', d); });
      macs.forEach(m => m.g.setAttribute('transform', `translate(${n(m.x)} ${H - 6}) scale(${n(k * (1 + m.sag.v * .3))} ${n(k * (1 - m.sag.v))})`));
      const c = mah.s * 1.05, head = mah.y - (158 + Math.max(0, mah.gap.v)) * mah.s; let y = head, s = c, o = 1; if (fall) { const p = fall.t; if (p < .75) { const q = clamp(p / .5); y = head - 4 * 46 * mah.s * q * (1 - q); y = p > .3 ? mix(y, mah.y - 20, clamp((p - .3) / .4) ** 2) : y; s = c * (p > .5 ? 1 - .9 * clamp((p - .5) / .22) : 1); o = p > .7 ? 0 : 1; } else { s = c * clamp((p - .75) / .2); } } if (fall && fall.t < .75) svg.insertBefore(card, mah.g); 
      card.setAttribute('opacity', o); card.setAttribute('transform', `translate(${n(mah.x + mah.rot.v * .9 * mah.s)} ${n(y)}) rotate(${n(mah.rot.v + tip.v * .1)}) scale(${n(s)})`); mah.draw();
    }
  });
  one(section);
};
