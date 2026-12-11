#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FC price model: save and load give the same months; an old save starts fresh (checks 5 and 7): does the bar catch the wrong fixes?

13 mutants, each a plausible wrong version, and each must send FC-price-model-persist_test.lua RED:

  P1  generator state not loaded (new seed each load)         a reload rerolls the month
  P2  x saved with 6 decimals                                 the state after load differs
  P3  events not saved                                        the event is gone after load
  P4  the ledger state is ignored                             the ledger path starts fresh
  P5  old priceVolatility kept                                2 stays 2 on an old save
  P6  every save migrated (version not checked)               a v2 save loses Low
  P7  the old schema-1 ledger price applied (the old bridge)  DIESEL is the old 2.40
  P8  lastPeriod not loaded (recomputed at load)              the first poll after load steps
  P9  the panel saves the live state                          a reload pairs the old calendar with later months
  P10  no finite check on x and v                             nan or inf loads
  P11  events with age below 1 kept                           a damaged event pushes the wrong way
  P12  k not checked                                          a nan or fractional k loads
  P13  calendar not checked                                   lastPeriod 6.5 loads

Wrong builds: the generator state not saved, numbers saved with 6 decimals, the ledger
ignored, old values kept, no migration.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_price_model_persist.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-price-model-persist_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "PE": os.path.join(ROOT, *['src', 'FuelPriceEngine.lua']),
    "MGR": os.path.join(ROOT, *['src', 'FuelCostsManager.lua']),
    "NET": os.path.join(ROOT, *['src', 'network', 'NetworkEvents.lua']),
    "NS": os.path.join(ROOT, *['src', 'integrations', 'FuelNetworkSyncBridge.lua']),
    "HUB": os.path.join(ROOT, *['src', 'integrations', 'FuelSettingsHubBridge.lua']),
    "SL": os.path.join(ROOT, *['src', 'integrations', 'FuelStateLedgerBridge.lua']),
    "PANEL": os.path.join(ROOT, *['src', 'ui', 'FuelSettingsPanel.lua']),
    "CONST": os.path.join(ROOT, *['src', 'config', 'Constants.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('P1', 'generator state not loaded (new seed each load)', 'PE',
     [('    local s = tonumber(t.s)\n', '    local s = tonumber(t.s) and math.random(1, 2147483646)\n', 1)]),
    ('P2', 'x saved with 6 decimals', 'PE',
     [('    xmlFile:setString(baseKey .. ".x",            exact(st.x))\n', '    xmlFile:setString(baseKey .. ".x",            string.format("%.6f", st.x))\n', 1)]),
    ('P3', 'events not saved', 'PE',
     [('    xmlFile:setInt(baseKey .. ".eventCount", #st.events)\n', '    xmlFile:setInt(baseKey .. ".eventCount", 0)\n', 1)]),
    ('P4', 'the ledger state is ignored', 'SL',
     [('    if not mgr.priceEngine:setState(data) then\n', '    if true then\n', 1)]),
    ('P5', 'old priceVolatility kept', 'MGR',
     [('                if before ~= 1 then self.settings.priceVolatility = 3 end\n', '', 1)]),
    ('P6', 'every save migrated (version not checked)', 'MGR',
     [('    return true, loaded, version == 0\n', '    return true, loaded, true\n', 1)]),
    ('P7', 'the old schema-1 ledger price applied (the old bridge)', 'SL',
     [('            FuelStateLedgerBridge.MODULE_ID, tostring(data.schema))\n        return false\n', '            FuelStateLedgerBridge.MODULE_ID, tostring(data.schema))\n        mgr.priceEngine.currentPrice = data.currentPrice\n        mgr.priceEngine:applyToFillTypes()\n        return false\n', 1)]),
    ('P8', 'lastPeriod not loaded (recomputed at load)', 'PE',
     [('    self.lastPeriod, self.lastMonoDay, self.k = period, mono, k\n', '    self.lastPeriod, self.lastMonoDay, self.k = period - 1, mono, k\n', 1)]),
    ('P9', 'the panel saves the live state', 'MGR',
     [('    if fromGameSave or self._savedPriceState == nil then self:_rememberSavedState() end\n', '    self:_rememberSavedState()\n', 1)]),
    ('P10', 'no finite check on x and v', 'PE',
     [('s >= M or not finite(x) or not finite(v)\n', 's >= M or x == nil or v == nil\n', 1)]),
    ('P11', 'events with age below 1 kept', 'PE',
     [('        if finite(m) and whole(b) and whole(a) then\n', '        if finite(m) and whole(b) and a ~= nil then\n', 1)]),
    ('P12', 'k not checked', 'PE',
     [('        or not finite(k) or k < 0 or k ~= math.floor(k) then\n', '        or k == nil then\n', 1)]),
    ('P13', 'calendar not checked', 'PE',
     [('    if not (whole(period) and period <= 12 and finite(mono) and mono >= 0 and mono == math.floor(mono)) then\n', '    if false then\n', 1)]),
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
        only = set(argv[argv.index("--only") + 1].split(","))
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
