/* One made-up person's year. Every block, graph and figure on the page is added up from these chats, so the numbers agree.
 The last week is the week of the app's own usage page: 98 chats, 225M tokens. Projects, chats and results are invented. */
import { chance } from './mah.js';
const r = chance(41), DAYS = 362, START = Date.UTC(2026, 0, 1);
const projects = [
  { name: 'Weather', c: 'weather', t: ['Rebuild the main window', 'Show rain for the next hour', 'Make the map load faster', 'Fix the wind arrows', 'Add the week view', 'Draw the forecast page again'] },
  { name: 'Recipes', c: 'recipes', t: ['Make long lists scroll smoothly', 'Add a recipe from a photo', 'Sort the shopping list by shop', 'Fix the colour match on imported photos', 'Halve a recipe', 'Search by ingredient'] },
  { name: 'Website', c: 'website', t: ['Rewrite the front page in plainer words', 'Try the new header on small screens', 'Make the pictures smaller', 'Check every link', 'Write the first post', 'Fix the dark colours'] },
  { name: 'Renders', c: 'renders', t: ['Render the short films', 'Make the renders start by themselves', 'Look for slow tests', 'Speed up the export', 'Name the files by date', 'Add the captions'] }
];
const agents = ['claude', 'codex', 'antigravity'], names = { claude: 'Claude', codex: 'Codex', antigravity: 'Antigravity' };
const MODEL = 265, FOUND = 103;
const CHATS = [21, 14, 13, 2, 19, 11, 18], TOKENS = [57, 30.8, 28, 2.2, 49, 21.8, 36.2], DATES = ['22 Dec', '23 Dec', '24 Dec', '25 Dec', '26 Dec', '27 Dec', '28 Dec'];
const days = [];
for (let d = 0; d < DAYS; d++) {
  const date = new Date(START + d * 864e5), w = date.getUTCDay(), rest = w == 0 || w == 6;
  const hill = (at, wide) => Math.exp(-(((d - at) / wide) ** 2)), swell = 1 + 2.4 * hill(62, 19) + 3.4 * hill(148, 26) + 5.4 * hill(286, 34) + 3 * hill(338, 15) + d / 260 - 1.6 * hill(205, 16), away = d > 221 && d < 230;
  const WEEK = d - 355, count = WEEK >= 0 ? CHATS[WEEK] : away ? 0 : Math.max(0, Math.round(swell * (rest ? .45 : 1.15) + r() * 2.6 - .7)), chats = [];
  const lead = Math.floor(d / 17 + r() * 1.6);
  for (let i = 0; i < count; i++) {
    const p = projects[(r() < .55 ? lead : Math.floor(r() * 4)) % 4], a = r() < .62 ? 'claude' : r() < .8 ? 'codex' : 'antigravity', after = d >= MODEL;
    const tokens = Math.max(.3, (1.2 + Math.pow(r(), 2.3) * 24) * (after ? .62 : 1)), q = r(), bad = after ? .3 : 1;
    const result = q < .07 * bad ? 'Stopped by error' : q < .12 * bad ? 'Waiting for you' : q < .2 ? 'Allowance all used' : q < .62 ? 'Reported done' : 'Finished';
    const g = r(), mark = after ? (g < .74 ? 0 : g < .91 ? 1 : 2) : (g < .52 ? 0 : g < .84 ? 1 : 2);
    chats.push({ d, p, a, mark, title: p.t[Math.floor(r() * p.t.length)], tokens, result });
  }
  if (WEEK >= 0) { const k = TOKENS[WEEK] / chats.reduce((s, c) => s + c.tokens, 0); for (const c of chats) c.tokens *= k; }
  days.push({ d, date, chats });
}
const match = (d, title, p) => { const c = { d, p: projects[p], a: 'claude', mark: 0, title, tokens: 12, result: 'Finished', match: true }; days[d].chats.splice(1, 0, c); return c; };
match(83, 'Sign the files faster', 3); match(93, 'Sign the build at night', 3); // what a search for the signing certificate finds (section 3)
const found = match(FOUND, 'Fix the signing', 3); match(118, 'Build without signing', 1); found.found = true;
const H = c => 9 + Math.sqrt(c.tokens) * 7.2;
const all = []; for (const y of days) { let at = 0; for (const c of y.chats) { c.h = H(c); c.at = at; at += c.h + 3; c.lit = 1; all.push(c); } y.h = at; }
const sum = (a, b) => { const l = all.filter(c => c.d >= a && c.d < b); return { chats: l.length, each: l.reduce((s, c) => s + c.tokens, 0) / l.length, errors: l.filter(c => c.result == 'Stopped by error').length, good: l.filter(c => c.mark == 0).length, fixing: l.filter(c => c.mark == 1).length, wasted: l.filter(c => c.mark == 2).length }; };
// Chats that went in circles: finished, but far more was tried than the job needed. One in three of those that were wasted.
{ let i = 0; for (const c of all) if (c.mark == 2 && !c.match && /Finished|Reported/.test(c.result) && i++ % 3 == 0) c.result = 'Going in circles'; const c = all.filter(c => c.title == 'Make long lists scroll smoothly' && c.mark == 2 && c.a == 'claude').at(-1); if (c) c.result = 'Going in circles'; }
const stops = ['Going in circles', 'Stopped by error', 'Allowance all used', 'Waiting for you'].map(k => [k, all.filter(c => c.result == k).length]);
const M = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'], W = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const first = M.map((_, i) => (Date.UTC(2026, i, 1) - START) / 864e5);
// By week, for the first picture: 52 columns, in each the number of chats of every project.
const weeks = Array.from({ length: 52 }, (_, w) => { const l = all.filter(c => Math.min(51, Math.floor(c.d / 7)) == w); return { w, chats: l.length, tokens: l.reduce((s, c) => s + c.tokens, 0), by: projects.map(p => l.filter(c => c.p == p).length) }; });
const year = { weeks, week: { chats: CHATS, tokens: TOKENS, dates: DATES },  DAYS, MODEL, FOUND, days, all, found, names, projects, first, months: M, before: sum(MODEL - 30, MODEL), after: sum(MODEL, MODEL + 30), stops,
  tokens: all.reduce((s, c) => s + c.tokens, 0), month: d => days[d].date.getUTCMonth(), say: d => { const t = days[d].date; return `${W[t.getUTCDay()]} ${t.getUTCDate()} ${M[t.getUTCMonth()].slice(0, 3)}`; } };
export default year;
