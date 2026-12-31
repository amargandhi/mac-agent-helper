/* 7b. The year of activity. The same chats as everywhere on the page (kit/year.js), the prices per token of the graph before it (usage.js, RATE), one square a day.
   He stands on the day that is told. Touch a day, drag along the year or use the arrow keys, and he goes there. */
import { Mah, Spring, toy, el, clamp, mix, n, quiet } from '../kit/mah.js';
import { late } from '../kit/enter.js';
import year from '../kit/year.js';
import { t as word, weekday, count } from '../kit/words.js';
const RATE = { claude: 123 / 166, codex: 27 / 53, antigravity: 1.8 / 6 }, SHIFT = (year.days[0].date.getUTCDay() + 6) % 7, WEEKS = Math.ceil((year.DAYS + SHIFT) / 7); // weeks begin on a Monday, as in the app
const DAYS = { tokens: year.days.map(d => d.chats.reduce((s, c) => s + c.tokens, 0)), cost: year.days.map(d => d.chats.reduce((s, c) => s + c.tokens * RATE[c.a], 0)), chats: year.days.map(d => d.chats.length) };
const comma = v => String(Math.round(v)).replace(/\B(?=(\d{3})+$)/g, ','), tidy = v => String(Math.round(v * 10) / 10);
const SAY = { tokens: v => v >= 999.5 ? tidy(v / 1000) + 'B' : v >= 9.95 ? Math.round(v) + 'M' : tidy(v) + 'M', cost: v => '$' + (v < 9.995 ? v.toFixed(2) : comma(v)), chats: v => count(Math.round(v)) };
const streaks = v => { let now = 0, most = 0; for (const x of v) { now = x ? now + 1 : 0; most = Math.max(most, now); } return [now, most]; }, days = k => word(k == 1 ? '1 day' : '{n} days', { n: k });

