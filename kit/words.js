/* The words the scripts write, in the language of the page. English stands in the scripts themselves; a translated page loads i18n/<language>.js first (made by tools/site/i18n.py from i18n/<language>.json, which Neon writes).
   t('About {n}% unused', { n }) gives the translated line, or the English one. `root` leads from a translated page (/ja/) back to the shared files. A word with a use in front ('short:May') is that word for that use only. */
const W = globalThis.siteWords || {};
export const lang = W.lang || 'en-GB', local = !!W.lang, root = W.root || '', cjk = /^(zh|ja)/.test(lang);
export const t = (s, v) => { let x = W.words?.[s]; if (x == null) { if (local) (W.missing ||= new Set()).add(s); x = s; } return v ? x.replace(/\{(\w+)\}/g, (m, k) => v[k] ?? m) : x; };

/* Dates: English as it has always stood here, other languages as the browser itself writes them. ms is a time in UTC. */
const WEEK = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'], YEAR = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'], made = {};
const as = (o, ms, zone = 'UTC') => (made[JSON.stringify(o) + zone] ||= new Intl.DateTimeFormat(lang, zone ? { timeZone: zone, ...o } : o)).format(ms);
export const weekday = ms => local ? as({ weekday: 'short' }, ms) : WEEK[new Date(ms).getUTCDay()];
export const dayMonth = ms => local ? as({ day: 'numeric', month: 'short' }, ms) : `${new Date(ms).getUTCDate()} ${YEAR[new Date(ms).getUTCMonth()].slice(0, 3)}`;
export const fullDay = ms => local ? as({ weekday: 'short', day: 'numeric', month: 'short' }, ms) : `${weekday(ms)} ${dayMonth(ms)}`;
export const monthName = i => local ? as({ month: 'long' }, Date.UTC(2026, i, 1)) : YEAR[i];
export const monthShort = i => local ? as({ month: 'short' }, Date.UTC(2026, i, 1)) : YEAR[i].slice(0, 3);
export const monthLetter = i => /^(zh|ja|ko)/.test(lang) ? String(i + 1) : monthName(i).slice(0, 1).toUpperCase();
export const here = (o, d) => as(o, d, '');
/* Sorting: as the language sorts. */
export const order = local ? new Intl.Collator(lang, { numeric: true }).compare : (a, b) => a < b ? -1 : a > b ? 1 : 0;
/* A number of things: 1,427 in English, 1427 in Spanish. */
export const count = v => v.toLocaleString(lang);
