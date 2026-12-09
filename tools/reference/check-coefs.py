"""Compare WhatTheDamage/Data/SpellRanks.lua coefficients with the live client (SpellEffect.EffectBonusCoefficient).
Usage: python tools/reference/check-coefs.py <wago csv dir>. Direct = school damage / heal effects (2, 10),
over time = periodic damage / heal auras (3, 8) x ticks.
"""
import csv, os, re, sys
src = sys.argv[1]
root = os.path.join(os.path.dirname(__file__), "..", "..")
eff = {}
for r in csv.DictReader(open(os.path.join(src, "SpellEffect.csv"), encoding="utf-8")):
    if r["DifficultyID"] in ("0", ""):
        eff.setdefault(r["SpellID"], []).append(r)
pat = re.compile(r"\[(\d+)\] = \{ (\d+), \"([^\"]+)\", ([\d.]+|nil), ([\d.]+|nil), (\d+|nil), \"(\w)\" \}")
bad, n = [], 0
for line in open(os.path.join(root, "WhatTheDamage", "Data", "SpellRanks.lua"), encoding="utf-8"):
    m = pat.search(line)
    if not m or m.group(7) not in ("s", "h"):
        continue
    sid, name, d, o, ticks = m.group(1), m.group(3), m.group(4), m.group(5), m.group(6)
    es = eff.get(sid)
    if not es:
        continue
    n += 1
    direct = [float(e["EffectBonusCoefficient"]) for e in es if e["Effect"] in ("2", "10")]
    over = [float(e["EffectBonusCoefficient"]) for e in es if e["Effect"] == "6" and e["EffectAura"] in ("3", "8")]
    if d != "nil" and direct and abs(direct[0] - float(d)) > 0.011:
        bad.append(f"{name} {sid}: direct {d} -> client {direct[0]:.3f}")
    if o != "nil" and over and ticks != "nil":
        tot = over[0] * int(ticks)
        if abs(tot - float(o)) > 0.02 and abs(over[0] - float(o)) > 0.011:
            bad.append(f"{name} {sid}: over time {o} -> client {tot:.3f} ({over[0]:.3f} x {ticks})")
print(f"{n} checked, {len(bad)} differ")
print("\n".join(bad))
