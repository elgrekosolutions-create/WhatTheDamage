"""Live WoW Forever client tables (wago.tools DB2 CSV exports, product wowf) -> rendered spell text.
Tables needed in one folder: Spell, SpellEffect, SpellMisc, SpellDuration, SpellLevels, TraitDefinition,
TraitDefinitionEffectPoints, CurvePoint. Download: https://wago.tools/db2/<Table>/csv?build=<build>
Talents use ONE spell ID for every rank: the client's per-rank values are curves (TraitDefinitionEffectPoints ->
CurvePoint, x = rank). Talents without a curve: the template value is one rank's, x rank (Moonfury 2% x 5).
"""
import csv, os, re, collections

TABLES = ["Spell", "SpellEffect", "SpellMisc", "SpellDuration", "SpellLevels", "TraitDefinition",
          "TraitDefinitionEffectPoints", "CurvePoint"]
TOKEN = re.compile(r"\$(\d*)([a-zA-Z])(\d?)")


class Client:
    def __init__(self, src):
        self.src = src
        rows = self.rows
        self.desc = {r["ID"]: r["Description_lang"] for r in rows("Spell")}
        self.eff = collections.defaultdict(dict)
        for r in rows("SpellEffect"):
            if r["DifficultyID"] in ("0", ""):
                self.eff[r["SpellID"]][int(r["EffectIndex"] or 0)] = r
        self.dur = {r["ID"]: int(r["Duration"]) for r in rows("SpellDuration")}
        self.misc = {r["SpellID"]: r for r in rows("SpellMisc") if r["DifficultyID"] in ("0", "")}
        self.levels = {r["SpellID"]: r for r in rows("SpellLevels") if r["DifficultyID"] in ("0", "")}
        curve = collections.defaultdict(list)
        for r in rows("CurvePoint"):
            curve[r["CurveID"]].append((float(r["Pos_0"]), float(r["Pos_1"])))
        trait = {r["ID"]: r["SpellID"] for r in rows("TraitDefinition")}
        self.curves = collections.defaultdict(dict)  # spell -> effect index -> sorted [(rank, value)]
        for r in rows("TraitDefinitionEffectPoints"):
            sp, pts = trait.get(r["TraitDefinitionID"]), curve.get(r["CurveID"])
            if sp and pts:
                self.curves[sp][int(r["EffectIndex"])] = sorted(pts)

    def rows(self, name):
        with open(os.path.join(self.src, name + ".csv"), encoding="utf-8") as f:
            return list(csv.DictReader(f))

    # value of effect i (1-based) of spell sid: talent rank (curve, else template x rank), or ability at `level`
    def value(self, sid, i, rank=None, level=None):
        c = self.curves.get(sid, {}).get(i - 1)
        if c and rank:
            pick = [v for r, v in c if r <= rank] or [c[0][1]]
            return abs(pick[-1]), 0
        e = self.eff.get(sid, {}).get(i - 1)
        if not e:
            return None, 0
        v = float(e["EffectBasePointsF"] or 0)
        if rank and rank > 1 and not c:
            v = v * rank
        per = float(e["EffectRealPointsPerLevel"] or 0)
        lv = self.levels.get(sid)
        if per and level and lv:
            base, top = int(lv["BaseLevel"] or 0), int(lv["MaxLevel"] or 0)
            at = min(level, top) if top > 0 else int(lv["SpellLevel"] or base)
            v += per * max(0, at - base)
            v = float(int(abs(v)))  # level-scaled amounts show as whole numbers in the game's tooltips
        return abs(v), float(e["Variance"] or 0)

    def duration(self, sid):
        m = self.misc.get(sid)
        d = m and self.dur.get(m["DurationIndex"])
        return d / 1000 if d and d > 0 else None

    def period(self, sid, i):
        e = self.eff.get(sid, {}).get(i - 1)
        p = e and int(e["EffectAuraPeriod"] or 0)
        return p / 1000 if p else None

    def render(self, sid, rank=None, level=60):
        text = self.desc.get(sid)
        if text is None:
            return None

        def val(ref, i):
            return self.value(ref, i, rank if ref == sid else None, level)

        def sub(m):
            ref, kind, i = m.group(1) or sid, m.group(2).lower(), int(m.group(3) or 1)
            if kind in ("s", "m", "w"):
                v, var = val(ref, i)
                if v is None:
                    return "#"
                if kind == "s" and var > 0:
                    lo, hi = round(v * (1 - var / 2)), round(v * (1 + var / 2))
                    if lo != hi:
                        return f"{lo} to {hi}"
                return num(v)
            if kind == "d":
                d = self.duration(ref)
                return (num(d) + " sec") if d else "#"
            if kind == "t":
                p = self.period(ref, i)
                return num(p) if p else "#"
            if kind == "o":
                (v, _), p, d = val(ref, i), self.period(ref, i), self.duration(ref)
                return num(v * d / p) if v is not None and p and d else "#"
            return "#"

        def expr(m):
            e = TOKEN.sub(sub, m.group(1))
            try:
                return num(abs(eval(e, {"__builtins__": {}})))
            except Exception:
                return "#"

        def div(m):
            v, _ = val(m.group(2) or sid, int(m.group(4)))
            return num(v / int(m.group(1))) if v is not None else "#"

        text = re.sub(r"\$/(\d+);(\d*)([sSmM])(\d)", div, text)
        text = re.sub(r"\$\{([^}]*)\}(\.\d)?", expr, text)
        text = re.sub(r"\$\?[^\[]*\[([^\]]*)\]\[([^\]]*)\]", r"\1", text)
        text = re.sub(r"\$[lL]([^:;]*):([^;]*);", r"\2", text)
        text = re.sub(r"\$[gG]([^:;]*):([^;]*);", r"\1", text)
        text = TOKEN.sub(sub, text).replace("$", "")
        text = re.sub(r"\|c[0-9a-fA-F]{8}(.*?)\|r", r"\1", text, flags=re.I | re.S)
        return " ".join(text.split())


def num(x):
    x = round(x, 1)
    return str(int(x)) if x == int(x) else str(x)


def norm(t):
    """Text with numbers masked, for wording comparisons."""
    t = re.sub(r"<!--.*?-->|<[^>]+>", " ", t)
    t = re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", t, flags=re.I)
    t = re.sub(r"\[ [^:\]]+ : ([^\]]*)\]", r"\1", t)
    t = re.sub(r"requires [a-z ,]+?form(, [a-z ]+form)*", "", t, flags=re.I)
    t = t.replace(",", "").lower()
    t = re.sub(r"\d+(\.\d+)?", "#", t)
    t = re.sub(r"\bsecs?\b|\bseconds?\b", "sec", t)
    t = re.sub(r"# to #", "#", t)
    t = re.sub(r"[^a-z#% ]+", " ", t)
    return " ".join(w[:-1] if len(w) > 3 and w.endswith("s") else w for w in t.split())
