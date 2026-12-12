#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FC price model: the 4-value sync, the status from F, one flash per new month, no event internals (checks 10 and 15): does the bar catch the wrong fixes?

17 mutants, each a plausible wrong version, and each must send FC-price-model-sync_test.lua RED:

  Y1  flash on every sync                                  a resend flashes
  Y2  flash on join                                        the first sync flashes
  Y3  the event size is sent (NetworkSync)                 5 values, one of them the size
  Y4  the month counter is not sent (event)                3 values on the wire
  Y5  status from the client's difficulty copy             the client status is wrong
  Y6  the flash names the event                            the flash text carries the event size
  Y7  the server applies a sync over its state             the server state is overwritten
  Y8  no broadcast after a month step                      the client never hears of the month
  Y10  while disabled the model price is sent              the client shows a price nobody pays
  Y11  a synced price of 0 is written                      the client shows $0
  Y12  month steps broadcast while disabled                a broadcast for each month nobody pays
  Y9  the trend compares with the normal price             the trend is wrong
  Y13  a client decides the map display from its own copy  the client shows the map price
  Y14  k not frozen while disabled                         clients flash for months nobody pays
  Y15  server: no message when on again after months off  the host and a client disagree
  Y16  message percent not rounded first                   a factor of 0.997 prints -0%
  Y17  panel percent not rounded first                     a factor of 0.9996 shows -0.0%

Wrong builds (tools/test/model/README.md): a flash on every sync, event internals on the wire or
on screen, status from the client's own settings.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_price_model_sync.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-price-model-sync_test.lua'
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
    ('Y1', 'flash on every sync', 'MGR',
     [('        if self.lastSeenK ~= nil and k > self.lastSeenK then self:_notifyMonth() end\n', '        self:_notifyMonth()\n', 1)]),
    ('Y2', 'flash on join', 'MGR',
     [('        if self.lastSeenK ~= nil and k > self.lastSeenK then self:_notifyMonth() end\n', '        if self.lastSeenK == nil or k > self.lastSeenK then self:_notifyMonth() end\n', 1)]),
    ('Y3', 'the event size is sent (NetworkSync)', 'NS',
     [('    return { price, factor, previousPrice, k }\n', '    return { price, factor, previousPrice, k, (mgr.priceEngine.events[1] and mgr.priceEngine.events[1].m) or 0 }\n', 1)]),
    ('Y4', 'the month counter is not sent (event)', 'NET',
     [('    streamWriteInt32(streamId, self.k)\n', '', 1), ('    self.k             = streamReadInt32(streamId)\n', '', 1)]),
    ('Y5', "status from the client's difficulty copy", 'PE',
     [('    return self.factor or 1.0\nend\n', '    return (self.currentPrice or 0) / math.max(0.0001, (self.originalDieselPrice or 1) * self.settings:getDifficultyMultiplier())\nend\n', 1)]),
    ('Y6', 'the flash names the event', 'MGR',
     [('    local ok, text = pcall(string.format, fmt, pe:getDisplayPrice(), pct)\n', "    local ok, text = pcall(string.format, fmt .. ' event %+.0f%%', pe:getDisplayPrice(), pct, ((pe.events[1] and pe.events[1].m) or 0) * 100)\n", 1)]),
    ('Y7', 'the server applies a sync over its state', 'MGR',
     [('    if g_server ~= nil then return end   -- the server owns the state\n', '', 1)]),
    ('Y8', 'no broadcast after a month step', 'MGR',
     [('        self:_refreshPrice(self.settings.enabled)\n        FuelLogger.debug', '        self:_refreshPrice(false)\n        FuelLogger.debug', 1)]),
    ('Y10', 'while disabled the model price is sent', 'MGR',
     [('    if self.settings.enabled or pe.originalDieselPrice == nil then\n', '    if true then\n', 1)]),
    ('Y11', 'a synced price of 0 is written', 'MGR',
     [('    if type(price) ~= "number" or price <= 0 then return end\n', '', 1)]),
    ('Y12', 'month steps broadcast while disabled', 'MGR',
     [('        self:_refreshPrice(self.settings.enabled)\n        FuelLogger.debug', '        self:_refreshPrice(true)\n        FuelLogger.debug', 1)]),
    ('Y9', 'the trend compares with the normal price', 'PE',
     [('    local cur, prev = self.currentPrice, self.previousPrice\n', '    local cur, prev = self.currentPrice, (self.originalDieselPrice or 0) * 10\n', 1)]),
    ('Y13', 'a client decides the map display from its own copy', 'PE',
     [('    return g_server ~= nil and self.settings ~= nil and self.settings.enabled == false\n', '    return self.settings ~= nil and self.settings.enabled == false\n', 1)]),
    ('Y14', 'k not frozen while disabled', 'MGR',
     [('    self.lastEnabledK = self.lastEnabledK or pe.k\n    local map', '    local map', 1), ('    return map, 1.0, map, self.lastEnabledK\n', '    return map, 1.0, map, pe.k\n', 1),
      ('    self.lastEnabledK = self.lastEnabledK or pe.k\n    self._kAtDisable = self.lastEnabledK\n', '    self._kAtDisable = self.lastEnabledK or pe.k\n', 1)]),
    ('Y15', 'server: no message when on again after months off', 'MGR',
     [('    if missed then self:_notifyMonth() end\n', '', 1)]),
    ('Y16', 'message percent not rounded first (-0%)', 'MGR',
     [('    local pct = math.floor(math.abs(f - 1) * 100 + 0.5 + 1e-9)\n', '    local pct = (f - 1) * 100\n', 1), ('    if f < 1 and pct > 0 then pct = -pct end\n', '', 1)]),
    ('Y17', 'panel percent not rounded first (-0.0%)', 'PANEL',
     [('    local pctChg   = math.floor(math.abs(shownF - 1.0) * 1000 + 0.5 + 1e-9) / 10\n', '    local pctChg   = (shownF - 1.0) * 100\n', 1), ('    if shownF < 1.0 and pctChg > 0 then pctChg = -pctChg end\n', '', 1)]),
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