export default section => {
  const $ = s => section.querySelector(s), svg = $('#activity-grid'), stage = $('.activity-stage'), tip = $('.activity-tip'), tabs = [...section.querySelectorAll('[data-by]')], note = $('#activity-note'); svg.replaceChildren();
  const months = el('g', {}, svg), names = el('g', {}, svg), levels = [0, 1, 2, 3, 4].map(k => el('path', { class: 'l' + k }, svg)), ring = el('rect', { class: 'on' }, svg), mah = new Mah(svg, .3, 53), sum = new Spring(0, .5, 1);
  let by = 'cost', day = year.DAYS - 1, W = 0, side = 12, pitch = 15, left = 46, top = 96, shown = -1, held = false, open = quiet.matches ? 1 : 0, met = false, lv = [];
  const at = d => ({ x: left + Math.floor((d + SHIFT) / 7) * pitch, y: top + (d + SHIFT) % 7 * pitch }), stand = d => { const p = at(d); return { x: clamp(p.x + side / 2, 104 * mah.s, W - 104 * mah.s), y: p.y - 3 }; };
  const tell = () => { const v = DAYS[by][day], c = DAYS.chats[day], many = c == 1 ? word('1 chat') : word('{n} chats', { n: c }), p = at(day); tip.replaceChildren(year.say(day)); const s = document.createElement('span'); s.textContent = c ? by == 'chats' ? many : `${by == 'tokens' ? word('{n} tokens', { n: SAY[by](v) }) : SAY[by](v)} · ${many}` : word('No usage'); tip.append(s);
    const w = tip.offsetWidth; tip.style.transform = `translate(${n(clamp(p.x + side / 2 - w / 2, 0, Math.max(0, W - w)))}px, 0px)`; ring.setAttribute('x', n(p.x - 1.5)); ring.setAttribute('y', n(p.y - 1.5)); svg.setAttribute('aria-valuenow', day); svg.setAttribute('aria-valuetext', `${year.say(day)}: ${s.textContent}`); };
  // which of the five blues a day has: a quarter of the active days each, as in the app
  const sort = () => { const v = DAYS[by], on = v.filter(x => x > 0).sort((a, b) => a - b), q = [.25, .5, .75].map(p => on[Math.floor(on.length * p)]); lv = v.map(x => x ? 1 + q.filter(z => x >= z).length : 0); };
  const paint = () => { const to = Math.ceil(open * (WEEKS + 7)), d = ['', '', '', '', '']; for (let i = 0; i < year.DAYS; i++) { const p = at(i), w = Math.floor((i + SHIFT) / 7), k = clamp(open * (WEEKS + 7) - w - (i + SHIFT) % 7 * .6); if (w > to || k <= 0) continue; const s = side * k, o = (side - s) / 2, r = Math.min(side * .24, s / 2), a = s - 2 * r; d[lv[i]] += `M${n(p.x + o + r)} ${n(p.y + o)}h${n(a)}q${n(r)} 0 ${n(r)} ${n(r)}v${n(a)}q0 ${n(r)} ${n(-r)} ${n(r)}h${n(-a)}q${n(-r)} 0 ${n(-r)} ${n(-r)}v${n(-a)}q0 ${n(-r)} ${n(r)} ${n(-r)}z`; } levels.forEach((e, k) => e.setAttribute('d', d[k])); };
  const figures = () => { const v = DAYS[by], [now, most] = streaks(DAYS.chats), top_ = v.indexOf(Math.max(...v)); sum.go(v.reduce((a, b) => a + b, 0)); if (quiet.matches) sum.set(sum.to);
    $('#activity-facts').replaceChildren(...[word({ tokens: 'Tokens', cost: 'API price estimate', chats: 'Chats' }[by]), word('{n} active days', { n: DAYS.chats.filter(Boolean).length }), word('Current streak {days}', { days: days(now) }), word('Longest streak {days}', { days: days(most) }), word('Busiest day {date}', { date: year.dayMonth(top_) })].map(s => { const li = document.createElement('li'); li.textContent = s; return li; }));
    tabs.forEach(b => b.setAttribute('aria-pressed', b.dataset.by == by)); note.style.visibility = by == 'cost' ? '' : 'hidden'; };
  const go = (d, quick) => { d = clamp(Math.round(d), 0, year.DAYS - 1); if (d == day) return; const far = Math.abs(at(d).x - at(day).x); day = d; tell(); mah.drop(); if (quiet.matches) { const p = stand(d); mah.x = p.x; mah.y = p.y; return; }
    mah.air = null; mah.hop(() => stand(day).x, () => stand(day).y, { h: clamp(24 + far * .16, 24, 74), T: clamp(.2 + far / 2200, .2, .44), wait: quick ? 20 : 90, land: () => { mah.look(0, 12); mah.cue(420, () => mah.look(0, 0)); } }); };
  const near = e => { const r = svg.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top; return clamp(Math.floor((x - left + 1.5) / pitch), 0, WEEKS - 1) * 7 + clamp(Math.floor((y - top + 1.5) / pitch), 0, 6) - SHIFT; };
  svg.addEventListener('click', e => { if (e.target.closest('.mah')) { mah.joy(1, 60); return; } if (e.clientY - svg.getBoundingClientRect().top > top - 12) go(near(e)); });
  svg.addEventListener('pointerdown', e => { held = e.pointerType == 'mouse' && !e.button; }); addEventListener('pointerup', () => { held = false; }); svg.addEventListener('pointermove', e => { if (held) go(near(e), true); });
  svg.addEventListener('keydown', e => { const d = { ArrowRight: day + 7, ArrowLeft: day - 7, ArrowDown: day + 1, ArrowUp: day - 1, PageUp: day - 28, PageDown: day + 28, Home: 0, End: year.DAYS - 1 }[e.key]; if (d == null) return; e.preventDefault(); go(d, true); });
  tabs.forEach(b => b.addEventListener('click', () => { if (b.dataset.by == by) return; by = b.dataset.by; sort(); paint(); figures(); tell(); if (!quiet.matches && !mah.air) mah.hop(mah.x, mah.y, { h: 30, wait: 20, eyes: false }); }));

  sort(); figures(); const slide = $('.activity-slide');
  toy(stage, {
    size(w) {
      W = w; pitch = (w - left) / WEEKS; side = pitch * .82; mah.s = clamp(pitch * .0148, .2, .34); top = 30 + Math.ceil(188 * mah.s) + 8; const H = Math.ceil(top + pitch * 7 + 22); svg.setAttribute('viewBox', `0 0 ${n(w)} ${H}`); svg.style.height = H + 'px';
      for (const a of ['width', 'height']) ring.setAttribute(a, n(side + 3)); ring.setAttribute('rx', n(side * .3)); months.replaceChildren(); names.replaceChildren(); year.first.forEach((d, i) => { const t = el('text', { x: n(left + Math.ceil((d + SHIFT) / 7) * pitch), y: n(top + pitch * 7 + 15) }, months); t.textContent = year.short(i); });
      for (const [i, s] of [1, 3, 5].map(i => [i, weekday(Date.UTC(2026, 11, 28 + i))])) { const t = el('text', { x: 0, y: n(top + pitch * i + side * .5 + 5) }, names); t.textContent = s; } if (!mah.air) { const p = stand(day); mah.x = p.x; mah.y = p.y; } paint(); tell(); if (slide.scrollLeft == 0 && !met) slide.scrollLeft = 9999;
    },
    step(dt) { if (met && open < 1) { open = Math.min(1, open + dt / .95); paint(); } sum.step(dt); mah.step(dt); },
    draw() { const v = Math.round(sum.v * 10); if (v != shown) { shown = v; $('#activity-sum').textContent = SAY[by](Math.max(0, sum.v)); } mah.draw(); },
    meet() { met = true; if (!quiet.matches) { mah.cue(700, () => mah.look(-15, 6)); mah.cue(1500, () => mah.look(0, 0)); } }
  });
  late(section, () => { mah.look(-14, 8); mah.cue(500, () => mah.look(0, 0)); });
};
