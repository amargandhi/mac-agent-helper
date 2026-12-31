/* The app's menu bar panel, drawn from one set of made-up facts. Pure: it only gives HTML, so tools/site/still.mjs can write the first picture into panel.html for readers without JavaScript.
   1 unit = 1 point of the real panel (348 wide). Measured on the app's own pictures of 28 December 2026 (panel-open-account, panel-macs, panel-graph-*). Words are the app's own.
   29 December 2026: the graph above the list, its switch and the capacity of the Macs follow the release candidate (RC13, panel-graph-weekly, panel-graph-weekly-macs).
   Only states the app has: the forecast stands in an opened account, never on the closed row. */
import { t as say_, root, weekday, dayMonth, fullDay } from '../kit/words.js';
const n = v => Math.round(v * 100) / 100, HOUR = 36e5, clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
export const NOW = Date.UTC(2026, 11, 28, 9, 41), LENGTH = { week: 168, hours: 5 };
const two = v => String(v).padStart(2, '0');
export const clock = t => { const d = new Date(t); return two(d.getUTCHours()) + ':' + two(d.getUTCMinutes()); }, when = t => (new Date(t).getUTCDate() == 28 ? '' : weekday(t) + ' ') + clock(t);
const day = fullDay;

/* ---- the facts. used 0 to 1, left = hours to the reset, shape = how the week went so far (share of `used` at equal steps). */
export const ACCOUNTS = [
  { id: 'own', app: 'claude', name: 'Personal', plan: 'Claude Pro', mail: 'me@example.com', macs: ['Air'], c: 'rust', before: .74, week: { used: .41, left: 46.3167, shape: [0, .07, .2, .27, .29, .46, .62, .7, .72, .84, 1] }, hours: { used: .12, left: 3.7, shape: [0, .3, .5, 1] } },
  { id: 'work', app: 'claude', name: 'Work', plan: 'Claude Max', mail: 'work@example.com', macs: ['Pro', 'mini'], c: 'claude', before: .97, week: { used: .62, left: 80.3167, shape: [0, .11, .3, .38, .45, .7, .83, .86, 1] }, hours: { used: .38, left: 1.5, shape: [0, .12, .4, .66, .8, 1] } },
  { id: 'codex', app: 'codex', name: 'Codex', plan: 'Codex Plus', mail: 'work@example.com', macs: ['Pro', 'mini'], c: 'codex', before: 1, week: { used: .49, left: 85.45, shape: [0, .16, .27, .5, .55, .78, .9, 1] }, hours: { used: .34, left: 3.2, shape: [0, .2, .7, 1] } },
  { id: 'antigravity', app: 'antigravity', name: 'Antigravity', macs: ['Pro'] }
];
export const MACS = [
  { id: 'pro', name: 'Pro', here: true, why: 'Heavy swap', work: 'Weather, Website +1', load: 2, agents: [['claude', 'Weather', '24 min'], ['codex', 'Website', '1 hr 12 min'], ['claude', 'Recipes', 'Quiet for 22 min']], who: ['work', 'codex', 'antigravity'] },
  { id: 'mini', name: 'mini', work: 'Renders', load: 1, agents: [['codex', 'Renders', '6 min'], ['claude', 'Weather', '18 min']], who: ['work', 'codex'] },
  { id: 'air', name: 'Air', load: 1, agents: [], who: ['own'] }
];
/* Where a limit is going, as the app says it: early (all used before the reset), lost (some goes unused), onTrack. */
export const forecast = (a, key = 'week') => {
  const l = a[key]; if (!l) return null; const L = LENGTH[key], gone = L - l.left, reset = Math.round((NOW + l.left * HOUR) / 6e4) * 6e4, x = gone / L, full = gone / l.used, end = l.used / x, out = Math.round((NOW + (full - gone) * HOUR) / 6e4) * 6e4;
  const situation = full < L - Math.max(1 / 6, L * .02) ? 'early' : end < .97 ? 'lost' : 'onTrack', unused = Math.round((1 - Math.min(1, end)) * 100);
  return { ...l, x, reset, begin: reset - L * HOUR, situation, unused, out, fx: situation == 'early' ? full / L : 1, fy: situation == 'early' ? 1 : Math.min(1, end),
    words: situation == 'early' ? say_('Runs out around {when}', { when: when(out) }) : situation == 'lost' ? say_('About {n}% unused by {when}', { n: unused, when: when(reset) }) : say_('{n}% used', { n: Math.round(l.used * 100) }) };
};

