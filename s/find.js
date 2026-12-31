/* 3. Ask your own year. Each block is one chat, each step a day, its date stands under it. The strip below is the whole year; its window shows which part you see.
   When you ask for something all chats that have nothing to do with it turn grey. He dives into a gap that opens under him, runs below with the blocks on his back,
   bursts out with the chat on his head and throws it: it lands as the small block over the answer, and the line that mattered jumps out of it.
   He is whole at any moment: the blocks part before he touches them and lie on top of him, never in front of him. Only the ground hides him (den). */
import * as B from '../kit/mah.js';
import Y from '../kit/year.js';
import { R, squ, chatCard, tint } from '../kit/props.js';
import { one } from '../kit/enter.js';
import heaps from './find-stops.js';
import { t, root, lang, local } from '../kit/words.js';
const { Mah, Spring, clamp, mix, n, el, quiet, sharp, css, colour } = B, G = 3200, ease = p => p * p * (3 - 2 * p);
export default section => {
  const $ = s => section.querySelector(s), W = JSON.parse($('#find-words').textContent);
  const field = $('.find-field'), canvas = $('canvas'), svg = field.querySelector('svg'), tip = $('.find-tip'), answer = $('.find-answer'), said = $('.find-said'), any = $('.find-any'), [head, slot] = $('h2').children;
  const form = $('form'), input = $('input'), count = $('output'), clear = $('[type=reset]'), tries = [...form.querySelectorAll('.chips button')], strip = $('.find-year'), mini = strip.querySelector('canvas'), pane = strip.querySelector('i'), names_ = strip.querySelector('p');

  /* ---- the chats: our own blocks round the shared year. Low days are lifted a little, so the land is not all peaks. */
  const most = Math.max(...Y.days.map(y => y.h)), MACS = ['Pro', 'mini', 'Air'], sign = Y.all.filter(c => c.match).sort((a, b) => a.d - b.d);
  const cols = Y.days.map(y => { const k = Math.min(1.8, (most / (y.h || most)) ** .42); let at = 0; return y.chats.map(c => { const b = { c, d: y.d, h: c.h * k, at, lit: 1, out: 0, stop: Y.stops.findIndex(q => q[0] == c.result) }; at += b.h + 3; return b; }); });
  const all = cols.flat(), peak = Math.max(...cols.map(l => l.reduce((s, b) => s + b.h + 3, 0)));
  for (const b of all) { const i = sign.indexOf(b.c); b.line = i < 0 ? W.lines[b.c.title] : W.signing[i]; b.mac = b.c.found ? 'Pro' : MACS[(b.d * 7 + b.c.title.length) % 3]; b.text = ''; }
  // A name (of an agent, a project, a Mac) is a filter: all its chats, never a quote.
  const NAMES = [...Object.entries(Y.names).map(([id, name]) => ({ name, head: W.agent, is: b => b.c.a == id })), ...Y.projects.map(p => ({ name: t(p.name), head: W.project, p, is: b => b.c.p == p })), ...MACS.map(name => ({ name, head: W.mac, is: b => b.mac == name }))];
  const star = { 'signing certificate': all.find(b => b.c.found), 'wind arrows': all.filter(b => b.c.title == 'Fix the wind arrows' && b.d > 30 && b.d < 235).sort((a, b) => b.c.tokens - a.c.tokens)[0] };

  // The example has few titles and many chats: only the largest chat of each title in a quarter answers to its words, so a search finds a handful.
  { const best = {}; for (const b of all) if (!b.c.match) { const k = b.c.title + (b.d / 91 | 0); if (!best[k] || b.c.tokens > best[k].c.tokens) best[k] = b; } for (const b of [...Object.values(best), ...all.filter(b => b.c.match), star['wind arrows']]) b.text += ` ${t(b.c.title)} ${b.line}`.toLowerCase(); }

  /* ---- the state */
  svg.replaceChildren(); const cutter = el('rect', { x: -4000, y: -4000, width: 12000 }, el('clipPath', { id: 'find-ground' }, el('defs', {}, svg))), den = el('g', { 'clip-path': 'url(#find-ground)' }, svg), mah = new Mah(den, .56, 9); mah.flat = true; const hat = el('g', {}, mah.lidG), flyer = el('g', {}, svg);
  let c, m2, w = 1000, h = 460, ground = 400, near = 27, s = .56, live = false, clear_ = 0, wide2 = 1000, borrowed = false, kept = '', scrub = null, tall = .5, colours = {}, HEX = {}, shown = -1, timer = [];
  let ask = 'open', hits = null, hover = null, grabbing = null, speed = 0, flight = null, act = null, held = null, fly_ = null, told = null, backing = null, theta = 0, turn = null, step_ = 0, quietFor = 9;
  const pos = { v: 131.5 }, zoom = new Spring(27, .9), high = new Spring(.5, .5), rise = new Spring(0, 1.1), lead = new Spring(0, .5, .9), hump = new Spring(0, .2, .8), pit = new Spring(0, .1, 1), hatY = new Spring(0, .3, .45), hatR = new Spring(0, .36, .4), hatK = new Spring(0, .3, .7);
  const key = Y.days.map(() => ({ o: 0, v: 0, l: 0, lv: 0 }));
  // He stays in the middle while the year moves under him, walks out to the side at its two ends, and runs ahead of the picture when he is fast. On a wide page the middle is a little to the left, clear of the words above.
  const MIDDLE = () => { const half = w / 2 / zoom.v, b = clamp((pos.v - Y.DAYS + half) / half), a = clamp((half - pos.v) / half), left = any.parentNode == answer ? w * (innerHeight <= 520 && w < 1000 ? .03 : .06) * clamp((zoom.v - whole()) / (near - whole())) : 0; return w / 2 - left + ((b - a) * w * (w < 700 ? .3 : .24)) * rise.to + lead.v; }, at = d => MIDDLE() + (d + .5 - pos.v) * zoom.v;
  const whole = () => wide2 / Y.DAYS; // the zoom at which the year stands exactly on its months
  let filter = null, aim = null, queued = null, own = false;
  const later = (ms, fn) => timer.push([ms / 1000, fn]), mine = () => { timer = []; clearTimeout(typing); };
  const below = () => act && /leap|under|away|burst/.test(act.k), DEEP = () => ground + 200 * s; // DEEP: all of him under the ground

  /* ---- words */
  const E = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  const picture = c => { const i = E('img'); i.src = `${root}media/${c.a}.webp`; i.alt = ''; i.width = i.height = 24; return i; }, dot = p => { const e = E('i', 'dot'); e.style.background = `var(--${p.c})`; return e; }, tokens = c => t('{n} tokens', { n: c.tokens.toFixed(1) + 'M' });
  const about_ = $('.find-lead'), stopped = about_.textContent, heading = ([a, b]) => { about_.textContent = a == W.stops[0] ? stopped : W.lead; if (head.textContent == a && slot.textContent == b) return; head.textContent = a; slot.textContent = b; fit(); }, fit = () => { const h = slot.parentNode; h.style.fontSize = ''; const k = Math.min(...[head, slot].map(e => e.clientWidth / e.scrollWidth)); if (k < .995) h.style.fontSize = `calc(var(--h2) * ${Math.max(.46, k * .98).toFixed(3)})`; }, tone = p => section.style.setProperty('--c', p ? `var(--${p.c})` : 'var(--website)');
  const monthHead = d => heading(W.month.map(x => x.replace('#', Y.months[Y.month(d)])));
  const today = () => clamp(Math.floor(pos.v), 0, Y.DAYS - 1);
  let roof = -999; const leap = (most, hat = 0) => clamp(surface() - (196 + hat) * s - roof, 12 * s / .56, most * s / .56); // on a phone the words are right over him: no higher than there is room
  const about = b => { if (filter && b) b = null; any.firstElementChild.hidden = !b; if (b) any.querySelector('span').textContent = b.mac; clear_ = -99; roof = -999; const y = e => e.getBoundingClientRect().bottom - field.getBoundingClientRect().top; if (any.parentNode == answer) clear_ = y(any); else if (said.lastElementChild) roof = y(said.lastElementChild); roof = Math.max(roof, y(form)); };
  const plain = () => { // the day under his feet; while he travels only the date counts
    const d = today(), b = cols[d].at(-1); monthHead(d); let when = said.querySelector(':scope > .find-when'); said.classList.toggle('going', !!flight); if (flight && when) { when.textContent = Y.say(d); return; }
    if (!flight) tone(b?.c.p); said.ariaLive = 'off'; const out = [when = E('p', 'find-when', Y.say(d))];
    if (b) { const f = E('p', 'find-facts'); f.append(dot(b.c.p), E('span', '', t(b.c.p.name)), picture(b.c), E('span', '', Y.names[b.c.a]), E('span', '', tokens(b.c)), E('span', '', t(b.c.result))); out.push(E('h3', '', t(b.c.title)), E('p', 'find-line', b.line), f); } else out.push(E('h3', 'off', W.off));
    said.replaceChildren(...out); any.classList.remove('wait'); about(); fieldText();
  };
  const card = (b, words = b.line, quoted = true) => { // the line that mattered. It is there for a reader at once, and seen when he brings it
    const a = E('article', 'find-card'), top = E('header'), line = E('blockquote'), look = hits ? input.value.trim().split(/\s+/).filter(Boolean) : [], bit = E('i', 'find-bit'); bit.style.background = `var(--${b.c.p.c})`;
    top.append(bit, E('b', '', t(b.c.title)), picture(b.c), E('span', '', Y.say(b.d))); a.append(top);
    const re = look.length && new RegExp(`(${[look.join(' '), ...look].map(x => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})`, 'gi'); if (quoted) line.append(lang == 'ja' ? '「' : '“'); for (const t of re ? words.split(re) : [words]) line.append(re && look.concat(look.join(' ')).some(x => x.toLowerCase() == t.toLowerCase()) ? E('mark', '', t) : t); if (quoted) line.append(lang == 'ja' ? '」' : '”');
    a.append(line); return a;
  };
  // All the chats of one name: how many, and the latest of them.
  const sum = (b, count) => { const a = card(b, count, false); a.classList.add('find-sum'); a.prepend(a.lastChild, E('p', 'find-why', W.latest)); return a; };
  const reveal = (k, now) => { if (now) k.classList.add('now'); k.classList.add('on'); any.classList.remove('wait'); fieldText(); };
  // What stopped them has its own picture (find-stops.js): one chat of the heap he sits on, and what got it going again.
  const piles = heaps({ section, field, mah, all, why: W.whys, name: W.stops.join(' '), tokens: W.tokens, projects: Y.projects, show(b, y, from) {
    tone(b.c.p); said.ariaLive = own ? 'off' : 'polite'; own = false; said.classList.remove('going'); const k = card(b, y.line, false); k.insertBefore(E('p', 'find-why', y.why), k.lastChild); said.replaceChildren(k); about(); if (!from) return reveal(k, true); any.classList.add('wait');
    const f = field.getBoundingClientRect(), q = k.querySelector('.find-bit').getBoundingClientRect(); fly_ = { t: 0, T: .36, a: from, b: [q.left + q.width / 2 - f.left, q.top + q.height / 2 - f.top, q.width, q.height], fill: HEX[b.c.p.c], card: k }; } });
  const room_ = () => any.parentNode == answer ? piles.size(w, ground, s, roof, any.offsetHeight ? clear_ + 40 : answer.getBoundingClientRect().top - field.getBoundingClientRect().top + 106) : piles.size(w, ground, s, Math.max(roof, said.offsetTop + answer.offsetTop + 150 - field.offsetTop), -99);
  const pile = () => { // he stamps on the year
    if (piles.on) return; const seen = []; if (live && !quiet.matches) over(w, d => { const bw = Math.max(zoom.v - 4, 2), x = at(d) - bw / 2, g = grow(d); let y = ground + key[d].o - key[d].l; if (x < -bw || x > w) return; for (const q of cols[d]) { const hh = size(q) * g; y -= hh; seen.push([q, x, y, bw, Math.max(1, hh), !hits || hits.has(q) ? colours[q.c.p.c] : DULL]); y -= room(q) * g; } });
    ask = 'stops'; hits = null; filter = null; told = null; unhold(); act = null; flight = null; speed = 0; turn = null; theta = 0; pit.set(0); hump.set(0); mah.g.style.display = ''; hover = null; tip.hidden = true; said.replaceChildren(); section.classList.add('find-piled'); { const b = field.getBoundingClientRect(); stage.size(b.width, b.height); } about(); room_(); field.tabIndex = -1; piles.enter(seen, colours); };
  const unpile = () => { if (!piles.on) return; piles.leave(); fly_ = null; flyer.replaceChildren(); field.tabIndex = 0; lead.set(0); lead.v = mah.x - MIDDLE(); mah.lastG = mah.y; if (!quiet.matches) { rise.set(0); rise.go(1, .8); } };
  const fieldText = () => { const d = aim ?? today(), b = told || cols[d].at(-1); field.setAttribute('aria-valuenow', d); field.setAttribute('aria-valuetext', `${Y.say(d)}${b ? ', ' + t(b.c.title) : ''}`); };

  /* ---- asking */
  let typing = 0; const letters = v => { count.value = v; clear.hidden = !input.value; const q = input.value.trim().toLowerCase(); tries.forEach(b => b.setAttribute('aria-pressed', b.textContent.toLowerCase() == q)); };
  const STOPS = tries[0].textContent.toLowerCase();
  const month = (keep) => { clearTimeout(typing); unpile(); ask = 'month'; hits = null; filter = null; told = null; if (!keep) input.value = ''; letters(''); unhold(); if (below()) come(); else if (act?.k == 'show') act = null; shown = -1; plain(); };
  // Every word is either a name or stands in the title or the line. Three letters are enough for a name nothing else has.
  const light = q => {
    const named = NAMES.find(x => x.name.toLowerCase() == q); if (named) return [all.filter(named.is), named]; const parts = q.split(/\s+/).map(x => { const k = NAMES.find(y => y.name.toLowerCase() == x); return k ? k.is : b => b.text.includes(x); }), found = all.filter(b => parts.every(f => f(b)));
    const start = !found.length && q.length > 2 && NAMES.find(x => x.name.toLowerCase().startsWith(q)); return start ? [all.filter(start.is), start] : [found, null];
  };
  const LETTERS = /^(zh|ja|ko)/.test(lang) ? 1 : 3, stopWord = q => q.length > LETTERS && [...Y.stops.map(x => t(x[0])), W.stops[0]].some(x => LETTERS == 1 ? x.toLowerCase().includes(q) : x.toLowerCase().split(' ').some(y => y.length > 3 && y.startsWith(q)));
  const tried = q => local ? Object.keys(star).find(k => t(k).toLowerCase() == q) : q; // the two tries that are searches, whatever the language calls them
  const search = (go = true) => { // every letter dims what does not match, a pause sends him off
    clearTimeout(typing); const text = input.value.trim(), q = text.toLowerCase(); if (!q) { month(); zoom.go(near, .7); return; }
    const [found, named] = light(q); if (q == STOPS || go && !found.length && stopWord(q)) { letters(''); heading(W.stops); pile(); return; } unpile();
    filter = named; ask = 'search'; hits = new Set(found); letters(found.length == 1 ? W.one : found.length ? W.many.replace('#', found.length) : '');
    const known = W.asks[tried(q)]; heading(known ? known.head : named ? named.head.map(x => x.replace('#', named.name)) : W.about.map(x => x.replace('#', text))); if (!go) { if (!told || !hits.has(told)) { unhold(); told = null; said.replaceChildren(); about(); if (below()) come(); } return; }
    if (!found.length) { unhold(); told = null; tone(); said.replaceChildren(E('h3', 'off', W.none)); any.classList.add('wait'); about(); if (below()) come(); if (!quiet.matches) { mah.look(-15, 3); mah.cue(330, () => mah.look(15, 3)); mah.cue(700, () => mah.look(0, 0)); mah.cue(760, () => mah.blink()); } return; }
    const best = named ? found.at(-1) : star[tried(q)] || (hits.has(told) ? told : found.reduce((a, b) => Math.abs(b.d - pos.v) < Math.abs(a.d - pos.v) ? b : a)); if (best != told || !(act || held)) fetch_(best, named);
  };
  input.addEventListener('input', () => { mine(); search(false); nod(); clearTimeout(typing); typing = setTimeout(search, input.value.trim() ? 380 : 0); });
  // The film typed the words that stand there. Whoever takes the field gets it empty; the answer stays until something else is asked.
  input.addEventListener('focus', () => { mine(); if (!borrowed) return; borrowed = false; kept = told ? input.value : ''; input.value = ''; count.value = ''; clear.hidden = true; if (!told) month(); });
  input.addEventListener('blur', () => { if (kept && !input.value && ask == 'search') { input.value = kept; borrowed = true; letters(W.many.replace('#', hits.size)); } kept = ''; });
  form.addEventListener('submit', e => { e.preventDefault(); mine(); if (matchMedia('(pointer: coarse)').matches) input.blur(); search(); view(); });
  // On a small screen: bring him and his year into view, but keep the answer on it.
  const view = () => { const more = Math.min(strip.getBoundingClientRect().bottom + 8 - innerHeight, slot.parentNode.getBoundingClientRect().top - 62); if (more > 8) scrollBy({ top: more, behavior: quiet.matches ? 'auto' : 'smooth' }); };
  form.addEventListener('reset', e => { e.preventDefault(); mine(); borrowed = false; kept = ''; input.value = ''; search(); input.focus(); });
  // A try never clears (that is the round x). Pressed again: if he is on his way he goes on, else he fetches it once more.
  tries.forEach(b => b.onclick = () => { const again = b.getAttribute('aria-pressed') == 'true' && ask != 'open'; mine(); borrowed = false; kept = ''; input.value = b.textContent; if (!again) search(); else if (!act && !fly_) ask == 'search' && told ? fetch_(told) : search(); view(); const r = b.parentNode; r.scrollTo({ left: b.offsetLeft - (r.clientWidth - b.offsetWidth) / 2, behavior: quiet.matches ? 'auto' : 'smooth' }); });
  const nod = () => { if (quiet.matches || act) return; const f = field.getBoundingClientRect(), i = input.getBoundingClientRect(); mah.lookAt(i.left - f.left + 60, i.top - f.top); mah.sy.speed -= .9; mah.gap.speed -= 40; quietFor = 0; };

  /* ---- over the top: he looks first, crouches, then goes in real hops: each one lands on a day, and the day gives under him */
  const run = (to, z, wait, lim) => { const far = Math.abs(to - pos.v); speed = 0; flight = { from: pos.v, to, t: -wait, z, far, T: clamp(.4 + Math.sqrt(far * z) / 60, .45, lim) }; };
  const crest = d => { const q = 94 * s / zoom.v; let m = 0; for (let i = Math.max(0, Math.ceil(d - .5 - q)); i <= Math.min(Y.DAYS - 1, d - .5 + q); i++) m = Math.max(m, top(i, true)); return ground - m; };
  const fly = (to, z = near, key) => { // key: the arrow keys and their friends get one quick hop, 0.8 seconds at most
    if (quiet.matches) { pos.v = to; zoom.set(z); if (ask == 'month') plain(); return; }
    zoom.go(z, .7); const px = Math.abs(to - pos.v) * z, dir = Math.sign(to - pos.v); speed = 0; if (px < 4) { flight = null; return; }
    const up_ = !!flight?.hop, count = key ? 1 : clamp(Math.round(px / 420), 1, 5), share = Array.from({ length: count }, (_, i) => 1 + .35 * Math.sin(Math.PI * (i + .5) / count)), all_ = share.reduce((a, b) => a + b); let sum = 0;
    flight = { to, dir, i: 0, stops: share.map(q => pos.v + (to - pos.v) * (sum += q) / all_), wait: key ? up_ ? 0 : .07 : .17, key, air: up_, v: 0, hop: null, skid: Math.min(34 * s / .56, px * .1) };
    mah.look(16 * dir, 2); if (up_ && key) return; mah.sy.go(.82, key ? .1 : .18, .9); mah.gap.go(-13, key ? .1 : .17, .9); mah.rot.go(-8 * dir, .2);
  };
  const travel = dt => {
    const f = flight, dir = f.dir, k = s / .56;
    if (f.slide) { // he puts his heels in
      f.slide.t += dt; const p = clamp(f.slide.t / .16); pos.v = mix(f.slide.from, f.to, p * (2 - p)); mah.y = surface();
      if (p >= 1) { flight = null; aim = null; mah.rot.go(0, .42, .5); mah.lrot.go(0, .3, .6); mah.sy.go(1, .36, .5); mah.gap.go(0, .34, .5); mah.lastG = mah.y; mah.vy = 0; mah.flying = 0; mah.look(0, 0); shown = -1; } return;
    }
    if (!f.hop) {
      if (!f.air) mah.y = surface(); f.air = false; f.wait -= dt; if (f.i) pos.v += dir * f.v * .3 * dt; if (f.wait > 0) return;
      const last = f.i == f.stops.length - 1, d0 = pos.v, d1 = f.stops[f.i] - (last ? dir * f.skid / zoom.to : 0), px = Math.abs(d1 - d0) * zoom.to, y0 = mah.y, y1 = crest(d1); let up = Math.max(38 * k, px * .12);
      for (let p = .15; p < .9; p += .1) up = Math.max(up, (mix(y0, y1, p) - crest(mix(d0, d1, p)) + 10) / (4 * p * (1 - p)));
      up = Math.min(up, f.key ? clamp(Math.min(y0, y1) - 190 * s - roof, 34 * k, 96 * k) : 190 * k); f.hop = { d0, d1, y0, up, last, t: 0, T: Math.sqrt(8 * up / G) }; f.v = (Math.abs(d1 - d0)) / f.hop.T; press(-.7); mah.look(15 * dir, 4); mah.sy.go(1.14, .13, .8); mah.gap.go(17, .16, .8); mah.rot.go(12 * dir, .2); mah.lrot.go(-9 * dir, .18);
    }
    const q = f.hop, p = clamp((q.t += dt) / q.T), was = mah.y; pos.v = mix(q.d0, q.d1, p); mah.y = mix(q.y0, crest(q.d1), p) - 4 * q.up * p * (1 - p); mah.vy = (mah.y - was) / dt;
    if (p > .5 && !q.turn) { q.turn = true; mah.rot.go(-5 * dir, .3); mah.lrot.go(7 * dir, .2); mah.sy.go(1, .3); mah.gap.go(7, .3); }
    if (p < 1) return; f.hop = null; f.i++; press(1.35); mah.y = surface(); mah.lrot.go(0, .1);
    if (q.last) { f.slide = { from: pos.v, t: 0 }; mah.rot.go(-14 * dir, .12); mah.lrot.go(-5 * dir, .1); mah.sy.go(.82, .1, .9); mah.gap.go(-13, .1, .9); } else { f.wait = .075; mah.sy.go(.76, .09, .9); mah.gap.go(-14, .09, .9); mah.rot.go(4 * dir, .12); }
  };
  /* ---- under it: think, leap, run below, feel, rise, peek, out, show */
  const to_ = k => { act = { k, t: 0, b: act?.b }; };
  const unhold = () => { if (held) { backing = held; held = null; } hatK.set(0); fly_ = null; flyer.replaceChildren(); hat.replaceChildren(); };
  const fetch_ = (b, many = null) => {
    unhold(); told = b; aim = queued = null; filter = many; if (many && !many.p) section.style.setProperty('--c', 'var(--fg)'); else tone(b.c.p); said.ariaLive = 'polite'; said.classList.remove('going'); const k = many ? sum(b, count.value) : card(b); said.replaceChildren(k); about(b); any.classList.add('wait');
    if (quiet.matches) { act = null; pos.v = b.d + .5; zoom.set(near); reveal(k, true); return; }
    setTimeout(() => k.isConnected && !k.classList.contains('on') && reveal(k), 2400); // whatever happens to him, the words come
    mah.drop(); mah.open.go(1, .1); const dir = Math.sign(b.d + .5 - pos.v) || 1;
    if (below()) { if (act.k == 'leap') { act.b = b; act.leave = false; } else if (act.k == 'burst' && mah.y < surface() + 40 * s) act = { k: 'leap', t: 0, b, dir, in: true }; else { act = { b }; under(); } return; }
    flight = null; speed = 0; act = { k: 'think', t: 0, b, dir }; zoom.go(near, .6);
  };
  const under = () => { const b = act.b; act = { k: 'under', t: 0, b, dir: Math.sign(b.d + .5 - pos.v) || 1 }; mah.g.style.display = ''; mah.y = ground; run(b.d + .5, near * .86, 0, .36); mah.look(16 * act.dir, 0); hump.go(1, .15, .8); pit.go(0, .2, .8); };
  const come = () => { flight = null; burst(null); }; // nothing to bring: just up
  // Out he comes, in one go: the blocks over him fly aside, and close again under him when he is over them.
  const burst = (b, shake = true) => {
    const y = surface(true), from = Math.max(mah.y, y); mah.y = from; act = { k: 'burst', t: 0, b, y, shake }; mah.g.style.display = ''; pit.go(1, .07, 1); hump.go(0, .1, 1); splashUp(b ? 400 : 250, 130 * s / .56, true); if (b) { held = b; b.out = 1; hatK.set(.3).go(1, .2, .6); hatY.set(0); hatR.set(0); drawHat(); }
    mah.vy = -Math.sqrt(2 * G * (Math.max(0, from - y) + leap(b ? 62 : 46, b ? 62 : 0))); mah.sy.go(1.16, .12, .8); mah.gap.go(b ? 9 : 16, .16); mah.look(b ? 6 : 0, b ? -12 : 4, .1); mah.rot.go(0, .16); mah.lrot.go(0, .1); mah.wide.go(1.08, .12); mah.cue(420, () => mah.wide.go(1, .3));
  };
  const acting = dt => {
    const a = act, b = a.b, one = (at, fn) => { if (a.t >= at && a.t - dt < at) fn(); }; a.t += dt;
    if (a.k == 'think') { // a look, back and down
      if (mah.y < surface() - 3) { a.t = 0; mah.vy += G * dt; mah.y = Math.min(surface(), mah.y + mah.vy * dt); return; } mah.y = surface(); one(dt, () => { mah.look(12 * a.dir, 11, .08); mah.sy.go(.78, .15, .9); mah.gap.go(-14, .14, .9); mah.rot.go(-9 * a.dir, .18); mah.lrot.go(0, .2); });
      if (a.t > .1) { mah.vy = -Math.sqrt(2 * G * leap(26)); press(-.9); act = { k: 'leap', t: 0, b, dir: a.dir, leave: a.leave }; const up = -mah.vy / G; turn = { dir: a.dir, t: 0, T: up + .13 }; mah.sy.go(1.14, .12, .8); mah.gap.go(10, .14); mah.rot.go(0, .18); }
    } else if (a.k == 'leap') { // head first, into a gap that opens in front of him
      mah.vy += G * (mah.vy > 0 ? 2.3 : 1) * dt; mah.y += mah.vy * dt; if (!a.in && mah.vy > -190) { a.in = true; pit.go(1, .085, 1); splashUp(230, 130 * s / .56, true); }
      if (a.leave) { if (mah.y >= DEEP()) away(); } else if (mah.y >= ground) { mah.y = ground; mah.vy = 0; mah.sy.set(.82); mah.gap.go(-12, .14); turn = turn && { dir: a.dir, t: 0, T: .16, half: 1 }; under(); }
    } else if (a.k == 'under') { // the year on his back
      const v = Math.abs(mah.go), p = flight ? clamp(flight.t / flight.T) : 1, brake = clamp((p - .7) / .2); step_ += dt * clamp(6 + v / 260, 0, 17); const push = clamp(v / 700);
      mah.y = ground - Math.abs(Math.sin(step_)) * 9 * push * s / .56; mah.sy.go(mix(1 - .1 * push, .8, brake), .12); mah.gap.go(mix(-5 * push, -14, brake), .12); mah.rot.go(a.dir * mix(13 * push, -8, brake), .14); mah.lrot.go(Math.sin(step_ * 2) * 3 * push * (1 - brake), .1); if (brake) mah.look(0, -13, .1);
      if (!flight) { mah.y = ground; burst(b); }
    } else if (a.k == 'burst') {
      mah.vy += G * dt; mah.y += mah.vy * dt; if (a.b && !a.thrown && mah.vy > -330) { a.thrown = true; toss(); const t = side(); mah.rot.go(13 * t || -6, .12); mah.look(15 * t, -9, .08); mah.gap.go(24, .12); quietFor = -1.4; mah.cue(700, () => { mah.look(0, 0, .2); mah.rot.go(0, .3); }); }
      const y = surface(true); if (!a.shut && mah.y < y - 2 && mah.vy > -260) { a.shut = true; pit.go(0, .15, .62); }
      if (mah.vy > 0 && mah.y >= y - 1) { mah.y = y; mah.lastG = y; mah.vy = 0; mah.flying = 0; mah.sy.speed -= 5.4; mah.gap.speed -= 320; press(1.3); pit.go(0, .1, 1); act = b || !a.shake ? null : { k: 'shake', t: 0 }; if (!b && !a.shake) { mah.look(0, 0); mah.cue(260, () => mah.blink()); } if (b) mah.cue(1100, () => mah.blink()); }
    } else if (a.k == 'shake') { // nothing there: one shake of the head
      stand(dt); one(.05, () => { mah.look(-13, 2); mah.rot.go(-13, .14); }); one(.19, () => { mah.look(13, 2); mah.rot.go(12, .15); }); one(.34, () => { mah.look(0, 0); mah.rot.go(0, .32, .6); }); if (a.t > .5) act = null;
    } else if (a.k == 'away') mah.y = DEEP();
  };
  // He goes on to the next section under the ground, and comes out again when you come back (kit/enter.js).
  const away = () => { act = { k: 'away', t: 0 }; mah.y = DEEP(); mah.g.style.display = 'none'; mah.vy = 0; turn = null; theta = 0; pit.go(0, .22, .6); hump.go(0, .1); if (told && live && Math.abs(told.d + .5 - pos.v) > 1) run(told.d + .5, near, 0, .7); };
  section.addEventListener('leave', e => { e.preventDefault(); if (piles.on && !quiet.matches) return piles.away(); if (quiet.matches || !live || act?.k == 'away') return; mine(); if (borrowed && !told) { input.value = tries[0].textContent; search(); } { const k = said.querySelector('.find-card:not(.on)'); if (k) reveal(k); } grabbing = null; speed = 0; flight = null; mah.drop(); mah.open.go(1, .1); if (held) unhold(); below() ? away() : act = { k: 'think', t: .03, b: null, dir: 1, leave: true }; });
  section.addEventListener('back', e => { e.preventDefault(); if (piles.on) return piles.back(); if (act?.k == 'away') burst(null, false); });
  const side = () => { const f = field.getBoundingClientRect(), k = said.getBoundingClientRect(); return k.left + k.width / 2 - f.left - mah.x > 60 ? 1 : 0; };
  // The chat on his head has a little life of its own.
  const drawHat = () => { const q = held; if (!q) return; hat.innerHTML = chatCard(146, 80, HEX[q.c.p.c]); };
  const toss = () => { // it flies over, small as a block again, and the line jumps out of it. The chat itself falls back into its day
    const k = said.querySelector('.find-card'), f = field.getBoundingClientRect(), g = hat.getBoundingClientRect(), r = k?.querySelector('.find-bit').getBoundingClientRect(), b = held; hat.replaceChildren(); held = null; backing = b; if (!r || !b) return;
    fly_ = { t: 0, T: .3, a: [g.left + g.width / 2 - f.left, g.top + g.height / 2 - f.top, 146 * s, 80 * s], b: [r.left + r.width / 2 - f.left, r.top + r.height / 2 - f.top, r.width, r.height], fill: HEX[b.c.p.c], card: k };
  };
  const flying = dt => { const q = fly_; if (!q) return; q.t += dt; if (q.t >= q.T) { reveal(q.card); fly_ = null; flyer.replaceChildren(); } };
  const drawFlyer = () => {
    const q = fly_; if (!q) return; const p = clamp(q.t / q.T), o = ease(clamp((p - .2) / .8)), [x0, y0, w0, h0] = q.a, [x1, y1, w1, h1] = q.b, W_ = mix(w0, w1, o), H_ = mix(h0, h1, o), over = 60 * s + Math.abs(x1 - x0) * .05;
    const mx = mix(x0, x1, p), my = mix(y0, y1, p) - 4 * over * p * (1 - p), a = 1 - clamp((p - .4) / .4), tilt = (x1 > x0 + 60 ? 1 : -1) * 360 * o;
    flyer.innerHTML = `<g transform="translate(${n(mx)} ${n(my)}) rotate(${n(tilt)})">${squ(-W_ / 2, -H_ / 2, W_, H_, Math.min(mix(h0 * .24, 6, o), H_ / 2, W_ / 2), q.fill)}${a > .01 ? `<g fill="#fff" opacity="${n(a)}">${R(W_ * .02, -H_ * .34, W_ * .36, H_ * .13, H_ * .065, '#fff')}${R(-W_ * .38, -H_ * .06, W_ * .5, H_ * .13, H_ * .065, '#fff')}${R(-W_ * .38, H_ * .19, W_ * .3, H_ * .13, H_ * .065, '#fff')}</g>` : ''}</g>`;
  };

  /* ---- the ground */
  const grow = d => clamp(rise.v * 1.7 - clamp(.5 + (d - pos.v) * zoom.v / w) * .7);
  // How high a chat is: the days in sight fill the room under the words, like a graph that finds its own scale.
  const raw = cols.map(l => l.reduce((a, b) => a + b.h + 3, 0)), scale = () => { let m = 120; over(w * .56, d => m = Math.max(m, raw[d])); const room_ = Math.max(w < 700 ? 100 : 84, ground - Math.max(215 * s, clear_ + 34, roof + 14 + 176 * s)); return clamp(room_ / m / (ask == 'search' ? .9 : 1), Math.max(.3, (ground - 215 * s) / peak * .8), Math.max(.3, (ground - 215 * s) / peak) * 2.3); };
  const size = b => b.h * b.lit * (1 - b.out) * tall, room = b => 3 * Math.min(1, b.lit) * (1 - b.out) * tall;
  const top = (d, flat) => { const l = cols[d]; if (!l) return 0; let t = 0; for (const b of l) t += size(b) + room(b); return t * grow(d) + 3 - (flat ? 0 : key[d].o - key[d].l); };
  // The gap he falls into and comes out of: here the blocks are gone for a moment.
  const open_ = d => pit.v < .004 ? 1 : 1 - clamp(pit.v) * ease(clamp((168 * s - Math.abs(d + .5 - pos.v) * zoom.v) / (62 * s)));
  const over = (half, fn) => { const a = Math.max(0, Math.floor(pos.v - half / zoom.v)), b = Math.min(Y.DAYS - 1, Math.floor(pos.v + half / zoom.v)); for (let d = a; d <= b; d++) fn(d, (d + .5 - pos.v) * zoom.v); };
  const surface = flat => { let m = 0; over(94 * s, d => m = Math.max(m, top(d, flat))); return ground - m; };
  const slope = () => { const q = 70 * s, y = x => { let m = 0, k = 0; const d = pos.v + x / zoom.v; for (let i = Math.floor(d - 18 / zoom.v); i <= d + 18 / zoom.v; i++) if (cols[i]) { m += top(i); k++; } return k ? m / k : 0; }; return clamp(-(y(q) - y(-q)) / (2 * q) * 24, -7, 7); };
  const press = power => over(88 * s, (d, x) => { key[d].v += power * 190 * (1 - Math.abs(x) / 88 / s * .6); });
  const splashUp = (v, wide, hole) => over(wide * 1.6, (d, x) => { if (hole && Math.abs(x) < 100 * s) { key[d].l = 0; key[d].lv = 0; return; } const k = Math.exp(-((x / wide) ** 2)); key[d].lv = Math.max(key[d].lv, v * k * (1 + .22 * Math.sin(d * 2.4))); key[d].l += .01; });
  const stand = dt => mah.ride(dt, surface(), mah.go * .8, Math.abs(mah.go) < 10 ? 0 : slope(), press);
  // The blocks lie on his back like a rug: lifted where he is, thrown a little at the front, falling back behind him.
  const lifts = dt => {
    const H = hump.v > .01 ? hump.v * (ground - mah.y + s * (38 + Math.max(-14, mah.gap.v) + 120 * mah.sy.v + 26 * Math.abs(Math.sin(theta * B.RAD)))) : 0, flat = 104 * s, soft = 105 * s;
    for (let d = 0; d < Y.DAYS; d++) { const k = key[d], x = Math.abs(d + .5 - pos.v) * zoom.v; let to = 0; if (H && x < flat + soft) { const f = 1 - clamp((x - flat) / soft); to = H * f * f * (3 - 2 * f); }
      if (!to && !k.l && !k.lv) continue; k.lv -= 4600 * dt; k.l += k.lv * dt; if (k.l <= to) { const hit = k.lv; k.lv = to > 1 ? Math.min(420, Math.max(0, (to - k.l) / dt) * .22) : hit < -130 ? -hit * .26 : 0; k.l = to; if (!to && hit < -130) k.v += Math.min(110, -hit * .16); }
      if (k.l > 0 && clear_ > 0) { const up = Math.max(0, ground - clear_ - 10 - top(d, true)); if (k.l > up && (d + .5 - pos.v) * zoom.v > w * .04) { k.l = up; k.lv = Math.min(0, k.lv); } } }
  };

  /* ---- hands */
  const x0 = e => e.clientX - field.getBoundingClientRect().left, y0 = e => e.clientY - field.getBoundingClientRect().top;
  const day = x => Math.floor(pos.v + (x - MIDDLE()) / zoom.v), free = () => { if (ask != 'month' || told) { month(); zoom.go(near, .7); } };
  const block = (x, y) => { const d = day(x); if (!cols[d]) return null; let up = ground + key[d].o - key[d].l - y; for (const b of cols[d]) { const q = size(b) + room(b); if (up >= -2 && up < q) return b.lit > .85 ? b : null; up -= q; } return null; };
  field.addEventListener('pointerdown', e => { if (e.button) return; mine(); aim = queued = null; if (!below()) flight = null; speed = 0; grabbing = { x: x0(e), y: y0(e), path: [[x0(e), e.timeStamp]], far: 0 }; field.classList.add('holding'); });
  field.addEventListener('pointermove', e => {
    const x = x0(e); if (e.pointerType == 'mouse' && !grabbing) point(x, y0(e));
    if (!grabbing) return; const g = grabbing; g.far = Math.max(g.far, Math.abs(x - g.x)); if (g.far < 5) return; if (!g.on) { g.on = true; field.setPointerCapture(e.pointerId); free(); act = act?.k == 'out' ? act : null; flight = null; } point(null);
    const last = g.path.at(-1); pos.v = clamp(pos.v - (x - last[0]) / zoom.v, 0, Y.DAYS - .01); g.path.push([x, e.timeStamp]); if (g.path.length > 10) g.path.shift();
  });
  field.addEventListener('pointerup', e => { if (!grabbing) return; const g = grabbing; grabbing = null; field.classList.remove('holding'); const l = g.path.at(-1), f = g.path.find(q => l[1] - q[1] < 90) || g.path[0], dt = l[1] - f[1];
    if (!g.on) { const b = block(g.x, g.y), d = clamp(day(g.x), 0, Y.DAYS - 1); point(null); if (b && b != told) { fetch_(b); if (ask == 'month') monthHead(b.d); } else if (!b) { free(); fly(d + .5); } return; }
    if (dt > 8 && e.timeStamp - l[1] < 80 && !quiet.matches) speed = clamp(-(l[0] - f[0]) / dt * 1000, -5200, 5200) / zoom.v; });
  field.addEventListener('pointercancel', () => { grabbing = null; field.classList.remove('holding'); }); field.addEventListener('pointerleave', () => point(null));
  field.addEventListener('wheel', e => { if (Math.abs(e.deltaX) <= Math.abs(e.deltaY)) return; e.preventDefault(); mine(); free(); if (act && !below()) act = null; if (below()) return; flight = null; speed = 0; pos.v = clamp(pos.v + e.deltaX / zoom.v, 0, Y.DAYS - .01); }, { passive: false });
  // The slider says the new day at once, he runs there after it, and Return takes the day he is on his way to.
  const keyTo = q => { aim = queued = null; act = null; if (quiet.matches || Math.abs(q - pos.v) <= 2 && !flight) { flight = null; pos.v = q; zoom.go(near); plain(); } else { aim = Math.floor(q); fly(q, near, true); if (!flight) aim = null; } };
  field.addEventListener('keydown', e => { const now = aim != null ? aim + .5 : pos.v; if (e.key == 'Enter' || e.key == ' ') { const b = cols[Math.floor(now)].at(-1); e.preventDefault(); mine(); if (b && b != told) { if (ask != 'month') month(); fetch_(b); monthHead(b.d); } return; }
    const to = { ArrowLeft: now - 1, ArrowDown: now - 1, ArrowRight: now + 1, ArrowUp: now + 1, PageUp: now - 30, PageDown: now + 30, Home: .5, End: Y.DAYS - .5 }[e.key]; if (to == null) return; e.preventDefault(); mine(); const q = clamp(Math.floor(to) + .5, .5, Y.DAYS - .5); speed = 0; free(); if (below()) { queued = q; aim = Math.floor(q); } else keyTo(q); fieldText(); });
  field.addEventListener('blur', () => { queued = null; });
  // The pointer plays the days like keys, and says which chat it is on. Touch one and he fetches it.
  const point = (x, y) => {
    const hit = x == null ? null : block(x, y), d = x == null ? -1 : day(x); if (key[d] && hover?.d != d && Math.abs(d + .5 - pos.v) * zoom.v > 60 * s) key[d].v -= 150; hover = x == null ? null : { d, b: hit }; tip.hidden = !hit; field.classList.toggle('hit', !!hit);
    if (hit) { tip.textContent = t(hit.c.title); let up = 0; for (const b of cols[d]) { up += size(b) + room(b); if (b == hit) break; } tip.style.transform = `translate(${n(clamp(at(d), 150, w - 150))}px, ${n(ground - up - 42)}px) translateX(-50%)`; }
  };
  // The strip: tap and he hops there, slide and the year runs along with you.
  names_.append(...Y.months.map(m => E('span', '', m))); const dayAt = e => clamp((e.clientX - strip.getBoundingClientRect().left) / wide2 * Y.DAYS, 0, Y.DAYS - .01); let sliding = null;
  strip.addEventListener('pointerdown', e => { if (e.button) return; mine(); aim = queued = null; sliding = { x: e.clientX }; strip.setPointerCapture(e.pointerId); });
  strip.addEventListener('pointermove', e => { if (!sliding || !sliding.on && Math.abs(e.clientX - sliding.x) < 5) return; if (!sliding.on) { sliding.on = true; free(); if (!below()) act = null; flight = null; speed = 0; } scrub = dayAt(e); if (quiet.matches) { pos.v = scrub; plain(); } });
  const letGo = e => { if (!sliding) return; const was = sliding; sliding = null; if (was.on) { scrub = null; shown = -1; } else if (e.type == 'pointerup') { free(); if (!below()) act = null; fly(Math.floor(dayAt(e)) + .5); } };
  strip.addEventListener('pointerup', letGo); strip.addEventListener('pointercancel', letGo);

  const DULL = '#26262a', STRIP = '#37373c'; // chats that have nothing to do with the question: one grey
  B.themed(() => { for (const k of ['weather', 'recipes', 'website', 'renders', 'fg', 'bg', 'dim']) { colours[k] = colour(section, '--' + k); HEX[k] = '#' + (colours[k].match(/\d+/g) || [0, 0, 0]).slice(0, 3).map(v => (+v).toString(16).padStart(2, '0')).join(''); } });
  const font = css(document.body, 'font-family'), want = b => ask == 'search' ? hits.has(b) ? 1.2 : .82 : 1;
  if (quiet.matches) ask = 'month'; else { said.replaceChildren(); any.firstElementChild.hidden = true; }
  // The dates belong to the blocks and move with them: each Monday, what was found in its colour, and the day he stands on.
  const calendar = (found, a, b, z) => {
    const see = clamp((z - 12) / 8) * clamp(rise.v * 2 - 1); if (see <= 0) return; c.textAlign = 'center'; const y = ground + 23, taken = [], put = (d, x, fill, weight) => { const wide = 34; if (taken.some(q => Math.abs(q - x) < wide * 2) || x < wide || x > w - wide) return; taken.push(x); c.fillStyle = fill; c.font = `${weight} 15px ${font}`; c.fillText(Y.dayMonth(d), x, y); };
    c.globalAlpha = see; for (const [d, x, fill] of found.sort((p, q) => (q[0] == told?.d) - (p[0] == told?.d))) put(d, x, fill, 600); if (ask == 'month') { const d = told ? told.d : today(); put(d, at(d), colours.fg, 600); }
    if (ask != 'search') for (let d = a; d <= b; d++) if (Y.days[d].date.getUTCDay() == 1) put(d, at(d), colours.dim, 400); c.globalAlpha = 1;
  };
  // The whole year, one small bar for some days, in the colour of the project with most tokens.
  let bars = [], barsAt = 0, barsOf = null;
  const overview = () => {
    const pitch = wide2 < 500 ? 5.4 : 7, N = Math.round(wide2 / pitch), H = 26; if (barsAt != N) { barsAt = N; barsOf = null; bars = Array.from({ length: N }, (_, i) => { const l = all.filter(b => Math.floor(b.d / Y.DAYS * N) == i), by = {}; for (const b of l) by[b.c.p.c] = (by[b.c.p.c] || 0) + b.c.tokens; return { n: l.reduce((s, b) => s + b.c.tokens, 0), p: Object.entries(by).sort((p, q) => q[1] - p[1])[0]?.[0] }; }); const m = Math.max(...bars.map(b => b.n)); for (const b of bars) b.n = b.n ? .14 + .86 * (b.n / m) ** .55 : .08; }
    const mx = MIDDLE(), L = clamp((pos.v - mx / zoom.v) / Y.DAYS) * wide2, R_ = clamp((pos.v + (w - mx) / zoom.v) / Y.DAYS) * wide2, step = wide2 / N; m2.clearRect(0, 0, wide2, H);
    bars.forEach((b, i) => { const x = i * step, in_ = x + step > L && x < R_, up = H * b.n * clamp(rise.v * 2 - i / N); m2.globalAlpha = hits || in_ ? 1 : .42; m2.fillStyle = hits ? STRIP : !b.p ? colours.fg : colours[b.p]; m2.beginPath(); m2.roundRect(x + 1, H - up, step - 2, up, Math.min(2, up / 2)); m2.fill(); });
    if (hits && hits.size >= 40) { if (barsOf != hits) { barsOf = hits; for (const b of bars) b.on = 0, b.by = {}; for (const b of hits) { const k = bars[Math.floor(b.d / Y.DAYS * N)]; k.on++; k.by[b.c.p.c] = (k.by[b.c.p.c] || 0) + b.c.tokens; } const m = Math.max(...bars.map(b => b.on)); for (const b of bars) { b.on = b.on ? .2 + .8 * b.on / m : 0; b.q = Object.entries(b.by).sort((p, q) => q[1] - p[1])[0]?.[0]; } } bars.forEach((b, i) => { if (!b.on) return; const up = H * b.n * b.on; m2.fillStyle = colours[b.q]; m2.beginPath(); m2.roundRect(i * step + 1, H - up, step - 2, up, Math.min(2, up / 2)); m2.fill(); }); }
    if (hits && hits.size < 40) for (const b of hits) { const x = (b.d + .5) / Y.DAYS * wide2, on = clamp((b.lit - 1) * 6); if (!on && b != told) continue; m2.globalAlpha = b == told ? 1 : on; m2.fillStyle = colours.bg; m2.fillRect(x - 5, 0, 10, H); m2.fillStyle = colours[b.c.p.c]; m2.beginPath(); m2.roundRect(x - 3, 0, 6, H, 3); m2.fill(); } m2.globalAlpha = 1;
    pane.style.transform = `translateX(${n(L)}px)`; pane.style.width = `${n(Math.max(12, R_ - L))}px`;
  };
  const stage = {
    size(W_, H_) {
      w = W_; h = H_; c = sharp(canvas, w, h); near = w < 700 ? 21 : clamp(w / 52, 26, 46); s = w < 700 || innerHeight <= 520 && w < 1000 ? .46 : clamp(w / 2150, .58, 1.04); mah.s = s; ground = h - 34; cutter.setAttribute('height', n(4000 + ground + 1.5)); mah.x = MIDDLE();
      const narrow = matchMedia('(max-width: 699px), (max-width: 900px) and (max-aspect-ratio: 1/1)').matches; if (narrow != (any.parentNode == section)) narrow ? strip.after(any) : answer.append(any); any.classList.toggle('wrap', narrow); const b = strip.getBoundingClientRect(); wide2 = b.width || 1000; m2 = sharp(mini, wide2, 26); clear_ = narrow ? -99 : any.getBoundingClientRect().bottom - field.getBoundingClientRect().top; roof = form.getBoundingClientRect().bottom - field.getBoundingClientRect().top;
      [...names_.children].forEach((e, i) => e.textContent = w < 700 ? Y.letter(i) : Y.short(i)); high.set(tall = scale()); fit();
      if (!live) { zoom.set(near); if (!quiet.matches) away(); if (quiet.matches) { live = true; rise.set(1); input.value = tries[0].textContent; search(); } } else if (!flight) zoom.go(near, .4); if (piles.on) { about(); room_(); return; } mah.y = act ? mah.y : surface(); mah.lastG = mah.y;
    },
    // By itself, once: the days grow, he comes up through them, stamps, and what stopped the agents falls into four heaps.
    meet() {
      if (quiet.matches || live) return; live = true; rise.go(1, .9); later(330, () => act?.k == 'away' && burst(null, false)); later(1500, () => { borrowed = true; input.value = tries[0].textContent; search(); });
    },
    step(dt) {
      for (const t of timer) t[0] -= dt; const due = timer.filter(t => t[0] <= 0); if (due.length) { timer = timer.filter(t => t[0] > 0); due.forEach(t => t[1]()); }
      piles.step(dt); if (piles.on) { mah.step(dt); flying(dt); return; }
      rise.step(dt); zoom.step(dt); hump.step(dt); pit.step(dt); if (backing) { backing.out = Math.max(0, backing.out - dt / .16); if (!backing.out) backing = null; } const old = pos.v;
      high.go(scale()); tall = high.step(dt);
      if (scrub != null) pos.v += clamp((scrub - pos.v) * (1 - Math.exp(-dt * 12)), -190 * dt, 190 * dt);
      if (flight?.stops) { if (!act) travel(dt); }
      else if (flight) { flight.t += dt; const p = clamp(flight.t / flight.T), q = p < .5 ? 8 * p ** 4 : 1 - (2 - 2 * p) ** 4 / 2; pos.v = mix(flight.from, flight.to, mix(ease(p), q, .55)); if (act?.k == 'under') zoom.go(p > .5 ? near : near * (flight.far > 60 ? .72 : 1), .4); if (p >= 1) { flight = null; if (!act) mah.look(0, 0); if (ask == 'month' && !told) shown = -1; } }
      else if (!grabbing && speed) { pos.v += speed * dt; speed *= Math.exp(-dt * 2.1); if (Math.abs(speed) * zoom.v < 26) { speed = 0; shown = -1; } if (pos.v < 0 || pos.v > Y.DAYS - .01) { speed *= -.35; pos.v = clamp(pos.v, 0, Y.DAYS - .01); } }
      const px = (pos.v - old) / dt * zoom.v; mah.go = mix(mah.go || 0, px, dt * 12); lead.go(act?.k == 'under' ? clamp(mah.go * .07, -w * .17, w * .17) : flight ? clamp(mah.go * .045, -w * .09, w * .09) : 0, .7, .95); lead.step(dt);
      for (const k of key) { if (!k.v && !k.o) continue; k.v += (-900 * k.o - 16 * k.v) * dt; k.o += k.v * dt; if (Math.abs(k.v) < .02 && Math.abs(k.o) < .02) k.v = k.o = 0; }
      const f = 1 - Math.exp(-dt * 9); for (const b of all) { const g = want(b); if (b.lit != g) { const lag = Math.abs(b.d - pos.v) * zoom.v / w; b.lit += (g - b.lit) * f * clamp(1.5 - lag, .35, 1.2); if (Math.abs(b.lit - g) < .002 || quiet.matches) b.lit = g; } }
      if (queued != null && !below()) keyTo(queued);
      if (act) acting(dt); else if (!flight) { if (Math.abs(mah.go) > 60) mah.look(clamp(mah.go * .03, -16, 16), 3); else if (Math.abs(mah.go) > 20) mah.look(0, 0); quietFor += dt; stand(dt); }
      if (turn) { turn.t += dt; const p = clamp(turn.t / turn.T); theta = turn.dir * 180 * (turn.half ? 1 + p * (2 - p) : ease(clamp((p - .06) / .9))); if (p >= 1 && turn.half) { turn = null; theta = 0; } }
      lifts(dt); mah.x = MIDDLE(); mah.step(dt); hatK.step(dt); hatY.step(dt); hatR.go(clamp(-mah.rot.v * .7 - mah.go * .01, -14, 14)); hatR.step(dt); if (hatY.v > 0) { hatY.v = 0; hatY.speed *= -.35; } flying(dt);
      const m = today(); if (m != shown) { shown = m; if (ask == 'month' && !told) plain(); else if (ask == 'month') monthHead(m); }
    },
    draw() {
      c.clearRect(0, 0, w, h); piles.draw(c); if (piles.on) { mah.draw(); drawFlyer(); return; } const z = zoom.v, bw = Math.max(z - (z > 12 ? 4 : z > 6 ? 1.6 : .7), 1.4), rad = Math.min(11, bw / 3.3), mx = MIDDLE(), a = Math.max(0, Math.floor(pos.v - mx / z) - 1), b = Math.min(Y.DAYS - 1, Math.ceil(pos.v + (w - mx) / z) + 1), dates = [];
      for (let d = a; d <= b; d++) {
        const x = at(d) - bw / 2, g = grow(d), k = key[d], y1 = ground + k.o - k.l; let y = y1; if (!cols[d].length || g <= 0) { c.globalAlpha = .16; c.fillStyle = colours.fg; c.fillRect(x, y - 2, bw, 2); continue; }
        const air = 1 + clamp(Math.abs(k.lv) / 420) * 1.3; const see = open_(d); if (see < .02) continue;
        for (const q of cols[d]) {
          if (q.out > .98) { if (q == told && hits) dates.push([d, x + bw / 2, colours[q.c.p.c]]); continue; } const lit = q.lit, hh = size(q) * g * see; y -= hh; const on = !hits || hits.has(q), v = q.c.p.c;
          const pale = on ? 0 : clamp((1 - lit) / .18); c.globalAlpha = 1; c.fillStyle = pale > .98 ? DULL : pale > .02 ? tint(HEX[q.c.p.c], DULL, pale) : colours[v]; if (hover?.b == q) { c.fillStyle = colours.fg; c.globalAlpha = 1; }
          if (z > 9 && hh > 3) { c.beginPath(); c.roundRect(x, y, bw, Math.max(1, hh), Math.min(rad, hh / 2)); c.fill(); } else c.fillRect(x, y, bw, Math.max(1, hh));
          if (hits && hits.size < 12 && on && z > 14) { dates.push([d, x + bw / 2, colours[q.c.p.c]]); }
          y -= room(q) * g * see * (z > 9 ? air : .5);
        }
      }
      calendar(dates, a, b, z); overview();
      c.globalAlpha = 1; mah.draw(); if (theta) mah.g.setAttribute('transform', `translate(${n(mah.x)} ${n(mah.y)}) scale(${n(s)}) rotate(${n(theta)} 0 -88)`);
      if (hat.firstChild) hat.setAttribute('transform', `translate(0 ${n(-120 + Math.min(0, hatY.v))}) rotate(${n(hatR.v)}) scale(${n(hatK.v)})`); drawFlyer();
    }
  };
  B.toy(field, stage); one(section);
};
