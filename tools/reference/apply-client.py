"""Rewrite reference/forever (spells.tsv text column, classes/*.md descriptions) from the live client tables.
Usage: python tools/reference/apply-client.py <dir with the clientdata.TABLES csv files>
The Wowhead-based originals (pulled 2026-11-03, outdated: Wrack, user 12-09) are kept once as
spells-wowhead-2026-11-03.tsv and classes-wowhead-2026-11-03/. Then re-run tools/spec/talentmods.lua,
talenttrees.lua, spelltrees.lua and check the diff: python tools/reference/diff-client.py.
"""
import os, re, sys, shutil
sys.path.insert(0, os.path.dirname(__file__))
from clientdata import Client

ROOT = os.path.join(os.path.dirname(__file__), "..", "..", "reference", "forever")
c = Client(sys.argv[1])

tsv = os.path.join(ROOT, "spells.tsv")
old_tsv = os.path.join(ROOT, "spells-wowhead-2026-11-03.tsv")
if not os.path.exists(old_tsv):
    shutil.copy(tsv, old_tsv)
old_md = os.path.join(ROOT, "classes-wowhead-2026-11-03")
if not os.path.exists(old_md):
    shutil.copytree(os.path.join(ROOT, "classes"), old_md)

PREFIX_END = re.compile(r"Requires level \d+(?: Requires (?:[A-Z][\w']*(?:,? )?)+?(?= [A-Z][a-z]+ [a-z]))*")

def ability_text(old, new):
    """Keep Wowhead's cost/range/cast/requirements prefix, replace the description after it."""
    words = new.split()
    for n in (4, 3, 2):
        k = old.find(" ".join(words[:n])) if len(words) >= n else -1
        if k > 0:
            return old[:k] + new
    m = None
    for m in PREFIX_END.finditer(old):
        pass
    return (old[:m.end()] + " " + new) if m else new

stats = {"talent": 0, "ability": 0, "kept": 0}
out = []
with open(old_tsv, encoding="utf-8") as f:
    for line in f:
        p = line.rstrip("\n").split("\t")
        if len(p) >= 8 and p[0].isdigit() and p[0] in c.desc:
            sid, kind, rank = p[0], p[4], p[5]
            if kind == "talent":
                new = c.render(sid, rank=int(rank or 1))
                if new:
                    p[7] = new; stats["talent"] += 1
            elif kind == "ability":
                new = c.render(sid, level=60)
                if new:
                    p[7] = ability_text(p[7], new); stats["ability"] += 1
            else:
                stats["kept"] += 1
        out.append("\t".join(p))
with open(tsv, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out) + "\n")

md_rows = 0
for name in os.listdir(old_md):
    lines = open(os.path.join(old_md, name), encoding="utf-8").read().split("\n")
    section = None
    for i, line in enumerate(lines):
        if line.startswith("## "):
            section = "abilities" if "Abilities" in line else "talents" if "talents (" in line else None
            continue
        if not line.startswith("| ") or line.startswith("|---"):
            continue
        cells = line.split("|")[1:-1]
        if section == "talents" and re.match(r" \d+,\d+ ", cells[0]):
            sid = re.match(r"\s*(\d+)", cells[3])
            mx = int(cells[2].strip() or 1)
            new = sid and c.render(sid.group(1), rank=mx)
        elif section == "abilities" and re.match(r"\s*\d+", cells[1] or ""):
            new = c.render(cells[1].strip(), level=60)
        else:
            continue
        if new:
            cells[-1] = " " + new.replace("|", "/") + " "
            lines[i] = "|" + "|".join(cells) + "|"
            md_rows += 1
    open(os.path.join(ROOT, "classes", name), "w", encoding="utf-8", newline="\n").write("\n".join(lines))
print(f"spells.tsv: {stats['talent']} talent rows, {stats['ability']} ability rows from the client; md rows {md_rows}")
