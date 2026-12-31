/* 3. One record. He drops in on Pro, hops to mini and Air, and each landing shakes that Mac's chats out into the list. Then the list is yours: a heading sorts it, and he comes and stamps on that heading. */
import { Mah, Spring, toy, el, clamp, n, quiet } from '../kit/mah.js';
import { macBook, macMini } from '../kit/props.js';
import { late } from '../kit/enter.js';
import { t as say, order } from '../kit/words.js';

export default section => {
  const $ = s => section.querySelector(s), macs = $('#record-macs svg'), svg = $('#record-him'), body = $('#record-list tbody'), heads = [...section.querySelectorAll('#record-list thead th')], rows = [...body.rows]; svg.replaceChildren();
  rows.forEach(r => { r.querySelector('.p').dataset.mac = ` · ${r.dataset.mac}`; });
  const mah = new Mah(svg, .42, 61), big = new Spring(.42, .3, .9), set = [['Pro', macBook, 236, 140], ['mini', macMini, 176, 78], ['Air', macBook, 236, 140]].map(([name, draw, w, h]) => ({ name, draw, w, h, dip: new Spring(0, .34, .42), g: el('g', {}, macs) }));
  const floor = el('path', { class: 'floor' }, macs), names = set.map(m => { const t = el('text', {}, macs); t.textContent = m.name; return t; }); let W = 0, H = 0, k = 1, full = .42, at = 0, base = 0, on = null, left = 3, busy = false, seated = false;
  const off = () => { const a = macs.getBoundingClientRect(), b = section.getBoundingClientRect(); return { x: a.left - b.left, y: a.top - b.top }; }, spot = i => { const o = off(), m = set[i]; return { x: o.x + m.x, y: o.y + base - m.h * k + m.dip.v }; };
  const bed = th => { const a = th.querySelector('button').getBoundingClientRect(), b = section.getBoundingClientRect(); return { x: clamp(a.left - b.left + a.width / 2, 50, W - 50), y: a.top - b.top + (innerWidth <= 900 ? 0 : 9) }; };

  /* ---- a chat on its way: a block in the colour of its project, with its tool on it */
  function shake(i, done) {
    const m = set[i], mine = rows.filter(r => r.dataset.mac == m.name), from = spot(i); m.dip.speed += 320; left--;
    if (quiet.matches || !section.animate) { mine.forEach(r => r.classList.remove('waits')); done?.(); return; }
    const b = section.getBoundingClientRect(); mine.forEach((r, j) => {
      const chip = document.createElement('i'), img = r.querySelector('img'), a = img.getBoundingClientRect(), z = 40 * k + 8, c = r.style.getPropertyValue('--c'); chip.className = 'record-chip'; chip.style.cssText = `width:${z}px;height:${z}px;--c:${c}`; chip.append(img.cloneNode()); section.append(chip);
      const x0 = from.x - z / 2, y0 = from.y + m.h * k * .4, x1 = a.left - b.left + a.width / 2 - z / 2, y1 = a.top - b.top + a.height / 2 - z / 2, up = y0 - 90 - 34 * j, T = 760 + j * 70, N = 22, keys = [];
      for (let q = 0; q <= N; q++) { const p = q / N, s = p < .12 ? p / .12 : p > .86 ? 1 - (p - .86) / .14 * .55 : 1; keys.push({ transform: `translate(${n(x0 + (x1 - x0) * p)}px, ${n(y0 + (y1 - y0) * p * p * .999 + (up - y0) * 4 * p * (1 - p) * .72)}px) rotate(${n((1 - p) * -200 + 0)}deg) scale(${n(s)})` }); }
      chip.animate(keys, { duration: T, delay: j * 95, fill: 'both' }).onfinish = () => { chip.remove(); r.classList.remove('waits'); r.animate([{ background: `color-mix(in srgb, ${c} 34%, transparent)` }, { background: 'transparent' }], { duration: 700 }); if (j == mine.length - 1) done?.(); };
    });
  }
  const goto = (i, then) => { on = null; big.go(full); const p = spot(i), far = Math.abs(p.x - mah.x); at = i; seated = false; mah.hop(() => spot(i).x, () => spot(i).y, { h: Math.max(60, far * .24), T: clamp(.34 + far / 1500, .36, .62), wait: 170, land: () => { seated = true; then?.(); } }); };
  function film() { if (busy || !left) return; busy = true; seated = true; shake(0); mah.cue(560, () => goto(1, () => { shake(1); mah.cue(560, () => goto(2, () => { shake(2, () => { busy = false; }); mah.cue(500, () => { mah.look(-14, 13); mah.cue(700, () => mah.look(0, 0)); }); })); })); }

  /* ---- sorting */
  const value = (r, i) => { const t = r.cells[i].textContent.trim(), v = parseFloat(t); return heads[i].classList.contains('n') ? v : i == 2 ? { [say('High')]: 3, [say('Medium')]: 2, [say('Low')]: 1, '': 0 }[t] : t.toLowerCase(); };
  function sort(i) {
    const th = heads[i], most = i == 2 || heads[i].classList.contains('n'), was = th.getAttribute('aria-sort'), dir = was ? was == 'ascending' ? 'descending' : 'ascending' : most ? 'descending' : 'ascending', s = dir == 'ascending' ? 1 : -1;
    heads.forEach(h => h.removeAttribute('aria-sort')); th.setAttribute('aria-sort', dir); th.closest('table').dataset.by = 'xmetcaphr'[i]; const old = new Map(rows.map(r => [r, r.offsetTop])), next = [...rows].sort((a, b) => { const x = value(a, i), y = value(b, i); return s * (typeof x == 'string' ? order(x, y) : x - y) || rows.indexOf(a) - rows.indexOf(b); });
    const run = () => { rows.forEach(r => r.classList.remove('waits')); body.append(...next); if (quiet.matches || !body.animate) return; next.forEach((r, j) => { const d = old.get(r) - r.offsetTop; if (d) r.animate([{ transform: `translateY(${d}px)` }, { transform: 'none' }], { duration: 460, delay: j * 18, fill: 'backwards', easing: 'cubic-bezier(.3,1.25,.5,1)' }); }); };
    if (quiet.matches || busy) return run(); mah.drop(); mah.air = null; seated = false; on = th; big.go(Math.min(full, .29)); mah.hop(() => bed(th).x, () => bed(th).y, { h: 80, T: .4, wait: 60, land: () => { run(); mah.look(0, 14); mah.cue(520, () => mah.look(0, 0)); } });
  }
  heads.forEach((h, i) => h.querySelector('button').addEventListener('click', () => sort(i)));

  toy(section, {
    size(w) { W = w; H = section.offsetHeight; svg.setAttribute('viewBox', `0 0 ${w} ${H}`); },
    step(dt) { for (const m of set) m.dip.step(dt); if (!mah.air && !mah.trip) { const p = seated && !on ? spot(at) : on ? bed(on) : spot(at); if (seated || on) { if (on && !seated) { mah.x = p.x; mah.y = p.y; } else if (seated) { on = null; mah.x = p.x; mah.y = p.y; } } } big.step(dt); mah.s = big.v; mah.step(dt); },
    draw() { for (const m of set) m.g.setAttribute('transform', `translate(0 ${n(m.dip.v)})`); mah.draw(); }
  });
  toy(macs, { size(w, h) { macs.setAttribute('viewBox', `0 0 ${w} ${h}`); base = h - 34; const all = 236 + 176 + 236, gap = clamp(w * .06, 14, 46); k = Math.min((w - gap * 2 - 24) / all, (h - 60 - 34) / 140); let x = (w - all * k - gap * 2) / 2; for (const m of set) { m.x = x + m.w * k / 2; m.g.innerHTML = m.draw(m.x, base, k, 1); x += m.w * k + gap; } floor.setAttribute('d', `M0 ${n(base)}H${n(w)}`); names.forEach((t, i) => { t.setAttribute('x', n(set[i].x)); t.setAttribute('y', h - 8); }); big.set(clamp(k * .56, .26, .5)); mah.s = big.v; full = big.v; if (!busy && !on) { const p = spot(at); mah.x = p.x; mah.y = p.y; } }, step() {}, draw() {} });
  const p = spot(0); mah.x = p.x; mah.y = p.y; seated = true; if (quiet.matches) return; rows.forEach(r => r.classList.add('waits')); late(section);
  // Start as the Macs arrive. If the reader scrolls straight to the table,
  // show every row even when a jump is paused out of view.
  const io = new IntersectionObserver(entries => {
    for (const e of entries) {
      if (e.isIntersecting) film();
      else if (e.boundingClientRect.bottom <= 0) {
        rows.forEach(r => r.classList.remove('waits'));
        io.disconnect();
        break;
      }
    }
  });
  io.observe($('#record-macs'));
  io.observe($('#record-list'));
};
