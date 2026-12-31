/* The small things that need a script. Nothing here is needed to read or use the page. */
import { Mah, Spring, toy, quiet, chance } from './kit/mah.js';
import { lang, cjk } from './kit/words.js';
const mast = document.querySelector('.mast'), mark = mast.querySelector('.mark'), typing = e => /INPUT|TEXTAREA|SELECT/.test(e.target?.tagName) || e.target?.isContentEditable;

// The browser's own bar takes the colour of the section under it (Safari on a phone up to iOS 18, Chrome on Android, many web views).
const metas = document.querySelectorAll('meta[name=theme-color]'), tint = () => { const c = getComputedStyle(mast).getPropertyValue('--bg').trim(); if (c) metas.forEach(m => { if (m.content != c) m.content = c; }); };
new MutationObserver(tint).observe(mast, { attributeFilter: ['data-ground'] }); matchMedia('(prefers-color-scheme: dark)').addEventListener?.('change', tint); tint();

// A link goes to a section, and sections above it may still grow a little as they start. So look again when all is still, unless you took over.
let goal = null, until = 0, still = 0;
const aim = () => { clearTimeout(still); if (goal) still = setTimeout(() => { if (!goal || performance.now() > until) { goal = null; return; } const y = goal.getBoundingClientRect().top; if (Math.abs(y) > 3 && scrollY + innerHeight + y < document.documentElement.scrollHeight + 2) scrollTo({ top: scrollY + y, behavior: quiet.matches ? 'instant' : 'smooth' }); }, 160); };
const set = () => { let e = null; try { e = location.hash.length > 1 && document.querySelector('main > ' + location.hash); } catch { /* not a name */ } goal = e || null; until = performance.now() + 5000; aim(); };
addEventListener('hashchange', set); addEventListener('scroll', aim, { passive: true }); for (const k of ['wheel', 'touchstart', 'pointerdown', 'keydown']) addEventListener(k, () => { goal = null; }, { passive: true, capture: true });
document.addEventListener('click', e => { const a = e.target.closest?.('a[href^="#"]'); if (a && a.hash == location.hash) setTimeout(set); }); { const ro = new ResizeObserver(aim); document.querySelectorAll('main > section').forEach(s => ro.observe(s)); }
if (performance.getEntriesByType?.('navigation')[0]?.type == 'navigate') set();

// On paper everything that is folded is open.
// And the question about the year is printed with its own answer, whatever is being looked for at that moment.
const asked = ['#find-title', '#find .find-answer'].map(q => document.querySelector(q)).filter(Boolean).map(e => { const c = e.cloneNode(true); c.removeAttribute('id'); c.querySelectorAll('[id]').forEach(q => q.removeAttribute('id')); return [e, c]; });
addEventListener('beforeprint', () => asked.forEach(([e, c]) => { if (e.isConnected) { e.after(c); e.classList.add('paper-off'); } })); addEventListener('afterprint', () => asked.forEach(([e, c]) => { c.remove(); e.classList.remove('paper-off'); }));
let opened = []; addEventListener('beforeprint', () => { opened = [...document.querySelectorAll('details:not([open])')]; opened.forEach(d => { d.open = true; }); }); addEventListener('afterprint', () => { opened.forEach(d => { d.open = false; }); opened = []; });

