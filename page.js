/* The page around the sections: starts each toy when it is near, the bar at the top, the buttons, the tab icon.
   For looking: ?only=find shows one section. ?test lets a script step the clock (window.__step). */
import { quiet, splash, stand } from './kit/mah.js';
const release = window.release || {}, main = document.getElementById('main'), only = new URLSearchParams(location.search).get('only');
if (only) for (const s of [...main.children]) if (s.id != only) s.remove();
const sections = [...main.children];

// Grounds that spread (kit: splash, enter). Until he lands the section wears the colours of the one before it: its words can be read, its toy waits.
const BEFORE = new Map(sections.map(s => [s, s.previousElementSibling?.dataset.ground]));
for (const s of sections) if ('splash' in s.dataset && BEFORE.get(s) && !quiet.matches && 'IntersectionObserver' in window) {
  const g = document.createElement('i'); g.className = 'ground'; g.setAttribute('aria-hidden', 'true'); g.dataset.ground = s.dataset.ground; s.prepend(g); s.dataset.ground = BEFORE.get(s); s.classList.add('dry');
  // Only if his script has not come at all: then the ground comes without him, and he stands in his place later.
  const io = new IntersectionObserver(([e]) => { if (e.isIntersecting && e.intersectionRect.height > innerHeight * .3) { io.disconnect(); setTimeout(() => s.entering || splash(s), 1500); } }, { threshold: [.05, .17, .3, .5] }); io.observe(s);
}

// Each section has one module, s/<id>.js, with export default section => {}. It is fetched a screen before it is seen.
const start = async s => { if (s.started) return; s.started = true; try { (await import(`./s/${s.id}.js`)).default?.(s); } catch (e) { console.error(s.id, e); if (s.classList.contains('dry')) splash(s); } films(s); };
const near = new IntersectionObserver(es => es.forEach(e => { if (e.isIntersecting) { near.unobserve(e.target); start(e.target); } }), { rootMargin: '90% 0px' });
sections.forEach(s => near.observe(s));
addEventListener('beforeprint', () => sections.forEach(s => splash(s, 0, 0, true)));

// <div data-piece="awake">…</div> keeps what is in it until the film of that name is ready (settings.js, pieces). Then the film takes its place.
async function films(s) {
  for (const box of s.querySelectorAll('[data-piece]')) if ((release.pieces || []).includes(box.dataset.piece)) {
    await import('./motion/mah-motion.js'); const f = document.createElement('mah-motion');
    for (const k of ['field', 'tight', 'once', 'theme']) if (k in box.dataset) f.setAttribute(k, box.dataset[k]);
    f.setAttribute('piece', box.dataset.piece); if (box.getAttribute('aria-label')) f.setAttribute('label', box.getAttribute('aria-label')); f.addEventListener('mah-ready', () => { box.replaceChildren(f); }, { once: true }); f.style.cssText = 'position:absolute;visibility:hidden;width:1px'; box.append(f); f.addEventListener('mah-ready', () => f.removeAttribute('style'), { once: true });
  }
}

// The bar: on the colour of what is under it, away while you read on, back when you turn round.
const mast = document.querySelector('.mast'), links = [...mast.querySelectorAll('nav a')]; let last = scrollY, turn = scrollY, waiting = false;
const bar = () => {
  waiting = false; const y = Math.max(0, scrollY), at = sections.findLast?.(s => s.getBoundingClientRect().top <= 34) || sections[0];
  if (at) { const g = at.dataset.mast && y < 60 ? at.dataset.mast : at.dataset.ground; if (mast.dataset.ground != g) mast.dataset.ground = g || 'paper'; links.forEach(a => a.hash == '#' + at.id && !a.classList.contains('get') ? a.setAttribute('aria-current', 'true') : a.removeAttribute('aria-current')); }
  if ((y > last) != (last > turn)) turn = last; if (y - turn > 60 && y > 120) mast.classList.add('away'); else if (turn - y > 30 || y < 40) mast.classList.remove('away');
  if (at?.id == 'get' && at.getBoundingClientRect().top > -110) mast.classList.add('away'); // here the menu bar is his
  mast.classList.toggle('over-page', y > 40); last = y;
};
addEventListener('scroll', () => { if (!waiting) { waiting = true; requestAnimationFrame(bar); } }, { passive: true }); addEventListener('resize', bar); sections.forEach(s => s.addEventListener('ground', bar)); bar();
{ const svg = mast.querySelector('svg'); stand(svg, 51); }

// Old addresses still work.
const OLD = { '#history': '#record', '#agents': '#ask', '#macs': '#ask', '#reviews': '#changed', '#review': '#changed', '#privacy': '#carry', '#limits': '#pace', '#year': '#record', '#keep': '#record' };
const old = () => { if (OLD[location.hash]) location.replace(OLD[location.hash]); }; addEventListener('hashchange', old); old();

// Download and GitHub: <a data-get="download"> and <a data-get="repository">. [data-soon] is only shown while nothing is public, [data-ready] only after that.
for (const a of document.querySelectorAll('[data-get]')) {
  if (release.available) a.href = release[a.dataset.get]; else if (a.closest('#get')) { a.removeAttribute('href'); a.setAttribute('role', 'link'); a.setAttribute('aria-disabled', 'true'); } else a.href = '#get';
}
for (const e of document.querySelectorAll('[data-soon]')) e.hidden = !!release.available; for (const e of document.querySelectorAll('[data-ready]')) e.hidden = !release.available;

// He shuts his eyes in the tab while you are away.
const icon = document.querySelector('link[rel=icon][type="image/svg+xml"]');
document.addEventListener('visibilitychange', () => { icon.href = document.hidden ? 'media/asleep.svg' : 'media/icon.svg'; });
