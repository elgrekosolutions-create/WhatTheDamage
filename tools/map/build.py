"""Rebuild design/module-map.html from the code: run from the repo root, `python tools/map/build.py`.
Module = a Lua file in WhatTheDamage.toc; dependency = an `ns.X` use where X is defined in another file."""
import re, json, collections
BASE = 'WhatTheDamage/'
toc = [l.strip().replace(chr(92), '/') for l in open(BASE + 'WhatTheDamage.toc')
       if l.strip() and not l.startswith('#') and not l.strip().startswith('Libs')]
src = {f: open(BASE + f, encoding='utf-8').read() for f in toc}
defs = {}
for f in toc:
    for m in re.finditer(r'^\s*ns\.(\w+)\s*=', src[f], re.M):
        defs.setdefault(m.group(1), f)
def layer(f):
    if f in ('Core.lua', 'Build.lua', 'Config.lua') or f.startswith('Util/'): return 'Foundation'
    if f.startswith('Model/Providers'): return 'Providers'
    if f.startswith('Classes/'): return 'Classes'
    if f.startswith('Model/Exceptions'): return 'Model'
    for p in ('Data', 'Track', 'Model', 'Source', 'UI'):
        if f.startswith(p + '/'): return p
    return 'UI'
LIB_USES = {'Source/Share.lua': ['AceComm-3.0', 'LibSerialize', 'LibDeflate']}
mods = []
for f in toc:
    out = sorted({defs[m.group(1)] for m in re.finditer(r'ns\.(\w+)', src[f])
                  if m.group(1) in defs and defs[m.group(1)] != f})
    libs = set(LIB_USES.get(f, [])) | set(re.findall(r'LibStub\(\s*"([^"]+)"', src[f]))
    mods.append({'id': f, 'n': f.split('/')[-1].replace('.lua', ''), 'L': layer(f),
                 'loc': src[f].count('\n'), 'out': out, 'libs': sorted(libs)})
t = open('design/module-map.template.html', encoding='utf-8').read()
open('design/module-map.html', 'w', encoding='utf-8').write(t.replace('__MODS__', json.dumps(mods, separators=(',', ':'))))
print('wrote design/module-map.html:', len(mods), 'modules,', sum(len(m['out']) for m in mods), 'dependencies')