/* Type his name, or touch him in the bar when you are at the top already: he comes out, runs over the words in front of you and goes home again. */
const pen = document.createElement('canvas').getContext('2d');
const cut = cjk && window.Intl?.Segmenter ? new Intl.Segmenter(lang, { granularity: 'word' }) : null, pieces = s => cut ? [...cut.segment(s)].filter(q => q.isWordLike).map(q => Object.assign([q.segment], { index: q.index })) : s.matchAll(/\S+/g); // Chinese and Japanese put no spaces between words
const words = () => { // the first line of the heading you are looking at: where each word starts and ends, and how high its letters are
  let best, far = 1e9; for (const h of document.querySelectorAll('main h1, main h2')) { const b = h.getBoundingClientRect(), d = Math.abs(b.top - innerHeight * .25); if (b.top > 60 && b.top < innerHeight - 60 && d < far && getComputedStyle(h).visibility == 'visible' && h.checkVisibility?.({ opacityProperty: true }) !== false) { best = h; far = d; } } if (!best) return null;
  const cs = getComputedStyle(best), list = [], tree = document.createTreeWalker(best, NodeFilter.SHOW_TEXT); pen.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`; const r = document.createRange();
  for (let t; t = tree.nextNode();) for (const m of pieces(t.data)) { r.setStart(t, m.index); r.setEnd(t, m.index + m[0].length); const b = r.getBoundingClientRect(), k = pen.measureText(m[0]); if (b.width) list.push({ x: b.left, w: b.width, y: b.top + scrollY + (k.fontBoundingBoxAscent ?? b.height * .8) - k.actualBoundingBoxAscent }); }
  if (!list.length) return null; const top = Math.min(...list.map(q => q.y)); return { h: best, line: list.filter(q => q.y < top + parseFloat(cs.fontSize) * .5).slice(0, 5) };
};
let svg, him, size, busy = false; const roll = chance(12);
const comeOut = () => {
  if (busy || quiet.matches) return; const w = words(), own = mark.querySelector('svg'); if (!w) return; busy = true;
  if (!svg) { svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); svg.classList.add('out'); svg.setAttribute('aria-hidden', 'true'); document.body.append(svg); him = new Mah(svg, 1, 61); size = new Spring(1, .42, .8);
    toy(svg, { size() {}, step(dt) { him.s = size.step(dt); him.step(dt); }, draw() { him.draw(); } }); }
  const at = () => { const b = own.getBoundingClientRect(); return { x: b.left + b.width / 2, y: b.bottom + scrollY - off, s: b.width / 216 }; }, off = scrollY, css = getComputedStyle(mast);
  svg.style.top = off + 'px'; svg.style.setProperty('--mah', css.getPropertyValue('--mah')); svg.style.setProperty('--eye', css.getPropertyValue('--eye'));
  const from = at(), big = Math.min(.46, Math.max(.27, parseFloat(getComputedStyle(w.h).fontSize) / 250)), m = him; m.drop(); m.air = null; m.x = from.x; m.y = from.y; size.set(from.s); m.s = from.s; svg.removeAttribute('hidden'); own.classList.add('gone');
  const stops = w.line.map((q, i) => ({ x: Math.min(innerWidth - 100 * big, i ? q.x + q.w / 2 : q.x + Math.min(q.w / 2, 110 * big)), y: q.y - off }));
  const dip = k => w.h.animate?.([{ translate: '0 0' }, { translate: `0 ${k}px`, easing: 'ease-out' }, { translate: '0 0' }], { duration: 300 });
  const home = () => { m.look(-14, -12); m.cue(420, () => { m.blink(); size.go(from.s, .5, 1); }); m.hop(() => at().x, () => at().y, { h: 60, wait: 620, eyes: false, T: .62, land: () => { m.cue(330, () => { own.classList.remove('gone'); svg.setAttribute('hidden', ''); busy = false; }); } }); };
  const next = i => { dip(4); if (i == stops.length - 1) { m.cue(260, () => m.look(0, 0)); m.cue(520, () => m.blink()); m.cue(760, () => m.joy(2, 60)); m.cue(2000, home); return; } const q = stops[i + 1]; m.hop(q.x, q.y, { h: 34 + 46 * roll(), wait: 110, land: () => next(i + 1) }); };
  m.look(10, 14); m.cue(260, () => size.go(big, .5, .7)); m.hop(stops[0].x, stops[0].y, { h: 46, wait: 330, eyes: false, T: .52, land: () => next(0) });
};
let typed = ''; addEventListener('keydown', e => { if (e.metaKey || e.ctrlKey || e.altKey || typing(e) || e.key.length != 1) return; typed = (typed + e.key.toLowerCase()).slice(-3); if (typed == 'mah') { typed = ''; comeOut(); } });
mark.addEventListener('click', e => { if (scrollY < 8 && !e.metaKey && !e.ctrlKey && !e.shiftKey) { e.preventDefault(); comeOut(); } });

// The menu of languages: it leads to the same section of the other page, and shuts when you look elsewhere.
const tongues = document.querySelector('.tongues');
if (tongues) {
  const shut = back => { if (!tongues.open) return; tongues.open = false; if (back) tongues.querySelector('summary').focus(); };
  tongues.addEventListener('toggle', () => { if (!tongues.open) return; const s = [...document.querySelectorAll('main > section')].filter(e => e.getBoundingClientRect().top <= innerHeight * .4).at(-1); for (const a of tongues.querySelectorAll('a')) a.hash = s?.previousElementSibling ? s.id : ''; });
  document.addEventListener('pointerdown', e => { if (!tongues.contains(e.target)) shut(); }); tongues.addEventListener('focusout', e => { if (e.relatedTarget && !tongues.contains(e.relatedTarget)) shut(); });
  tongues.addEventListener('keydown', e => { if (e.key == 'Escape') { e.stopPropagation(); shut(true); } const all = [...tongues.querySelectorAll('a')], i = all.indexOf(document.activeElement), to = { ArrowDown: i + 1, ArrowUp: i - 1, Home: 0, End: all.length - 1 }[e.key]; if (to == null || !tongues.open) return; e.preventDefault(); all[(to + all.length) % all.length].focus(); });
}