/* ---- the week in tokens: 225M, the same figures as further down the page */
const WEEK = { claude: [38, 22, 25, 1.5, 32, 13.5, 34], codex: [19, 5.8, 3, .7, 17, 5.3, 2.2], antigravity: [0, 3, 0, 0, 0, 3, 0] }, RATE = { claude: .741, codex: .509, antigravity: .3 }, NAMES = { claude: 'Claude', codex: 'Codex', antigravity: 'Antigravity' };
const NAMED = { provider: [['Claude', 'claude'], ['Codex', 'codex'], ['Antigravity', 'antigravity']], account: [['Work', 'claude'], ['Codex', 'codex'], ['Personal', 'rust'], ['Antigravity', 'antigravity']], project: [['Weather', 'weather'], ['Website', 'website'], ['Recipes', 'recipes'], ['Renders', 'renders']], mac: [['Pro', 'mac1'], ['mini', 'mac2'], ['Air', 'mac3']], total: [['Total', 'ink']] };
const SHARE = { project: [.31, .29, .23, .17], mac: [.55, .3, .15] };
export const tokens = ({ kind, by, period }) => {
  const src = Object.entries(WEEK), long = period == 'month', hours = period == 'today';
  const days = src.map(([k, v]) => [k, long ? Array.from({ length: 30 }, (_, i) => v[(i + 5) % 7] * (.62 + .5 * Math.abs(Math.sin(i * 1.9 + k.length)))).map((q, i) => i > 22 ? v[i - 23] : q) : hours ? [0, 0, 0, 0, 0, 0, .04, .3, .46, .2].map(q => q * v[6]) : v]).map(([k, v]) => [k, kind == 'cost' ? v.map(q => q * RATE[k]) : v]);
  const all = days[0][1].map((_, i) => days.reduce((s, d) => s + d[1][i], 0)); let rows;
  if (by == 'provider') rows = days.map(d => d[1]); else if (by == 'total') rows = [all]; else if (by == 'account') rows = [days[0][1].map((v, i) => v * (.66 + .14 * Math.sin(i * 2))), days[1][1], days[0][1].map((v, i) => v * (.34 - .14 * Math.sin(i * 2))), days[2][1]];
  else rows = SHARE[by].map((s, j) => all.map((v, i) => { const w = SHARE[by].map((q, m) => q * (1 + .55 * Math.sin(i * 1.7 + m * 2.4))); return v * w[j] / w.reduce((a, b) => a + b); }));
  return { rows: rows.map((v, i) => ({ name: say_(NAMED[by][i][0]), c: NAMED[by][i][1], v, sum: v.reduce((a, b) => a + b, 0) })), sum: all.reduce((a, b) => a + b, 0), labels: hours ? [['00:00', .5], ['04:00', 4.5], ['08:00', 8.5]] : long ? [[-1, .5], [7, 7.5], [14, 14.5], [21, 21.5], [28, 28.4]].map(([d, at]) => [dayMonth(Date.UTC(2026, 11, d < 0 ? 0 : d)), at]) : Array.from({ length: 7 }, (_, i) => [weekday(Date.UTC(2026, 11, 22 + i)), i + .5]), count: all.length };
};

