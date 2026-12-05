#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Each season gets its own value and name (#31): does the bar catch the wrong fixes?

13 mutants, each a plausible wrong version, and each must send FC-31-season_numbering_test.lua RED:

  M1  spring back on the old key 0                     season 1 reads no spring value
  M2  winter on key 3 (the old key)                    winter reads nothing and autumn reads 1.10
  M3  spring and summer values swapped                 season 1 and 2 read the wrong factor
  M4  engine reads currentSeason - 1 (the old offset)  spring reads nothing (1.00), the others the season before
  M5  engine fallback is the literal 2 (now summer)    no environment gives 1.00, not 1.05
  M6  engine fallback is Season.SUMMER                 no environment gives 1.00, not 1.05
  M7  panel name of winter on key 0                    winter shows ?
  M8  panel color of winter on key 0                   winter shows white
  M9  panel percent reads season - 1                   spring shows +0%, the others the percent of the season before
  M10  panel fallback is the literal 0                 no environment shows ?
  M11  panel names of spring and summer swapped        season 1 shows Summer
  M12  autumn on key 2 (the old key)                   summer reads 1.05 and autumn reads nothing
  M13  panel color of summer on key 1 (the old key)    spring shows the summer color and summer shows white

M1 to M3 and M12 change the season table, M4 to M6 the engine's read and its fallback,
M7 to M11 and M13 the panel's names, colors, percent and fallback. The bar drives the
real day tick and the real panel draw with the engine's numbers 1 to 4, so each mutant
must turn it red.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply is listed as unapplied and fails the run; it is never
counted as a survivor. A bar that crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_season_numbering.py   (--list prints the ids; --only M1,M3 runs some)
"""
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BAR = 'FC-31-season_numbering_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "CONST": os.path.join(ROOT, *['src', 'config', 'Constants.lua']),
    "ENG": os.path.join(ROOT, *['src', 'FuelPriceEngine.lua']),
    "UI": os.path.join(ROOT, *['src', 'ui', 'FuelSettingsPanel.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'spring back on the old key 0', 'CONST',
     [('        [Season.SPRING] = 0.97,', '        [0] = 0.97,', 1)]),
    ('M2', 'winter on key 3 (the old key)', 'CONST',
     [('        [Season.WINTER] = 1.10,', '        [3] = 1.10,', 1)]),
    ('M3', 'spring and summer values swapped', 'CONST',
     [('        [Season.SPRING] = 0.97,', '        [Season.SPRING] = 1.00,', 1), ('        [Season.SUMMER] = 1.00,', '        [Season.SUMMER] = 0.97,', 1)]),
    ('M4', 'engine reads currentSeason - 1 (the old offset)', 'ENG',
     [('        seasonMod = FuelConstants.SEASONAL[season] or 1.0\n', '        seasonMod = FuelConstants.SEASONAL[season - 1] or 1.0\n', 1)]),
    ('M5', 'engine fallback is the literal 2 (now summer)', 'ENG',
     [('            and g_currentMission.environment.currentSeason or Season.AUTUMN\n', '            and g_currentMission.environment.currentSeason or 2\n', 1)]),
    ('M6', 'engine fallback is Season.SUMMER', 'ENG',
     [('            and g_currentMission.environment.currentSeason or Season.AUTUMN\n', '            and g_currentMission.environment.currentSeason or Season.SUMMER\n', 1)]),
    ('M7', 'panel name of winter on key 0', 'UI',
     [('[Season.WINTER] = "Winter",', '[0] = "Winter",', 1)]),
    ('M8', 'panel color of winter on key 0', 'UI',
     [('    [Season.WINTER] = {0.65, 0.80, 0.95, 1.0},', '    [0] = {0.65, 0.80, 0.95, 1.0},', 1)]),
    ('M9', 'panel percent reads season - 1', 'UI',
     [('    local sMod   = settings.seasonalEffects and FuelConstants.SEASONAL[season] or 1.0\n', '    local sMod   = settings.seasonalEffects and FuelConstants.SEASONAL[season - 1] or 1.0\n', 1)]),
    ('M10', 'panel fallback is the literal 0', 'UI',
     [('    local season = env and env.currentSeason or Season.SPRING\n', '    local season = env and env.currentSeason or 0\n', 1)]),
    ('M11', 'panel names of spring and summer swapped', 'UI',
     [('[Season.SPRING] = "Spring", [Season.SUMMER] = "Summer",', '[Season.SPRING] = "Summer", [Season.SUMMER] = "Spring",', 1)]),
    ('M12', 'autumn on key 2 (the old key)', 'CONST',
     [('        [Season.AUTUMN] = 1.05,', '        [2] = 1.05,', 1)]),
    ('M13', 'panel color of summer on key 1 (the old key)', 'UI',
     [('    [Season.SUMMER] = {0.95, 0.82, 0.25, 1.0},', '    [1] = {0.95, 0.82, 0.25, 1.0},', 1)]),
]


def read(path):
    with io.open(path, "r", encoding="utf-8", newline="") as fh:
        return fh.read()


def write(path, s):
    with io.open(path, "w", encoding="utf-8", newline="") as fh:
        fh.write(s)


def digest(path):
    return hashlib.sha256(read(path).encode("utf-8")).hexdigest()[:12]


def run_bar():
    """(passed, failed, crashed, tail). A Lua error on the bar line is a crash."""
    proc = subprocess.run(["node", "run-tests.mjs"] + SELECT, cwd=HERE, capture_output=True, text=True)
    out = re.sub(r"\x1b\[[0-9;]*m", "", (proc.stdout or "") + (proc.stderr or ""))
    m = BAR_RE.search(out)
    if not m:
        return None, None, False, out.strip()[-600:]
    crashed = "error" in m.group(1).lower()
    return int(m.group(2)), int(m.group(3)), crashed, m.group(0)


def apply(src, edits):
    for needle, repl, count in edits:
        n = src.count(needle)
        if n != count:
            crlf = needle.replace("\n", "\r\n")
            if src.count(crlf) != count:
                return None, "needle found %d time(s), expected %d: %r" % (n, count, needle[:60])
            needle, repl = crlf, repl.replace("\n", "\r\n")
        src = src.replace(needle, repl, count)
    return src, ""


def main(argv):
    if "--list" in argv:
        print(" ".join(m[0] for m in MUTATIONS))
        return 0
    only = None
    if "--only" in argv:
        at = argv.index("--only") + 1
        if at >= len(argv):
            print("ABORT: --only needs a comma-separated id list, for example --only M1,M3")
            return 1
        only = set(argv[at].split(","))
        unknown = only - {m[0] for m in MUTATIONS}
        if unknown:
            print("ABORT: unknown mutant id(s): %s" % ", ".join(sorted(unknown)))
            return 1
    files = sorted(set(FILES.values()))
    stale = [f + ".bak" for f in files if os.path.exists(f + ".bak")]
    if stale:
        print("ABORT: a stale backup exists (an earlier run was killed mid-mutant): %s\n"
              "Restore the source from it (or from git) and delete it first." % ", ".join(stale))
        return 1
    base = {f: digest(f) for f in files}
    p, f, crashed, tail = run_bar()
    if p is None or crashed or f != 0 or p == 0:
        print("ABORT: the bar is not green before mutating.\n" + tail)
        return 1
    print("baseline        : %d passed, %d failed\n" % (p, f))

    killed, survived, unapplied = 0, [], []
    for mid, name, key, edits in MUTATIONS:
        if only is not None and mid not in only:
            continue
        label = "%s %s" % (mid, name)
        path = FILES[key]
        base_src = read(path)
        mutated, why = apply(base_src, edits)
        if mutated is None or mutated == base_src:
            unapplied.append(label)
            print("  %-48s MUTATION DID NOT APPLY (%s)" % (label, why or "no change"))
            continue
        shutil.copyfile(path, path + ".bak")
        try:
            write(path, mutated)
            mp, mf, mcrash, mtail = run_bar()
        finally:
            shutil.copyfile(path + ".bak", path)
            os.remove(path + ".bak")
        if mf is None:
            print("  %-48s DID NOT RUN\n%s" % (label, mtail))
            survived.append(label)
        elif mcrash:
            killed += 1
            print("  %-48s KILLED (the bar crashed: %s)" % (label, mtail))
        elif mf > 0:
            killed += 1
            print("  %-48s KILLED (%d red)" % (label, mf))
        else:
            survived.append(label)
            print("  %-48s SURVIVED" % label)

    if any(digest(f) != base[f] for f in files):
        print("\nRESULT: restore FAILED, a file is not byte-identical.")
        return 1
    p2, f2, c2, _ = run_bar()
    print("\nafter restore   : %d passed, %d failed (sources byte-identical)" % (p2, f2))
    if c2 or f2 != 0 or p2 != p:
        print("RESULT: the bar is not green again after restore.")
        return 1
    if unapplied or survived:
        print("RESULT: %d killed, %d SURVIVED, %d unapplied.%s%s" % (
            killed, len(survived), len(unapplied),
            (" Survived: " + "; ".join(survived) + ".") if survived else "",
            (" Not applied (a red result would be unattributable): " + "; ".join(unapplied) + ".") if unapplied else ""))
        return 1
    print("RESULT: %d killed, 0 survived, 0 unapplied." % killed)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
