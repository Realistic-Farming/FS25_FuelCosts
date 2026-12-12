#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FC price model: settings weight the price, never the state; a client never computes (checks 6, 16, 17): does the bar catch the wrong fixes?

11 mutants, each a plausible wrong version, and each must send FC-price-model-settings_test.lua RED:

  T1  a setting change takes a step             the state changes
  T2  computeFactor draws a number              draws and state change on each reprice
  T3  SettingsHub does not reprice              the hub change is not seen
  T4  a client recomputes after a local change  the client's DIESEL changes
  T5  a client polls the calendar               advanceMonths runs on the client
  T6  panel change not repriced (only saved)    the price does not change at once
  T7  reset to defaults not repriced            the reset leaves the old price
  T8  movement weights ignored                  None still moves
  T9  trend: last month never rescaled          a difficulty change turns the arrow
  T10 trend: every setting scales last month    Price Movement None keeps an old arrow
  T11 trend: the panel-save copy keeps last month's price   a reload shows a trend against an old last-month price

Wrong builds (tools/test/model/README.md): settings that redraw or change the state, SettingsHub
not wired, a client that recomputes.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_price_model_settings.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-price-model-settings_test.lua'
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
    ('T1', 'a setting change takes a step', 'MGR',
     [('    local before, factorBefore = pe.currentPrice, pe.factor\n    self:_refreshPrice(false)\n', '    local before, factorBefore = pe.currentPrice, pe.factor\n    pe:step()\n    self:_refreshPrice(false)\n', 1)]),
    ('T2', 'computeFactor draws a number', 'PE',
     [('    local w = s:getMovementWeight()\n', '    local w = s:getMovementWeight()\n    self:nextUniform()\n', 1)]),
    ('T3', 'SettingsHub does not reprice', 'HUB',
     [('    if PRICE_KEYS[key] and mgr.onPriceSettingChanged ~= nil then\n', '    if false then\n', 1)]),
    ('T4', 'a client recomputes after a local change', 'MGR',
     [('function FuelCostsManager:onPriceSettingChanged()\n    if g_server == nil then return end\n', 'function FuelCostsManager:onPriceSettingChanged()\n', 1), ('function FuelCostsManager:_refreshPrice(broadcast)\n    if g_server == nil then return end\n', 'function FuelCostsManager:_refreshPrice(broadcast)\n', 1)]),
    ('T5', 'a client polls the calendar', 'MGR',
     [('    if g_server ~= nil then\n        self:_pollCalendar()\n    end\n', '    self:_pollCalendar()\n', 1)]),
    ('T6', 'panel change not repriced (only saved)', 'PANEL',
     [('    if self.manager.onPriceSettingChanged then\n        self.manager:onPriceSettingChanged()\n    end\n    self.manager:save()\n', '    self.manager:save()\n', 1)]),
    ('T7', 'reset to defaults not repriced', 'PANEL',
     [('            if self.manager.onPriceSettingChanged then self.manager:onPriceSettingChanged() end\n', '', 1)]),
    ('T8', 'movement weights ignored', 'PE',
     [('    local f = math.exp(w * self.x)\n', '    local f = math.exp(self.x)\n', 1)]),
    ('T9', 'trend: last month never rescaled', 'MGR',
     [('            if pe.previousPrice ~= nil then pe.previousPrice = pe.previousPrice * (pe.currentPrice / before) end\n', '', 1)]),
    ('T10', 'trend: every setting scales last month', 'MGR',
     [('        if factorBefore ~= nil and math.abs((pe.factor or 1) - factorBefore) < 1e-12 then\n', '        if true then\n', 1)]),
    ('T11', "trend: the panel-save copy keeps last month's price", 'MGR',
     [('    if saved ~= nil then saved.previousPrice = nil end\n', '', 1)]),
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