/* ---- small pictures, 16 x 16, as in the app's window kit */
const line = (d, w = 1.4) => `<path d="${d}" fill="none" stroke="currentColor" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"/>`, dot = (x, y, r) => `<circle cx="${x}" cy="${y}" r="${r}" fill="currentColor"/>`;
const gear = (() => { let d = ''; for (let i = 0; i < 8; i++) { const a = i * 45, p = (q, r) => `${n(8 + r * Math.cos(q * Math.PI / 180))} ${n(8 + r * Math.sin(q * Math.PI / 180))}`; d += `${i ? 'L' : 'M'}${p(a - 15, 5.2)}L${p(a - 9, 6.9)}L${p(a + 9, 6.9)}L${p(a + 15, 5.2)}`; } return d + 'Z'; })();
const SYM = {
  right: line('M6 3L11 8L6 13', 1.7), down: line('M3 6L8 11L13 6', 1.7), updown: line('M4.6 6L8 2.6L11.4 6M4.6 10L8 13.400L11.4 10', 1.6), plus: line('M8 2.6V13.400M2.6 8H13.400', 1.5), out: line('M4 12L12 4M5.6 4H12V10.4', 1.5),
  reset: line('M12.7 5A5.6 5.6 0 1 0 13.6 8M13 1.9V5.2H9.7', 1.6), replay: line('M2.6 5.2A6.1 6.1 0 1 1 1.9 8.6M2.3 2.5V5.6H5.4', 1.25) + '<path d="M6.6 5.4L11 8L6.6 10.6Z" fill="currentColor"/>', gear: line(gear, 1.2) + '<circle cx="8" cy="8" r="2.1" fill="none" stroke="currentColor" stroke-width="1.2"/>', dots: dot(3, 8, 1.3) + dot(8, 8, 1.3) + dot(13, 8, 1.3), graph: line('M2 2V14H14.500', 1.2) + line('M4 11L6.6 7.600L9 9.4L13.4 4.6', 1.2) + [[4, 11], [6.600, 7.600], [9, 9.4], [13.400, 4.600]].map(p => dot(...p, 1)).join(''), save: line('M8 2.4V9.6M5 6.8L8 9.8L11 6.8', 1.4) + line('M3 9.4V12.2Q3 13.4 4.2 13.4H11.8Q13 13.4 13 12.2V9.4', 1.4), pencil: line('M3 13L3.6 10.4L11.2 2.8L13.2 4.8L5.6 12.4Z', 1.2), tick: line('M3 8.6L6.4 12L13 4', 1.9), room: '<circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M4.8 8.3L7 10.6L11.2 5.6" fill="none" stroke="var(--pn-bg)" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>', tight: '<circle cx="8" cy="8" r="6.2" fill="none" stroke="var(--pn-ink)" stroke-width="1.6"/><path d="M8 1.800A6.200 6.200 0 0 0 8 14.200Z" fill="var(--pn-ink)"/>',
  laptop: '<rect x="3" y="3.4" width="10" height="7.6" rx="1.2" fill="currentColor" fill-opacity=".25" stroke="currentColor" stroke-width="1.1"/>' + line('M1 12.700H15', 1.5), mini: '<rect x=".8" y="5.4" width="14.4" height="5.4" rx="1.8" fill="currentColor"/><path d="M3.600 8.1H3.7M6 8.1H6.1M12 8.1H12.1" stroke="var(--pn-bg)" stroke-width="1.2" stroke-linecap="round"/>'
};
export const sym = (k, s = 16, cl = '') => `<svg class="pn-i ${cl}" style="--s:${s}" viewBox="0 0 16 16" aria-hidden="true">${SYM[k]}</svg>`;
const MAC = { laptop: '<rect x="4" y="3" width="24" height="16.500" rx="1.6" fill="#2b2c31"/><rect x="5" y="4" width="22" height="14.6" rx=".7" fill="#5796dc"/><path d="M5 18.600V12Q16 8 27 4.8V18.600Z" fill="#3f7cc8"/><path d="M14 4H18V4.500Q18 5 17.500 5H14.500Q14 5 14 4.500Z" fill="#2b2c31"/><path d="M1.500 19.500H30.500L29.8 21Q29.500 21.600 28.800 21.600H3.200Q2.500 21.600 2.200 21Z" fill="#a9abb0"/>', mini: '<path d="M5.500 5.500Q6 4 7.600 4H24.400Q26 4 26.500 5.500L28 10H4Z" fill="#d9dadc"/><path d="M13.500 5H18.500L17.800 6.200H14.200Z" fill="#45464b"/><rect x="2.500" y="8" width="27" height="11.500" rx="3.200" fill="#c4c6ca"/><path d="M8.300 12.600V14.800M12 12.600V14.800" stroke="#55565c" stroke-width="1.300" stroke-linecap="round"/><circle cx="24.600" cy="13.700" r=".9" fill="#55565c"/>' };
const icon = (k, s) => k == 'antigravity' ? `<i class="pn-a" style="--s:${s}" aria-hidden="true">A</i>` : `<img class="pn-app" style="--s:${s}" src="${root}media/${k}.webp" width="${s}" height="${s}" alt="">`;
const mark = m => `<span class="pn-mac">${sym(m == 'mini' ? 'mini' : 'laptop', 15)}${m}</span>`;
const pc = v => Math.round(v * 100) + '%';

/* ---- lines */
export const curve = p => { // a smooth line that never goes over its points
  const m = p.length, d = [], t = []; for (let i = 0; i < m - 1; i++) d.push((p[i + 1][1] - p[i][1]) / (p[i + 1][0] - p[i][0] || 1)); for (let i = 0; i < m; i++) t.push(i == 0 ? d[0] : i == m - 1 ? d[m - 2] : d[i - 1] * d[i] <= 0 ? 0 : 2 * d[i - 1] * d[i] / (d[i - 1] + d[i]));
  let s = `M${n(p[0][0])} ${n(p[0][1])}`; for (let i = 0; i < m - 1; i++) { const h = (p[i + 1][0] - p[i][0]) / 3; s += `C${n(p[i][0] + h)} ${n(p[i][1] + t[i] * h)} ${n(p[i + 1][0] - h)} ${n(p[i + 1][1] - t[i + 1] * h)} ${n(p[i + 1][0])} ${n(p[i + 1][1])}`; } return s; };
