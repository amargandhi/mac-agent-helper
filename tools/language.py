#!/usr/bin/env python3
"""The languages of the app. One language is one file in Sources/AppUI/Languages; en-GB is the one the others are measured against.
  language.py complete           the languages that have every text, one on each line; only these go into the app
  language.py check [code ...]   what is missing, left over or has other values than the English
  language.py take code file     puts {key: text or {plural: text}} from a JSON file into that language; a text with other values is refused
  language.py pretend code file  writes a language that is only for looking: English made 60% longer, or read from right to left for ar, he, fa and ur
  language.py draw app folder code|file ...   draws every page of a built app in these languages, light and dark, from made-up data. Your app is not touched
  language.py missing code       the texts a language has not got yet, as JSON with the English, the note and the plural forms it needs
"""
import json, os, re, sys
HOME = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'Sources/AppUI/Languages')
BASE = 'en-GB'
MARK = re.compile(r'%(?:(\d+)\$)?(@|lld)|%(.)?')
# Which plural forms a language has (CLDR). One that is not here has only "other", or give it its line.
FORMS = {'one other': 'en de nl sv da nb fi et hu tr el bg ca eu hi bn ta te ur fa he it es pt fr'.split(), 'one few many other': 'pl ru uk be'.split(), 'one few other': 'cs sk hr sr bs ro lt'.split(), 'zero one other': ['lv'], 'one two few other': ['sl'], 'zero one two few many other': ['ar'], 'one two few many other': ['ga', 'mt']}

def forms(code):
    return next((k.split() for k, v in FORMS.items() if code.split('-')[0] in v), ['other'])

def path(code, home=HOME): return os.path.join(home, code + '.xcstrings')

def load(code, home=HOME):
    p = path(code, home)
    return json.load(open(p))['strings'] if os.path.exists(p) else {}

def texts(entry, code):
    """{'': text} or {'one': text, ...}"""
    x = entry.get('localizations', {}).get(code, {})
    if 'stringUnit' in x: return {'': x['stringUnit']['value']}
    return {c: u['stringUnit']['value'] for c, u in x.get('variations', {}).get('plural', {}).items()}

def marks(s, values=True):
    """The values in a text, sorted. None: a mark that cannot be filled in."""
    out = []
    for n, kind, other in MARK.findall(s):
        if kind and n: out.append((int(n), kind))
        elif kind or other != '%': return None
    return sorted(set(out))

def wrong(key, mine, english, code):
    if not mine or any(not v.strip() for v in mine.values()): return 'missing'
    want = marks(next(reversed(english.values())))
    if want or len(english) > 1:                                 # without values a % is only a %
        for c, v in mine.items():
            if marks(v) != want and not (c == 'one' and marks(v) is not None and sorted(marks(v) + [(1, 'lld')]) == want): return   # one may be said without its figure f'other values than the English ({c or "text"}): {v}'
    if len(english) > 1 or '' not in english:
        need = [c for c in forms(code) if c not in mine]
        if '' in mine or need: return 'plural forms missing: ' + ' '.join(need)
    elif '' not in mine: return 'has plural forms and the English has none'

def problems(code, home=HOME):
    e, m = load(BASE), load(code, home); out = {}
    for k, x in e.items():
        p = wrong(k, texts(m.get(k, {}), code), texts(x, BASE), code)
        if p: out[k] = p
    out.update({k: 'left over, the English has no such text' for k in m if k not in e})
    return out

def codes(home=HOME): return sorted(f[:-len('.xcstrings')] for f in os.listdir(home) if f.endswith('.xcstrings'))

def save(code, strings, home=HOME):
    with open(path(code, home), 'w') as f:
        json.dump({'sourceLanguage': BASE, 'version': '1.0', 'strings': dict(sorted(strings.items()))}, f, ensure_ascii=False, indent=1); f.write('\n')

def entry(v, code, note=None):
    unit = lambda s: {'stringUnit': {'state': 'translated', 'value': s}}
    x = {'comment': note} if note else {}
    x['localizations'] = {code: unit(v) if isinstance(v, str) else {'variations': {'plural': {c: unit(s) for c, s in v.items()}}}}
    return x

def take(code, words, home=HOME):
    e, m, refused = load(BASE), load(code, home), {}
    for k, v in words.items():
        if k not in e: refused[k] = 'no such key'; continue
        if isinstance(v, dict) and '' not in texts(e[k], BASE): v = {c: s for c, s in v.items() if c in forms(code)}
        if isinstance(v, str) and '' not in texts(e[k], BASE) and forms(code) == ['other']: v = {'other': v}
        p = wrong(k, {'': v} if isinstance(v, str) else v, texts(e[k], BASE), code)
        if p: refused[k] = p
        else: m[k] = entry(v, code, e[k].get('comment') if code == BASE else None)
    save(code, m, home); return refused

