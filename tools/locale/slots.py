"""Number slots of every player spell's tooltip template, per client language -> tools/locale/slots.tsv.

A rendered tooltip is template text with numbers put in. Which number means what (direct damage, DoT total,
duration...) is decided once, on the English template (tools/locale/build.lua runs the addon's own parser), and
every other language only needs the ORDER its template puts the same placeholders in. So the addon reads a
German/Korean/... tooltip by taking its numbers in order, no words.

Usage (repo root): python tools/locale/slots.py <enUS wago dir> [<locale>=<dir with Spell.csv> ...]
The enUS dir needs Spell, SpellEffect, SpellMisc, SpellDuration, SpellLevels, TraitDefinition,
TraitDefinitionEffectPoints, CurvePoint (tools/reference/clientdata.py); locale dirs only Spell.csv
(https://wago.tools/db2/Spell/csv?build=<build>&locale=deDE).

Output lines: id <TAB> locale <TAB> slot keys (space separated) [<TAB> enUS sentinel template <TAB> literals <TAB> durations]
"""
import csv, os, re, sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "reference"))
from clientdata import Client  # noqa: E402

TOKEN = re.compile(r"\$(\d*)([a-zA-Z])(\d?)")
NUM = re.compile(r"\d+(?:[.,]\d+)?")


def player_ids():
    ids = set()
    with open("reference/forever/spells.tsv", encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^(\d+)\t", line)
            if m:
                ids.add(m.group(1))
    return ids


def slots(client, sid, text):
    """-> (keys, template with {k} markers or None if unusable, literal values {k: v}, durations {k: sec})."""
    if not text:
        return None
    items = []  # (key, kind) in marker order

    def mark(key, kind="n"):
        items.append((key, kind))
        return "\x01%d\x02" % (len(items) - 1)

    def tok(m):
        ref, kind, i = m.group(1) or sid, m.group(2).lower(), int(m.group(3) or 1)
        if kind in ("l", "g"):
            return m.group(0)
        if kind == "s":
            v, var = client.value(ref, i, None, 60)
            if v is not None and var > 0 and round(v * (1 - var / 2)) != round(v * (1 + var / 2)):
                return mark("s:%s:%d" % (ref, i), "range")
        if kind == "d":
            return mark("d:%s" % ref, "dur")
        return mark("%s:%s:%d" % (kind, ref, i))

    t = text
    t = re.sub(r"\$\?[^\[]*\[([^\]]*)\]\[([^\]]*)\]", r"\1", t)   # conditionals: first branch (like render)
    t = re.sub(r"\$[lL]([^:;]*):([^;]*);", "", t)                   # plural/gender words: no numbers
    t = re.sub(r"\$[gG]([^:;]*):([^;]*);", "", t)
    t = re.sub(r"\|c[0-9a-fA-F]{8}(.*?)\|r", r"\1", t, flags=re.I | re.S)
    t = re.sub(r"\$/(\d+);(\d*)([sSmM])(\d)", lambda m: mark("div:%s:%s%s%s" % m.groups()), t)
    t = re.sub(r"\$\{([^}]*)\}(\.\d)?", lambda m: mark("x:" + re.sub(r"\s", "", m.group(1))), t)
    t = re.sub(r"\$<(\w+)>", lambda m: mark("v:" + m.group(1)), t)
    t = TOKEN.sub(tok, t)
    if "$" in t:
        return None  # something we can't follow ($@spelldesc...): no slots
    # literal numbers in the text count too (the game shows them as they are)
    out, keys, lits, durs = [], [], {}, {}
    pos = 0
    for m in re.finditer(r"\x01(\d+)\x02|" + NUM.pattern, t):
        out.append(t[pos:m.start()])
        pos = m.end()
        if m.group(1) is not None:
            key, kind = items[int(m.group(1))]
            k = len(keys)
            if kind == "range":
                keys += [key + "#lo", key + "#hi"]
                out.append("{%d} to {%d}" % (k, k + 1))
            else:
                keys.append(key)
                out.append("{%d}" % k)
                if kind == "dur":
                    d = client.duration(key.split(":")[1])
                    durs[k] = d if d else 0
                    out.append(" sec")
        else:
            k = len(keys)
            keys.append("lit:" + m.group(0).replace(",", "."))
            lits[k] = m.group(0).replace(",", ".")
            out.append("{%d}" % k)
    out.append(t[pos:])
    return keys, " ".join("".join(out).split()), lits, durs


ITEM_TEXT = re.compile(r"restores|heals|mana|health|life", re.I)


def item_ids(src, desc):
    """Spells of usable items (drinks, food, potions, bandages, mana gems): the addon reads their numbers on hover."""
    path = os.path.join(src, "ItemEffect.csv")
    if not os.path.exists(path):
        return set()
    with open(path, encoding="utf-8") as f:
        ids = {r["SpellID"] for r in csv.DictReader(f)}
    return {i for i in ids if ITEM_TEXT.search(desc.get(i) or "")}


def main():
    en = Client(sys.argv[1])
    ids = player_ids() | item_ids(sys.argv[1], en.desc)
    locs = []
    for a in sys.argv[2:]:
        loc, d = a.split("=", 1)
        with open(os.path.join(d, "Spell.csv"), encoding="utf-8") as f:
            locs.append((loc, {r["ID"]: r["Description_lang"] for r in csv.DictReader(f)}))
    os.makedirs("tools/locale", exist_ok=True)
    n = 0
    with open("tools/locale/slots.tsv", "w", encoding="utf-8", newline="\n") as out:
        for sid in sorted(ids, key=int):
            s = slots(en, sid, en.desc.get(sid))
            if not s or not s[0]:
                continue
            keys, tmpl, lits, durs = s
            out.write("\t".join([sid, "enUS", " ".join(keys), tmpl,
                                 " ".join("%d=%s" % kv for kv in sorted(lits.items())),
                                 " ".join("%d=%g" % kv for kv in sorted(durs.items()))]) + "\n")
            n += 1
            for loc, desc in locs:
                text = desc.get(sid)
                if not text or text == en.desc.get(sid):
                    continue  # untranslated: the English one applies
                ls = slots(en, sid, text)
                out.write("\t".join([sid, loc, " ".join(ls[0]) if ls else "-"]) + "\n")
    print("slots.tsv:", n, "spells")


if __name__ == "__main__":
    main()