/* The limit's own line, in an opened account: 0 to 100%, from its start to its reset. PLOT in the svg's points. */
export const PLOT = { x: 40, w: 230, y: 9, h: 71.5 };
export const limitLine = (a, key, isLeft) => {
  const f = forecast(a, key), { x, w, y, h } = PLOT, X = v => x + w * v, Y = v => y + h * (isLeft ? v : 1 - v), p = f.shape.map((s, i) => [X(f.x * i / (f.shape.length - 1)), Y(s * f.used)]), end = p.at(-1), d = curve(p), to = [X(f.fx), Y(f.fy)], even = Y(f.x), zero = Y(isLeft ? 1 : 0);
  return `<svg class="pn-line" viewBox="0 0 270 102" style="--c:var(--pn-${a.c})" aria-hidden="true">
<path class="pn-rule" d="M${x} ${y}H${x + w}M${x} ${y + h / 2}H${x + w}"/><path class="pn-base" d="M${x} ${y + h}H${x + w}"/>
<text x="31" y="${y + 4}">100%</text><text x="31" y="${y + h / 2 + 4}">50%</text><text x="31" y="${y + h + 4}">0%</text><text class="l" x="${x}" y="99">${key == 'week' ? day(f.begin) : clock(f.begin)}</text><text x="${x + w}" y="99">${key == 'week' ? day(f.reset) : clock(f.reset)}</text>
<path class="pn-under" d="${d}V${y + h}H${x}Z"/><path class="pn-even" d="M${n(end[0] - 4.5)} ${n(even)}h9"/>
<g class="pn-next" data-from="${n(end[0])} ${n(end[1])}" data-to="${n(to[0])} ${n(to[1])}">${f.situation == 'early' ? `<path class="pn-out" d="M${n(to[0])} ${y}V${y + h}"/>` : f.unused >= 12 ? `<path class="pn-gap" d="M${x + w - 5.5} ${n(to[1])}h5V${isLeft ? y + h - .5 : y + .5}h-5"/>` : ''}<path class="pn-dots" d="M${n(end[0])} ${n(end[1])}L${n(to[0])} ${n(to[1])}"/><circle class="pn-ring" cx="${n(to[0])}" cy="${n(to[1])}" r="3.500"/></g>
<path class="pn-went" d="${d}"/><circle class="pn-now" cx="${n(end[0])}" cy="${n(end[1])}" r="4.500"/></svg>`;
};

/* ---- one plot for all weekly limits: seven days up to now, percentages on one scale, never added up. Dashed = the period before the reset; the two are not joined. */
export const STACK = { x: 44, w: 288, y: 6, h: 68 };
const at = (shape, p) => { const i = clamp(p) * (shape.length - 1), j = Math.min(shape.length - 2, Math.floor(i)); return shape[j] + (shape[j + 1] - shape[j]) * (i - j); };
export const weekStack = isLeft => {
  const { x, w, y, h } = STACK, some = ACCOUNTS.filter(a => a.week).sort((a, b) => b.week.used - a.week.used), Y = v => y + h * (isLeft ? v : 1 - v), v = a => isLeft ? 1 - a.week.used : a.week.used; let now = '';
  for (const a of some) {
    const done = 1 - a.week.left / LENGTH.week, c = `style="--c:var(--pn-${a.c})"`; // how far into its own week it is: every week starts at the left and resets at the right
    const run = a.week.shape.map((q, i) => [x + w * done * i / (a.week.shape.length - 1), Y(q * a.week.used)]);
    now += `<g ${c} class="pn-run" data-for="${a.id}"><path class="pn-went thin" d="${curve(run)}"/><circle class="pn-full" cx="${n(run.at(-1)[0])}" cy="${n(run.at(-1)[1])}" r="3.600"/></g>`;
  }
  return `<p class="pn-lined">${say_('Lined up by reset')}</p><p class="pn-key grid">${some.map(a => `<span><i style="--c:var(--pn-${a.c})"></i>${say_(a.name)} <em>${pc(v(a))}</em></span>`).join('')}</p>
<svg class="pn-stack" viewBox="0 0 348 82" aria-hidden="true"><path class="pn-rule" d="M${x} ${y}H${x + w}M${x} ${y + h / 2}H${x + w}"/><path class="pn-rule" d="M${x} ${y + h}H${x + w}"/><text x="38" y="${y + 4}">100%</text><text x="38" y="${y + h / 2 + 4}">50%</text><text x="38" y="${y + h + 4}">0%</text><path class="pn-pace" d="M${x} ${Y(0)}L${x + w} ${Y(1)}"/>${now}</svg>
<p class="pn-axis"><span>${say_('Week starts')}</span><span>${say_('Resets')}</span></p><p class="pn-pages" aria-hidden="true"><i></i><i class="on"></i><i></i><i></i><i></i><i></i></p>`;
};

