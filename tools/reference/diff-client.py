"""Diff reference/forever/spells.tsv (Wowhead text, pulled 2026-11-03) against the live Forever client tables
(wago.tools DB2, product wowf). Usage: python tools/reference/diff-client.py <dir with Spell/SpellEffect/SpellMisc/
SpellDuration .csv> [out.md]
Renders the client's description templates ($s1, $d, $t1, $o1, $<id>s1 ...) with base points, then compares:
  wording  = text with every number masked differs (mechanics changed: Wrack, user 12-09)
  numbers  = same wording, different numbers (only for values that don't scale with level)
"""
import csv, re, sys, os, collections

src = sys.argv[1]
out = sys.argv[2] if len(sys.argv) > 2 else None
root = os.path.join(os.path.dirname(__file__), "..", "..")

def rows(name):
    with open(os.path.join(src, name + ".csv"), encoding="utf-8") as f:
        return list(csv.DictReader(f))

desc = {r["ID"]: r["Description_lang"] for r in rows("Spell")}
eff = collections.defaultdict(dict)
for r in rows("SpellEffect"):
    if r["DifficultyID"] in ("0", ""):
        eff[r["SpellID"]][int(r["EffectIndex"] or 0)] = r
dur_of = {r["ID"]: int(r["Duration"]) for r in rows("SpellDuration")}
misc = {}
for r in rows("SpellMisc"):
    if r["DifficultyID"] in ("0", ""):
        misc[r["SpellID"]] = r

# talents: one spell ID for every rank; the client's per-rank values are curves (TraitDefinitionEffectPoints ->
# CurvePoint, x = rank). Render talents at their max rank from them.
curve = collections.defaultdict(list)
if os.path.exists(os.path.join(src, "CurvePoint.csv")):
    for r in rows("CurvePoint"):
        curve[r["CurveID"]].append((float(r["Pos_0"]), float(r["Pos_1"])))
trait_spell = {r["ID"]: r["SpellID"] for r in rows("TraitDefinition")} if os.path.exists(os.path.join(src, "TraitDefinition.csv")) else {}
rankval = collections.defaultdict(dict)  # spell -> effect index -> value at max rank
for r in (rows("TraitDefinitionEffectPoints") if trait_spell else []):
    sp = trait_spell.get(r["TraitDefinitionID"])
    pts = curve.get(r["CurveID"])
    if sp and pts: rankval[sp][int(r["EffectIndex"])] = max(pts)[1]

def num(x):
    x = round(x, 1)
    return str(int(x)) if x == int(x) else str(x)

def base(sid, i):
    if (i - 1) in rankval.get(sid, {}): return abs(rankval[sid][i - 1])
    e = eff.get(sid, {}).get(i - 1)
    if not e: return None
    return abs(float(e["EffectBasePointsF"] or 0))

def scaled(sid, i):
    e = eff.get(sid, {}).get(i - 1)
    return bool(e) and float(e["EffectRealPointsPerLevel"] or 0) != 0

def duration(sid):
    m = misc.get(sid)
    d = m and dur_of.get(m["DurationIndex"])
    return d / 1000 if d and d > 0 else None

def period(sid, i):
    e = eff.get(sid, {}).get(i - 1)
    p = e and int(e["EffectAuraPeriod"] or 0)
    return p / 1000 if p else None

TOKEN = re.compile(r"\$(\d*)([a-zA-Z])(\d?)")

def render(sid, text, depth=0):
    def sub(m):
        ref, kind, i = m.group(1) or sid, m.group(2).lower(), int(m.group(3) or 1)
        if kind in ("s", "m", "w"):
            v = base(ref, i)
        elif kind == "d":
            v = duration(ref)
            return (num(v) + " sec") if v else "#"
        elif kind == "t":
            v = period(ref, i)
        elif kind == "o":
            b, p, d = base(ref, i), period(ref, i), duration(ref)
            v = b * d / p if b is not None and p and d else None
        else:
            return "#"
        return num(v) if v is not None else "#"
    tok = lambda t: TOKEN.sub(lambda m: sub(m), t)
    def expr(m):
        e = tok(m.group(1))
        try: return num(abs(eval(e, {"__builtins__": {}})))
        except Exception: return "#"
    def div(m):
        v = base(m.group(2) or sid, int(m.group(4)))
        return num(v / int(m.group(1))) if v is not None else "#"
    text = re.sub(r"\$/(\d+);(\d*)([sSmM])(\d)", div, text)        # $/1000;S1 = value / 1000
    text = re.sub(r"\$\{([^}]*)\}(\.\d)?", expr, text)            # ${$m1*2.5}
    text = re.sub(r"\$\?[^\[]*\[([^\]]*)\]\[([^\]]*)\]", r"\1", text)  # conditionals: first branch
    text = re.sub(r"\$[lL]([^:;]*):([^;]*);", r"\2", text)         # plurals
    text = re.sub(r"\$[gG]([^:;]*):([^;]*);", r"\1", text)

    return TOKEN.sub(sub, text).replace("$", "")

