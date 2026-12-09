#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Shared setting changes reach the server and every player (#34): does the bar catch the wrong fixes?

15 mutants, each a plausible wrong version, and each must send FC-34-settings_events_test.lua RED:

  M1  the panel does not send (old behaviour)                a client applies only its own copy
  M2  change check inverted back                             the server drops an admin's change
  M3  change check dropped                                   a change event is applied on a client
  M4  admin check dropped                                    a player who is not an admin changes the settings
  M5  a connection with no user passes                       an unknown sender changes the settings
  M6  range check dropped                                    difficulty 7 and base price 50 are applied
  M7  whole-number check dropped                             difficulty 2.5 is applied
  M8  localOnly check dropped                                the server applies a player's HUD position
  M9  bool text read the wrong way                           false arrives as true
  M10  value event applied on the server too                 a listen host applies its own echo
  M11  value event writes the raw text                       the client holds "3", not 3
  M12  client does not restore map prices on disable         client DIESEL keeps the mod price
  M13  server does not send the value                        the other players keep the old value
  M14  server does not send the price after a price setting  clients keep the old price
  M15  server sends the price after every setting            an extra price event for a bool

run-tests.mjs runs every test file (it takes no selection), so the bar is read from the
whole-suite output. M1 and M11 to M13 change the panel; the others change the two
events.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_34_settings_events.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-34-settings_events_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "NET": os.path.join(ROOT, *['src', 'network', 'NetworkEvents.lua']),
    "PANEL": os.path.join(ROOT, *['src', 'ui', 'FuelSettingsPanel.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'the panel does not send (old behaviour)', 'PANEL',
     [('    if g_server == nil then\n        FuelSettingChangeEvent.sendToServer(id, value)\n        return\n    end\n', '', 1)]),
    ('M2', 'change check inverted back', 'NET',
     [('    if connection:getIsServer() then return end\n    -- The same rule as the panel', '    if not connection:getIsServer() then return end\n    -- The same rule as the panel', 1)]),
    ('M3', 'change check dropped', 'NET',
     [('    if connection:getIsServer() then return end\n    -- The same rule as the panel', '    -- The same rule as the panel', 1)]),
    ('M4', 'admin check dropped', 'NET',
     [('    if user == nil or not user:getIsMasterUser() then\n', '    if user == nil then\n', 1)]),
    ('M5', 'a connection with no user passes', 'NET',
     [('    if user == nil or not user:getIsMasterUser() then\n', '    if user ~= nil and not user:getIsMasterUser() then\n', 1)]),
    ('M6', 'range check dropped', 'NET',
     [('    if probe[settingId] ~= value then return nil end\n', '', 1)]),
    ('M7', 'whole-number check dropped', 'NET',
     [('        if value ~= nil and def.type == "int" and math.floor(value) ~= value then value = nil end\n', '', 1)]),
    ('M8', 'localOnly check dropped', 'NET',
     [('    if def == nil or def.localOnly then return nil end\n', '    if def == nil then return nil end\n', 1)]),
    ('M9', 'bool text read the wrong way', 'NET',
     [('        if valueStr == "true" then value = true elseif valueStr == "false" then value = false end\n', '        if valueStr == "true" then value = false elseif valueStr == "false" then value = true end\n', 1)]),
    ('M10', 'value event applied on the server too', 'NET',
     [("    -- Only a client applies the server's value; the server already holds it.\n    if g_server ~= nil then return end\n", "    -- Only a client applies the server's value; the server already holds it.\n", 1)]),
    ('M11', 'value event writes the raw text', 'NET',
     [('    mgr.settings[self.settingId] = value\n', '    mgr.settings[self.settingId] = self.valueStr\n', 1)]),
    ('M12', 'client does not restore map prices on disable', 'NET',
     [('    if self.settingId == "enabled" and not value and mgr.priceEngine then\n        mgr.priceEngine:restoreOriginalPrices()\n', '    if self.settingId == "enabled" and not value and mgr.priceEngine then\n        local _ = mgr.priceEngine\n', 1)]),
    ('M13', 'server does not send the value', 'PANEL',
     [('    g_server:broadcastEvent(FuelSettingSyncEvent.new(id, value))\n', '', 1)]),
    ('M14', 'server does not send the price after a price setting', 'PANEL',
     [('    if id == "difficulty" or id == "baseFuelPrice" then\n        self.manager:_broadcastPrice()\n    end\n', '', 1)]),
    ('M15', 'server sends the price after every setting', 'PANEL',
     [('    if id == "difficulty" or id == "baseFuelPrice" then\n        self.manager:_broadcastPrice()\n    end\n', '    self.manager:_broadcastPrice()\n', 1)]),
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