/* ---- the graph above the list */
const nice = v => { const k = 10 ** Math.floor(Math.log10(v)); return [1, 1.2, 1.6, 2, 3, 4, 6, 8, 10].find(q => q * k >= v * 1.02) * k; };
export const TITLES = { tokens: 'Tokens', cost: 'API price estimate', cpu: 'CPU' }, PERIODS = { today: 'Today', week: '7 days', month: '30 days' }, TYPES = { running: 'Running total', lines: 'Lines', bars: 'Side by side', stacked: 'Stacked days', rings: 'Rings', combined: 'Weekly lines' }, SPLITS = { total: 'Total', provider: 'Provider', account: 'Account', project: 'Project', mac: 'Mac' };
const isLimit = k => k == 'week' || k == 'hours', column = (key, isLeft) => say_(`${key == 'hours' ? '5-hour' : 'Week'} ${isLeft ? 'left' : 'used'}`), plotted = (r, i) => r.v.slice(0, i + 1).reduce((a, b) => a + b, 0);
export const graph = (g, isLeft) => {
  const total = g.kind == 'tokens' || g.kind == 'cost', say = v => g.kind == 'cost' ? '$' + Math.round(v) : v >= 1000 ? n(v / 1000) + 'B' : Math.round(v) + 'M'; let body = '', end = '';
  if (g.kind == 'cpu') body = `<div class="pn-rows cpu">${MACS.map((m, i) => `<p><span>${m.name}</span><i class="pn-bar six" style="--v:${[71, 24, 12][i]}%;--c:var(--pn-blue)"></i><b>${[71, 24, 12][i]}%</b></p>`).join('')}</div>`;
  else if (isLimit(g.kind)) {
    const some = ACCOUNTS.filter(a => a[g.kind]).sort((a, b) => (b[g.kind].used - a[g.kind].used) * (isLeft ? -1 : 1)), v = a => isLeft ? 1 - a[g.kind].used : a[g.kind].used;
    body = g.type == 'combined' && g.kind == 'week' ? weekStack(isLeft) : g.type == 'rings' ? `<div class="pn-rings">${some.map(a => `<p style="--c:var(--pn-${a.c})"><svg viewBox="0 0 50 50" aria-hidden="true"><circle cx="25" cy="25" r="23" class="t"/><circle cx="25" cy="25" r="23" class="v" pathLength="100" stroke-dasharray="${n(v(a) * 100)} 200" transform="rotate(-90 25 25)"/></svg><span class="in">${icon(a.app, 12)}<b>${pc(v(a))}</b></span><span>${say_(a.name)}</span></p>`).join('')}</div>`
      : `<div class="pn-rows">${some.map(a => `<p>${icon(a.app, 12)}<span>${say_(a.name)}</span><i class="pn-bar six" style="--v:${n(v(a) * 100)}%;--c:var(--pn-${a.c})"></i><b>${pc(v(a))}</b></p>`).join('')}</div>`;
  } else {
    const t = tokens(g), run = g.type == 'running', stack = g.type == 'stacked', most = Math.max(...run ? t.rows.map(r => r.sum) : stack ? t.rows[0].v.map((_, i) => t.rows.reduce((s, r) => s + r.v[i], 0)) : t.rows.flatMap(r => r.v)), top = nice(most), x0 = run || g.type == 'lines' ? 55 : 40, W = 332 - x0, slot = W / t.count, y0 = 62.500, b = 116, Y = v => b - (b - y0) * v / top, last = t.count - 1; let s = '';
    end = `<b>${say(t.sum)}</b>`; s += `<path class="pn-rule" d="M${x0} ${y0}H332M${x0} ${(y0 + b) / 2}H332"/><path class="pn-base" d="M${x0} ${b}H332"/>` + [top, top / 2, 0].map((v, i) => `<text class="l" x="16" y="${[y0, (y0 + b) / 2, b][i] + 4}">${v ? g.kind == 'cost' || v % 1 == 0 ? say(v) : n(v) + 'M' : g.kind == 'cost' ? '$0' : 0}</text>`).join('') + t.labels.map(([w, at]) => `<text class="m" x="${n(clamp(x0 + slot * at, 0, 316))}" y="134.500">${w}</text>`).join('');
    if (run || g.type == 'lines') for (const r of [...t.rows].reverse()) {
      const p = run ? [[x0, b], ...r.v.map((_, i) => [x0 + slot * (i + 1), Y(plotted(r, i))])] : r.v.map((v, i) => [x0 + slot * (i + .5), Y(v)]), k = p.length - 1, d = curve(p), cut = p[k - 1][0], id = `pn-${r.c}-${g.type}`, z = p[k];
      s += `<g style="--c:var(--pn-${r.c})">${run ? '' : `<path class="pn-under" d="${d}V${b}H${n(p[0][0])}Z"/>`}<clipPath id="${id}"><rect x="0" y="0" width="${n(cut)}" height="140"/></clipPath><clipPath id="${id}-b"><rect x="${n(cut)}" y="0" width="60" height="140"/></clipPath><path class="pn-went thin" d="${d}" clip-path="url(#${id})"/><path class="pn-went thin next" d="${d}" clip-path="url(#${id}-b)"/><circle class="${run ? 'pn-full' : 'pn-ring'}" cx="${n(z[0])}" cy="${n(z[1])}" r="${run ? 4 : 3.500}"/></g>`;
    } else for (let i = 0; i < t.count; i++) { let up = b; const each = Math.min(11, (slot - 3) / t.rows.length - 1.4), wide = Math.min(34, slot - 3);
      t.rows.forEach((r, j) => { const h = b - Y(r.v[i]); if (h < .3) return; const w = stack ? wide : each, x = stack ? x0 + slot * (i + .5) - wide / 2 : x0 + slot * (i + .5) - (t.rows.length * (each + 1.6) - 1.6) / 2 + j * (each + 1.6); if (stack) up -= h; s += `<rect class="pn-col${i == last ? ' next' : ''}" style="--c:var(--pn-${r.c});--i:${i}" x="${n(x)}" y="${n(stack ? up : b - h)}" width="${n(w)}" height="${n(Math.max(.6, h - (stack ? .8 : 0)))}" rx="1.800"/>`; }); }
    body = `<svg class="pn-plot" viewBox="0 0 348 144" aria-hidden="true">${s}</svg><p class="pn-key">${t.rows.map(r => `<span><i style="--c:var(--pn-${r.c})"></i>${r.name} <em>${say(r.sum)}</em></span>`).join('')}</p>`;
  }
  const title = isLimit(g.kind) ? column(g.kind, isLeft) : say_(TITLES[g.kind]) + (total ? ' · ' + say_(PERIODS[g.period]) : '');
  return `<div class="pn-graph ${total ? 'tall' : ''}"><p class="pn-top"><button type="button" class="pn-title" data-menu="graph" aria-haspopup="menu" aria-expanded="false"><span class="sr">${say_('Graph options')}, </span>${title}${sym('updown', 11)}</button><span class="pn-plus">${sym('plus', 13)}</span><span class="pn-end">${total ? sym('save', 15) + sym('down', 10) + sym('replay', 15) : ''}${end}</span></p>${body}</div>`;
};