def norm(t):
    t = re.sub(r"<!--.*?-->", "", t)
    t = re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", t, flags=re.I)
    t = re.sub(r"\[ [^:\]]+ : ([^\]]*)\]", r"", t)          # Wowhead "[ Talent : extra text ]"
    t = re.sub(r"requires [a-z ,]+?form(, [a-z ]+form)*", "", t, flags=re.I)
    t = t.replace(",", "").lower()
    t = re.sub(r"\d+(\.\d+)?", "#", t)
    t = re.sub(r"\bsecs?\b|\bseconds?\b", "sec", t)
    t = re.sub(r"# to #", "#", t)
    t = re.sub(r"[^a-z#% ]+", " ", t)
    return " ".join(w[:-1] if len(w) > 3 and w.endswith("s") else w for w in t.split())

# reference: newest text per id (talents: the max rank row; abilities: tooltip tail after the requirements)
ref = {}
with open(os.path.join(root, "reference", "forever", "spells.tsv"), encoding="utf-8") as f:
    for line in f:
        p = line.rstrip("\n").split("\t")
        if len(p) < 8 or not p[0].isdigit(): continue
        sid, name, cls, tree, kind, rank, level, text = p[:8]
        if kind == "ability" and sid in ref: continue
        # talents: keep the max-rank row (rendered from the rank curves) 
        ref[sid] = (name, cls, tree, kind, text)

word, numbers, missing = [], [], []
for sid, (name, cls, tree, kind, text) in sorted(ref.items(), key=lambda kv: (kv[1][1], kv[1][2], kv[1][0])):
    if sid not in desc:
        missing.append((cls, name, sid)); continue
    new = render(sid, desc[sid])
    old = re.sub(r"<!--.*?-->", "", text)
    if kind == "ability":
        # Wowhead ability text starts with name/cost/range/requirements: compare the description tail only
        n = norm(new)
        if n and n in norm(old): continue
        head = n.split(" ")[:4]
        o = norm(old); k = o.find(" ".join(head))
        if k >= 0: old_cmp = o[k:k + len(n) + 40]
        else: old_cmp = o
        if n and n[:30] in o: continue
    if norm(new) != norm(old):
        word.append((cls, tree, name, sid, kind, old, new))
    else:
        on = re.findall(r"\d+(?:\.\d+)?", old.replace(",", ""))
        nn = re.findall(r"\d+(?:\.\d+)?", new.replace(",", ""))
        fixed = [i for i in range(1, 4) if not scaled(sid, i)]
        if on != nn and fixed and kind == "talent":
            numbers.append((cls, tree, name, sid, old, new))

lines = ["# Forever reference vs live client (wago.tools wowf)", "",
         f"{len(word)} wording changes, {len(numbers)} talent number changes, {len(missing)} ids gone", "",
         "## Wording changed (mechanics)", ""]
for cls, tree, name, sid, kind, old, new in word:
    lines += [f"### {cls} / {tree or '-'} / {name} ({sid}, {kind})", f"- old: {old}", f"- new: {new}", ""]
lines += ["## Numbers changed (talents, same wording)", ""]
for cls, tree, name, sid, old, new in numbers:
    lines += [f"### {cls} / {tree or '-'} / {name} ({sid})", f"- old: {old}", f"- new: {new}", ""]
lines += ["## In the reference, not in the client", ""] + [f"- {c} {n} {s}" for c, n, s in missing]
text = "\n".join(lines)
if out:
    open(out, "w", encoding="utf-8").write(text)
print(f"{len(word)} wording, {len(numbers)} numbers, {len(missing)} missing")