def pretend(code, out):
    """Every text and every value stays, so a page can be looked at in a language nobody has written yet."""
    rtl, e = code.split('-')[0] in ('ar', 'he', 'fa', 'ur'), load(BASE)
    def longer(t):
        if rtl: return '\u200f' + re.sub(r'[A-Za-z]', lambda m: 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي'[(ord(m[0].lower()) - 97) % 28], re.sub(r'%\d+\$(?:@|lld)|%%', lambda m: '\0' + m[0].replace('lld', '#').replace('@', '&') + '\0', t)).replace('#', 'lld').replace('&', '@').replace('\0', '')
        words, more = t.split(' '), ''
        while len(more) < 0.6 * len(t): more += (' ' if more else '') + 'überlanges'[:max(3, int(0.6 * len(t)) - len(more))]
        return t + ' ' + more
    strings = {}
    for k, x in e.items():
        v = texts(x, BASE); strings[k] = entry(longer(v['']) if '' in v else {c: longer(v['other']) for c in forms(code)}, code)
    json.dump({'sourceLanguage': BASE, 'version': '1.0', 'strings': strings}, open(out, 'w'), ensure_ascii=False)

def draw(app, folder, wanted):
    import shutil, subprocess, tempfile
    with tempfile.TemporaryDirectory() as t:
        mine = os.path.join(t, 'Look.app'); shutil.copytree(app, mine, symlinks=True); home = os.path.join(t, 'home'); os.mkdir(home)
        for w in wanted:
            code, res = os.path.basename(w).removesuffix('.xcstrings'), os.path.join(mine, 'Contents/Resources')
            if w.endswith('.xcstrings'): subprocess.run(['xcrun', 'xcstringstool', 'compile', w, '-o', res], check=True)
        subprocess.run(['plutil', '-replace', 'CFBundleLocalizations', '-json', json.dumps(sorted(d[:-6] for d in os.listdir(res) if d.endswith('.lproj'))), os.path.join(mine, 'Contents/Info.plist')], check=True)
        subprocess.run(['plutil', '-replace', 'CFBundleIdentifier', '-string', 'look.agenthelper', os.path.join(mine, 'Contents/Info.plist')], check=True)
        subprocess.run(['codesign', '-f', '-s', '-', mine], check=True, capture_output=True)
        for w in wanted:
            code = os.path.basename(w).removesuffix('.xcstrings'); out = os.path.join(os.path.abspath(folder), code); os.makedirs(out, exist_ok=True)
            subprocess.run([os.path.join(mine, 'Contents/MacOS/AgentHelperApp'), '--render', out, *os.environ.get('DRAW', '').split(), '-AppleLanguages', f'({code})', '-AppleLocale', code.replace('-', '_')], check=True, env={**os.environ, 'AGENTHELPER_HOME': home})
            print(code, len(os.listdir(out)), 'pictures in', out)

if __name__ == '__main__':
    a = sys.argv[1:]
    if a[:1] == ['complete']: print('\n'.join(c for c in codes() if not problems(c)))
    elif a[:1] == ['check']:
        bad = 0
        for c in a[1:] or codes():
            p = problems(c); bad += len(p); print(f'{c}: ' + ('complete' if not p else f'{len(p)} to mend'))
            for k, v in list(p.items())[:20]: print(f'  {k}: {v}')
        sys.exit(1 if bad else 0)
    elif a[:1] == ['take'] and len(a) == 3:
        r = take(a[1], json.load(open(a[2]))); print(json.dumps(r, ensure_ascii=False, indent=1)); sys.exit(1 if r else 0)
    elif a[:1] == ['missing'] and len(a) == 2:
        e = load(BASE); print(json.dumps({k: {'english': texts(e[k], BASE), 'note': e[k].get('comment', ''), 'forms': forms(a[1]) if '' not in texts(e[k], BASE) else None} for k, v in problems(a[1]).items() if k in e}, ensure_ascii=False, indent=1))
    elif a[:1] == ['pretend'] and len(a) == 3: pretend(a[1], a[2])
    elif a[:1] == ['draw'] and len(a) >= 4: draw(a[1], a[2], a[3:])
    else: print(__doc__.strip()); sys.exit(2)