/* ---- the lists */
const chevron = open => `<span class="pn-go">${sym(open ? 'down' : 'right', 13)}</span>`;
const card = (a, s) => { const f = forecast(a, s.limit); return `<div class="pn-card"><p class="pn-answer">${f.words}</p><button type="button" class="pn-replay" aria-label="${say_('Replay')}">${sym('replay', 15)}</button>${limitLine(a, s.limit, s.left)}<p class="pn-mail">${a.mail}</p><p class="pn-do"><a href="#ask">${say_('Open in Terminal')}</a>${sym('dots', 15)}</p></div>`; };
export const account = (a, s) => {
  const f = forecast(a, s.limit), open = s.open == a.id, name = `<b class="pn-name">${say_(a.name)}</b>`;
  if (!f) return `<li class="pn-row bare" data-id="${a.id}">${icon(a.app, 22)}${name}<span class="pn-second">${a.macs.map(mark).join('')}<span class="pn-link">${say_('View limit in {app}', { app: a.name })}${sym('out', 10)}</span></span>${chevron()}</li>`;
  const v = s.left ? 1 - f.used : f.used, t = s.left ? 1 - f.x : f.x;
  return `<li class="pn-row${open ? ' open' : ''}" data-id="${a.id}" style="--c:var(--pn-${a.c})"><button type="button" class="pn-press" aria-expanded="${open}"><span class="sr">${NAMES[a.app]}, </span>${icon(a.app, 22)}${name}<span class="pn-fig">${pc(v)}</span><i class="pn-bar" style="--v:${n(v * 100)}%;--t:${n(t * 100)}%"><u></u></i><span class="pn-second">${a.plan}${a.macs.map(mark).join('')}<span class="pn-reset">${sym('reset', 10)}<span class="sr">${say_('Resets')} </span>${when(f.reset)}</span></span>${chevron(open)}</button>${open ? card(a, s) : ''}</li>`;
};
export const mac = (m, s) => {
  const open = s.mac == m.id, agents = m.agents.map(([k, w, t]) => `<p class="pn-in">${icon(k, 18)}<span>${say_(w)}</span><em class="end">${say_(t)}</em></p>`).join('');
  const who = m.who.map(id => { const a = ACCOUNTS.find(q => q.id == id), l = a[s.limit]; if (!l) return `<p class="pn-in">${icon(a.app, 18)}<span>${say_(a.name)}</span><span class="pn-link">${say_('View limit in {app}', { app: a.name })}${sym('out', 10)}</span></p>`;
    const key = m.id + ' ' + a.id, on = s.under == key; // the same account, opened under one of its Macs
    return `<div class="pn-under-mac${on ? ' open' : ''}" style="--c:var(--pn-${a.c})"><button type="button" class="pn-in pn-who" data-who="${key}" aria-expanded="${on}"><span class="sr">${NAMES[a.app]}, </span>${icon(a.app, 18)}<span>${say_(a.name)}</span><em>${a.plan}</em><b>${pc(s.left ? 1 - l.used : l.used)}</b>${on ? sym('down', 12) : ''}</button>${on ? card(a, s) : ''}</div>`; }).join('');
  return `<li class="pn-host${open ? ' open' : ''}" data-id="${m.id}"><button type="button" class="pn-press" aria-expanded="${open}"><svg class="pn-photo" viewBox="0 0 32 24" aria-hidden="true">${MAC[m.name == 'mini' ? 'mini' : 'laptop']}</svg><b class="pn-name">${m.name}</b>${m.here ? '<em class="pn-here">' + say_('This Mac') + '</em>' : ''}${m.why ? `<em class="pn-why">${say_(m.why)}</em>` : ''}<span class="pn-load">${say_(m.load == 1 ? 'Ready' : 'Limited')}${sym(m.load == 1 ? 'room' : 'tight', 13)}</span>${m.agents.length && !open ? `<span class="pn-work">${say_('Agents')}${m.agents.slice(0, 2).map(([k, w]) => `<span>${icon(k, 12)}${say_(w)}</span>`).join('')}${m.agents.length > 2 ? '+' + (m.agents.length - 2) : ''}</span>` : ''}${chevron(open)}</button>${open && agents ? `<p class="pn-sub">${say_('Agents')}</p>${agents}<p class="pn-sub">${say_('Providers')}</p>` : ''}${who}${open ? '<p class="pn-do" aria-hidden="true"><span>' + say_('Show Mac') + '</span>' + sym('dots', 15) + '</p>' : ''}</li>`;
};
export const WEEKS = { kind: 'week', type: 'combined', period: 'week', by: 'provider' };
export const FIRST = { view: 'account', open: null, mac: null, limit: 'week', left: false, graph: { ...WEEKS } };
const AGENTS = () => MACS.flatMap(m => m.agents.map(([k, w, t]) => ({ k, w, t, mac: m.name }))), quietOf = a => a.t.startsWith('Quiet');
const agents = () => { const all = AGENTS(), q = all.filter(quietOf).length, shown = [...all.filter(quietOf), ...all.filter(a => !quietOf(a))].slice(0, 3);
  return `<p class="pn-cap"><span>${say_('Agents')}</span><span>${say_('{n} working · {q} quiet', { n: all.length - q, q })}</span></p><ul class="pn-agents">${shown.map(a => `<li>${icon(a.k, 18)}<span>${say_(a.w)}</span><em>${a.mac} · ${say_(a.t)}</em></li>`).join('')}</ul><a class="pn-all" href="#ask">${say_('Show all {n} agents', { n: all.length })}</a>`; };
