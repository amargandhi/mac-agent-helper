/* 1. The menu bar, open. The panel works (panel-view.js draws it, here it is moved). He is the icon in the bar. When an account opens he hops down and walks its forecast:
   the dots appear where he steps, he looks at what is left over at the end, and goes home. The icon shuts the panel, like a tongue, and puts it out again. */
import { Mah, Spring, toy, clamp, n, quiet, fall } from '../kit/mah.js';
import { panel, menu, FIRST, GRAPH, WEEKS } from './panel-view.js';

export default section => {
  const $ = s => section.querySelector(s), box = $('#panel-box'), icon = $('#panel-icon'), svg = $('#panel-him'); svg.replaceChildren(); const mah = new Mah(svg, 1, 31);
  let s = structuredClone(FIRST), W = 0, slot = { x: 0, y: 0, s: .16 }, at = 'bar', walk = 0, shown = true, pop = null, seen = 0, pointer = null, touched = false; const dip = new Spring(0, .42, .4);
  const here = e => { const a = e.getBoundingClientRect(), b = section.getBoundingClientRect(); return { x: a.left - b.left + a.width / 2, y: a.top - b.top, w: a.width, h: a.height }; }, unit = () => box.offsetWidth / 348;

  /* ---- drawing it again: what was there before moves to where it is now */
  const spot = e => e?.dataset?.who ? `[data-who="${e.dataset.who}"]` : e?.dataset?.type ? `button[data-type=${e.dataset.type}]` : e?.matches?.('.pn-fresh') ? '.pn-fresh' : e?.closest('[data-menu]') ? `[data-menu=${e.dataset.menu}]` : e?.dataset?.view ? `[data-view=${e.dataset.view}]:is(button)` : e?.closest('[data-id]') ? `[data-id=${e.closest('[data-id]').dataset.id}] ${e.matches('.pn-replay') ? '.pn-replay' : '.pn-press'}` : e?.matches?.('.pn-add') ? '[data-menu=graph]' : null;
  function draw(change = {}) {
    const old = new Map([...box.querySelectorAll('[data-id]')].map(e => [e.dataset.id, e.offsetTop])), bars = new Map([...box.querySelectorAll('.pn-row .pn-bar')].map(e => [e.closest('[data-id]').dataset.id, [e.style.cssText, e.firstElementChild.offsetLeft]])), view = s.view, h = box.offsetHeight, focus = box.contains(document.activeElement) ? spot(document.activeElement) : null;
    shut(); Object.assign(s, change); box.innerHTML = panel(s); if (focus) (box.querySelector(focus) || box.querySelector('.pn-add, [data-menu]'))?.focus({ preventScroll: true });
    if (quiet.matches || !box.animate) return; const now = box.offsetHeight, ease = 'cubic-bezier(.3,.9,.3,1)';
    if (Math.abs(now - h) > 1) box.animate([{ height: h + 'px', overflow: 'clip' }, { height: now + 'px', overflow: 'clip' }], { duration: 340, easing: ease });
    if (view != s.view) { const seg = box.querySelector('.pn-seg'); seg.dataset.view = view; seg.offsetWidth; seg.dataset.view = s.view; box.querySelectorAll('.pn-list > li').forEach((e, i) => e.animate([{ opacity: 0, transform: 'translateY(8px)' }, { opacity: 1, transform: 'none' }], { duration: 300, delay: i * 35, fill: 'backwards', easing: ease })); return; }
    for (const e of box.querySelectorAll('[data-id]')) { const d = (old.get(e.dataset.id) ?? e.offsetTop) - e.offsetTop; if (d) e.animate([{ transform: `translateY(${d}px)` }, { transform: 'none' }], { duration: 340, easing: ease }); }
    if ('left' in change || 'limit' in change) for (const e of box.querySelectorAll('.pn-row .pn-bar')) { const b = bars.get(e.closest('[data-id]').dataset.id); if (!b) continue; const to = e.style.cssText; e.style.cssText = b[0]; const u = e.firstElementChild, t = getComputedStyle(e).getPropertyValue('--v'); u.offsetWidth; e.offsetWidth; e.style.cssText = to; void t; }
    if (change.graph && change.graph.type != 'combined') box.querySelectorAll('.pn-graph .pn-went, .pn-graph .pn-under').forEach(e => e.animate([{ clipPath: 'inset(-20px 100% -20px 0)' }, { clipPath: 'inset(-20px -20px -20px 0)' }], { duration: 620, easing: 'cubic-bezier(.4,0,.2,1)' })), box.querySelectorAll('.pn-col').forEach(e => { e.style.transformBox = 'fill-box'; e.style.transformOrigin = '50% 100%'; e.animate([{ transform: 'scaleY(0)' }, { transform: 'none' }], { duration: 420, delay: Math.min(400, 24 * +e.style.getPropertyValue('--i')), fill: 'backwards', easing: ease }); });
  }

  /* ---- an opened account: the line runs, he comes and walks on */
  const parts = () => ({ card: box.querySelector('.pn-card'), next: box.querySelector('.pn-next'), line: box.querySelector('.pn-line') });
  function reveal(wait = 0) {
    const { card, next, line } = parts(); if (!card || quiet.matches) return; const id = ++walk, went = line.querySelector('.pn-went'), now = line.querySelector('.pn-now'), [fx, fy] = next.dataset.from.split(' ').map(Number), [tx, ty] = next.dataset.to.split(' ').map(Number), dots = next.querySelector('.pn-dots'), rest = [...next.children].filter(e => e != dots), out = next.querySelector('.pn-out'), says = card.querySelector('.pn-answer');
    const len = went.getTotalLength(); went.style.strokeDasharray = len; went.animate([{ strokeDashoffset: len }, { strokeDashoffset: 0 }], { duration: 620, delay: wait, fill: 'backwards', easing: 'cubic-bezier(.4,0,.3,1)' }).onfinish = () => { went.style.strokeDasharray = ''; };
    line.querySelector('.pn-under').animate([{ opacity: 0 }, { opacity: 1 }], { duration: 400, delay: wait + 420, fill: 'backwards' }); now.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 120, delay: wait + 560, fill: 'backwards' });
    for (const e of rest) e.style.opacity = 0; const cover = p => dots.setAttribute('d', `M${fx} ${fy}L${n(fx + (tx - fx) * p)} ${n(fy + (ty - fy) * p)}`); cover(0); dots.style.opacity = 0;
    const end = () => { cover(1); dots.style.opacity = ''; for (const e of rest) { e.style.opacity = ''; if (e != out) e.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 200 }); } }, live = () => id == walk && next.isConnected && shown;
    const spotAt = p => () => { const r = line.getBoundingClientRect(), b = section.getBoundingClientRect(), k = r.width / 270; return { x: r.left - b.left + (fx + (tx - fx) * p) * k, y: r.top - b.top + (fy + (ty - fy) * p) * k - 5 * k }; };
    // Nobody could see him walk: then the forecast is simply there.
    const r = line.getBoundingClientRect(); if (r.bottom > innerHeight + 30 || r.top < 0 || !shown) { setTimeout(end, wait + 650); return; }
    const steps = clamp(Math.round((tx - fx) * unit() / 44), 2, 4), go = i => { if (!live()) return end(), home(); if (i > steps) { mah.look(14, 3); mah.cue(120, () => live() && end()); mah.cue(260, () => mah.look(2, -13)); mah.cue(620, () => mah.blink()); mah.cue(1050, home); return; }
      const p = i / steps, a = (i - 1) / steps, q = spotAt(p), T = .24; dots.style.opacity = ''; mah.hop(() => q().x, () => q().y, { h: 15 * unit(), T, wait: 60, eyes: false, land: () => go(i + 1) }); mah.look(13, 6); let k = 0; const roll = () => { if (!next.isConnected) return; k += 1 / (T * 60); cover(Math.min(p, a + (p - a) * k)); if (k < 1) mah.cue(16, roll); }; mah.cue(60, roll); };
    mah.drop(); mah.cue(wait + 260, () => { if (!live()) return end(); const q = spotAt(0); at = 'walk'; mah.look(4, 13); mah.hop(() => q().x, () => q().y, { h: 26, T: clamp(fall(Math.max(40, (q().y - mah.y) * .55)), .34, .52), wait: 120, eyes: false, land: () => { now.animate([{ transform: 'scale(1.5)' }, { transform: 'none' }], { duration: 260 }); mah.cue(90, () => go(1)); } }); });
  }
  /* The seven days as they open: the old week, the new one, and he drops on to the end of the highest line, sees where it stands, and goes home. */
  function weeks(wait = 0, visit = true) {
    const plot = box.querySelector('.pn-stack'); if (!plot || quiet.matches) return; const id = ++walk, r = plot.getBoundingClientRect(); if (r.bottom > innerHeight + 30 || r.top < 0 || !shown) return;
    plot.querySelectorAll('.was').forEach((e, i) => e.animate([{ clipPath: 'inset(-20px 100% -20px 0)' }, { clipPath: 'inset(-20px -20px -20px 0)' }], { duration: 460, delay: wait + i * 40, fill: 'backwards', easing: 'cubic-bezier(.4,0,.6,1)' }));
    plot.querySelectorAll('.pn-run').forEach((e, i) => { const p = e.firstElementChild, len = p.getTotalLength(); p.style.strokeDasharray = len; p.animate([{ strokeDashoffset: len }, { strokeDashoffset: 0 }], { duration: 620, delay: wait + 420 + i * 70, fill: 'backwards', easing: 'cubic-bezier(.4,0,.2,1)' }).onfinish = () => { p.style.strokeDasharray = ''; }; e.lastElementChild.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 140, delay: wait + 980 + i * 70, fill: 'backwards' }); });
    if (!visit) return; const dot = plot.querySelector('.pn-run circle'), live = () => id == walk && dot.isConnected && shown, spotOn = () => { const q = dot.getBoundingClientRect(), b = section.getBoundingClientRect(); return { x: q.left - b.left + q.width / 2, y: q.top - b.top }; };
    mah.drop(); mah.cue(wait + 760, () => { if (!live()) return; at = 'walk'; mah.look(2, 13); mah.hop(() => spotOn().x, () => spotOn().y, { h: 26, T: clamp(fall(Math.max(40, (spotOn().y - mah.y) * .55)), .34, .52), wait: 120, eyes: false, land: () => { dot.style.transformBox = 'fill-box'; dot.style.transformOrigin = 'center'; dot.animate([{ transform: 'scale(1.7)' }, { transform: 'none' }], { duration: 300, easing: 'cubic-bezier(.3,1.6,.5,1)' }); mah.cue(260, () => mah.look(-14, 6)); mah.cue(760, () => mah.blink()); mah.cue(1250, home); } }); });
  }
  function home() { if (at == 'bar') return; at = 'home'; const up = Math.max(30, 60 * unit()); mah.look(0, -13); mah.hop(() => slot.x, () => slot.y, { h: up * .7, T: .5, wait: 130, eyes: false, land: () => { at = 'bar'; dip.speed += 90; mah.cue(200, () => mah.look(0, 0)); } }); }
  const no = () => { if (at != 'bar' || quiet.matches) return; mah.rot.speed += 260; mah.cue(110, () => mah.rot.speed -= 420); mah.cue(260, () => mah.rot.go(0, .3, .6)); }; // that is only in the app

  /* ---- the menus */
  function shut(back) { if (!pop) return; const { from, node } = pop; pop = null; node.remove(); box.querySelectorAll('.pn-menu').forEach(e => e.remove()); from.setAttribute('aria-expanded', 'false'); if (back) from.focus({ preventScroll: true }); }
  const tick = '<svg class="pn-i tick" style="--s:12" viewBox="0 0 16 16" aria-hidden="true"><path d="M3 8.600L6.400 12L13 4" fill="none" stroke="currentColor" stroke-width="1.900" stroke-linecap="round" stroke-linejoin="round"/></svg>', more = '<svg class="pn-i pn-more" style="--s:10" viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3L11 8L6 13" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  function build(items) {
    const m = document.createElement('div'); m.className = 'pn-menu'; m.setAttribute('role', 'menu');
    for (const i of items) { if (!i) { m.append(document.createElement('hr')); continue; } if (typeof i == 'string') { const p = document.createElement('p'); p.textContent = i; m.append(p); continue; }
      const b = document.createElement('button'); b.type = 'button'; const deep = Array.isArray(i[1]); b.setAttribute('role', deep ? 'menuitem' : 'menuitemradio'); if (!deep) b.setAttribute('aria-checked', !!i[1]); b.innerHTML = (i[1] === true ? tick : '') + i[0] + (deep ? more : ''); m.append(b);
      if (deep) { b.setAttribute('aria-haspopup', 'menu'); const open = () => { if (b.sub?.isConnected) return b.sub; m.parentNode.querySelectorAll('.pn-menu.deep').forEach(e => e.remove()); const d = b.sub = build(i[1]); d.classList.add('deep'); box.append(d); const u = unit(), right = m.offsetLeft + m.offsetWidth - 4 * u, x = right + d.offsetWidth < box.offsetWidth + 40 ? right : m.offsetLeft + 26 * u; d.style.left = x + 'px'; d.style.top = m.offsetTop + b.offsetTop - 5 * u + (x == right ? 0 : 24 * u) + 'px'; return d; }; b.addEventListener('pointerenter', e => e.pointerType == 'mouse' && open()); b.addEventListener('click', e => { e.stopPropagation(); open().querySelector('button').focus({ preventScroll: true }); }); b.open = open; }
      else { b.addEventListener('pointerenter', () => { if (!m.classList.contains('deep')) box.querySelectorAll('.pn-menu.deep').forEach(e => e.remove()); }); b.addEventListener('click', e => { e.stopPropagation(); const f = pop?.from.dataset.menu; pop?.from.focus({ preventScroll: true }); draw(i[2]); if ((s.open || s.under) && !i[2].graph) reveal(); else if (i[2].graph?.type == 'combined') weeks(0, false); if (f && !box.contains(document.activeElement)) box.querySelector(`[data-menu=${f}]`)?.focus({ preventScroll: true }); }); }
    }
    return m;
  }
  function drop(from) { const again = pop?.from == from; shut(); if (again) return; const node = build(menu(from.dataset.menu, s)); box.append(node); pop = { from, node }; from.setAttribute('aria-expanded', 'true'); let x = 0, y = 0; for (let e = from; e && e != box; e = e.offsetParent) { x += e.offsetLeft; y += e.offsetTop; } node.style.left = clamp(from.dataset.menu == 'column' ? x + from.offsetWidth - node.offsetWidth : x, 6, box.offsetWidth - node.offsetWidth - 6) + 'px'; node.style.top = y + from.offsetHeight + 3 + 'px'; }
  box.addEventListener('keydown', e => { const m = e.target.closest('.pn-menu'); if (!m) { if (e.key == 'ArrowDown' && e.target.dataset?.menu) { e.preventDefault(); if (!pop) drop(e.target); pop?.node.querySelector('button').focus({ preventScroll: true }); } if (e.key == 'Escape') shut(true); return; }
    const all = [...m.querySelectorAll('button')], i = all.indexOf(e.target), to = { ArrowDown: all[(i + 1) % all.length], ArrowUp: all.at(i - 1), Home: all[0], End: all.at(-1) }[e.key]; if (to) { e.preventDefault(); to.focus({ preventScroll: true }); }
    if (e.key == 'ArrowRight' && e.target.open) e.target.open().querySelector('button').focus({ preventScroll: true }); if (/ArrowLeft|Escape/.test(e.key)) { e.stopPropagation(); if (m.classList.contains('deep')) { const up = [...pop.node.querySelectorAll('button')].find(b => b.sub == m); m.remove(); up?.focus({ preventScroll: true }); } else if (e.key == 'Escape') shut(true); } if (e.key == 'Tab') shut(); });
  document.addEventListener('click', e => { if (pop && !e.target.closest('.pn-menu, [data-menu]')) shut(); });

  box.addEventListener('click', e => {
    touched = true; const t = e.target.closest('button, .pn-link, .pn-row.bare, .pn-foot svg, .pn-do'); if (!t || t.closest('.pn-menu')) return; if (t.dataset.menu) return drop(t); if (t.dataset.view) return t.dataset.view == s.view || (walk++, home(), draw({ view: t.dataset.view }), (t.dataset.view == 'account' ? s.open : s.under) && reveal(200));
    if (t.dataset.type) { const type = t.dataset.type == 'rings' ? 'rings' : 'combined'; if (type == s.graph.type) return; walk++; home(); draw({ graph: { ...WEEKS, type } }); return weeks(0, false); }
    if (t.matches('.pn-fresh')) { t.querySelector('svg').animate?.([{ rotate: '0deg' }, { rotate: '-360deg' }], { duration: quiet.matches ? 0 : 620, easing: 'cubic-bezier(.3,0,.2,1)' }); home(); return weeks(); }
    if (t.dataset.who) { const under = s.under == t.dataset.who ? null : t.dataset.who; walk++; draw({ under }); if (under) reveal(160); else home(); return; }
    if (t.matches('.pn-replay')) return reveal(); if (t.matches('.pn-add')) { walk++; return draw({ graph: { ...GRAPH } }); return weeks(0, false); } if (t.matches('.pn-quit')) { flip(); return; }
    const id = t.closest('[data-id]')?.dataset.id; if (t.matches('.pn-press')) { if (s.view == 'mac') return draw({ mac: s.mac == id ? null : id }); const on = s.open != id; walk++; draw({ open: on ? id : null }); if (on) reveal(160); else home(); return; } no();
  });

  /* ---- the panel in and out: he ducks and it comes out from under his line */
  let film = null; function flip(on = !shown) {
    if (on == shown) return; shown = on; $('.panel-hang').dataset.shut = !on; walk++; shut(); icon.setAttribute('aria-expanded', on); film?.cancel(); const hang = $('.panel-hang'); if (at != 'bar') { mah.drop(); mah.air = null; at = 'bar'; mah.x = slot.x; mah.y = slot.y; }
    if (quiet.matches || !box.animate) { box.style.visibility = on ? '' : 'hidden'; return; } const b = box.getBoundingClientRect(), i = icon.getBoundingClientRect(); box.style.setProperty('--from', i.left + i.width / 2 - b.left + 'px'); hang.dataset.shut = !on; box.style.visibility = ''; const k = .09;
    mah.look(0, 13); mah.gap.go(on ? -13 : 20, .12, .9); mah.sy.go(on ? .8 : 1.06, .12, .9); mah.cue(130, () => { mah.gap.go(0, .3, .5); mah.sy.go(1, .32, .5); dip.speed += 150; }); mah.cue(700, () => { mah.look(0, 0); mah.blink(); });
    film = box.animate(on ? [{ transform: `scale(${k}, .02)`, easing: 'cubic-bezier(.3,.1,.3,1)' }, { transform: `scale(${k * 1.4}, .6)`, offset: .3, easing: 'cubic-bezier(.3,0,.2,1)' }, { transform: 'scale(1.02, 1.015)', offset: .7, easing: 'ease-in-out' }, { transform: 'none' }] : [{ transform: 'none', easing: 'cubic-bezier(.4,0,.6,1)' }, { transform: `scale(${k * 1.4}, .7)`, offset: .5, easing: 'cubic-bezier(.6,0,1,.7)' }, { transform: `scale(${k}, .02)` }], { duration: on ? 520 : 300, delay: on ? 90 : 0, fill: 'backwards' });
    film.onfinish = () => { if (!shown) box.style.visibility = 'hidden'; film = null; };
  }
  icon.addEventListener('click', () => { touched = true; flip(); }); addEventListener('pointermove', e => { pointer = [e.clientX, e.clientY]; }, { passive: true });

  toy(section, {
    size(w) { W = w; const i = here(icon), f = $('#panel-icon svg').getBoundingClientRect(); i.x = f.left + f.width / 2 - section.getBoundingClientRect().left; /* the app can set the highest limit beside him, as here */ slot = { x: i.x, y: i.y + i.h / 2 + f.height * .35, s: f.height * .70 / 186 }; svg.setAttribute('viewBox', `0 0 ${w} ${section.offsetHeight}`); if (at == 'bar') { mah.x = slot.x; mah.y = slot.y; } mah.s = slot.s; box.style.setProperty('--from', slot.x - here(box).x + box.offsetWidth / 2 + 'px'); },
    step(dt) { seen += dt; dip.step(dt); if (at == 'bar') { mah.x = slot.x; mah.y = slot.y + dip.v; if (pointer && !mah.cues.length && !quiet.matches) { const b = section.getBoundingClientRect(); mah.lookAt(pointer[0] - b.left, pointer[1] - b.top); } } mah.step(dt); },
    draw() { mah.draw(); svg.classList.toggle('walk', at != 'bar'); },
    meet() { icon.classList.add('live'); if (!touched) { weeks(innerWidth < 1000 ? 300 : 500); } }
  });
  // Under the fold on a phone: the line runs when it comes into sight.
};