const macsShort = () => `<p class="pn-cap"><span>${say_('Macs')}</span><span>${say_('Ready for agents')}</span></p><ul class="pn-macs">${MACS.map(m => `<li><svg class="pn-photo" viewBox="0 0 32 24" aria-hidden="true">${MAC[m.name == 'mini' ? 'mini' : 'laptop']}</svg><span><b>${m.name}</b>${m.here ? ` <em>${say_('This Mac')}</em>` : ''}${m.why ? `<small>${say_(m.why)}</small>` : ''}</span><span class="pn-load">${say_(m.load == 1 ? 'Ready' : 'Limited')}${sym(m.load == 1 ? 'room' : 'tight', 13)}</span></li>`).join('')}</ul>`;
export const panel = s => `<div class="pn-head pn-first"><div class="pn-seg" role="group" aria-label="${say_('Show by')}" data-view="${s.view}"><button type="button" data-view="account" aria-pressed="${s.view == 'account'}">${say_('By account')}</button><button type="button" data-view="mac" aria-pressed="${s.view == 'mac'}">${say_('By Mac')}</button></div><button type="button" class="pn-title" data-menu="column" aria-haspopup="menu" aria-expanded="false">${column(s.limit, s.left)}${sym('updown', 11)}</button></div>
${s.graph ? graph(s.graph, s.left) : ''}${s.view == 'mac' ? `<p class="pn-cap"><span>${say_('Macs')}</span><span>${say_('Ready for agents')}</span></p>` : ''}<ul class="pn-list ${s.view}">${s.view == 'account' ? ACCOUNTS.map(a => account(a, s)).join('') : MACS.map(m => mac(m, s)).join('')}</ul>
${s.view == 'account' ? `<div class="pn-more">${agents()}${macsShort()}</div>` : ''}<a class="pn-today" href="#record"><b>${say_('18 chats today · 4 working')}</b>${sym('right', 13)}</a>
<div class="pn-foot">${s.graph ? '' : `<button type="button" class="pn-add">${sym('graph', 15)}${say_('Add graph')}</button>`}<p><a class="pn-open" href="#usage">${say_('Open window')}</a><span><button type="button" class="pn-fresh" aria-label="${say_('Refresh usage')}">${sym('reset', 15)}</button>${sym('gear', 16)}${sym('dots', 15)}</span><button type="button" class="pn-quit">${say_('Quit')}</button></p></div>`;
/* The menus: [title, ticked, change] or null for a line, 'Heading' for a heading, or [title, [items]] for a menu one step deeper. */
const told = items => items.map(i => !i ? i : typeof i == 'string' ? say_(i) : [say_(i[0]), Array.isArray(i[1]) ? told(i[1]) : i[1], ...i.slice(2)]);
export const menu = (which, s) => told(choices(which, s));
const choices = (which, s) => {
  if (which == 'column') return [['Used', !s.left, { left: false }], ['Left', s.left, { left: true }], null, ['Week limit', s.limit == 'week', { limit: 'week' }], ['5-hour limit', s.limit == 'hours', { limit: 'hours' }]];
  const g = s.graph, set = o => ({ graph: { ...g, ...o } }), limits = isLimit(g.kind), total = g.kind == 'tokens' || g.kind == 'cost', to = kind => set({ kind, type: kind == 'week' ? 'combined' : isLimit(kind) ? g.type == 'rings' ? 'rings' : 'bars' : isLimit(g.kind) || g.kind == 'cpu' ? 'running' : g.type });
  return [['Week limit', g.kind == 'week', to('week')], ['5-hour limit', g.kind == 'hours', to('hours')], ['Tokens', g.kind == 'tokens', to('tokens')], ['API price estimate', g.kind == 'cost', to('cost')], ['CPU', g.kind == 'cpu', to('cpu')],
    ...g.kind == 'cpu' ? [] : [['Graph type', (limits ? g.kind == 'week' ? ['combined', 'bars', 'rings'] : ['bars', 'rings'] : ['running', 'lines', 'bars', 'stacked']).map(t => [TYPES[t], g.type == t, set({ type: t })])]],
    ...total ? [null, ...Object.keys(PERIODS).map(p => [PERIODS[p], g.period == p, set({ period: p })]), null, 'Split by', ...Object.keys(SPLITS).map(b => [SPLITS[b], g.by == b, set({ by: b })])] : [], null, ['Remove', false, { graph: null }]];
};
export const GRAPH = WEEKS; // Add graph brings the weekly lines back
