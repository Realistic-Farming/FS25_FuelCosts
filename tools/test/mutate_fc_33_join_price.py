#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A player who joins without NetworkSync gets the fuel price (#33): does the bar catch the wrong fixes?

12 mutants, each a plausible wrong version, and each must send FC-33-join_price_test.lua RED:

  M1  join send removed                                              a joining player gets no price
  M2  NetworkSync gate removed                                       the own event goes out next to NetworkSync
  M3  NetworkSync gate inverted                                      no price without NetworkSync
  M4  server guard removed                                           a client would send join state
  M5  hook not installed                                             the engine join call reaches nothing
  M6  client request put back at loadMission00Finished               the early request returns
  M7  request check inverted back                                    the server drops the request again
  M8  request check dropped                                          a request on a server connection is answered
  M9  shared sender broadcasts instead of sending to the connection  the joining player gets nothing, everyone gets a broadcast
  M10  shared sender drops the shock state                           the client keeps its own shock state
  M11  client check in place of the server check                     a listen host sends nothing to a joining player
  M12  re-source guard removed                                       a re-sourced main.lua stacks a second join hook: two price events

run-tests.mjs runs every test file (it takes no selection). The bar loads main.lua twice
(a live re-source), so M12 stacks a second join hook and sends two price events. M1 to
M6 change the join send in main.lua; M7 to M10 change the request answer and the shared
sender in NetworkEvents.lua.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_33_join_price.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-33-join_price_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "MAIN": os.path.join(ROOT, *['src', 'main.lua']),
    "NET": os.path.join(ROOT, *['src', 'network', 'NetworkEvents.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'join send removed', 'MAIN',
     [('    FuelPriceSyncEvent.sendToConnection(connection)\nend\n\n-- -------------------------------------------------------\n-- FSBaseMission.delete', 'end\n\n-- -------------------------------------------------------\n-- FSBaseMission.delete', 1)]),
    ('M2', 'NetworkSync gate removed', 'MAIN',
     [('    if FuelNetworkSyncBridge.active then return end\n', '', 1)]),
    ('M3', 'NetworkSync gate inverted', 'MAIN',
     [('    if FuelNetworkSyncBridge.active then return end\n', '    if not FuelNetworkSyncBridge.active then return end\n', 1)]),
    ('M4', 'server guard removed', 'MAIN',
     [('    if g_FuelCostsManager == nil or g_server == nil then return end\n    if FuelNetworkSyncBridge.active', '    if g_FuelCostsManager == nil then return end\n    if FuelNetworkSyncBridge.active', 1)]),
    ('M5', 'hook not installed', 'MAIN',
     [('    FSBaseMission.sendInitialClientState = Utils.appendedFunction(FSBaseMission.sendInitialClientState, sendJoinPrice)\n', '', 1)]),
    ('M6', 'client request put back at loadMission00Finished', 'MAIN',
     [('    -- Client join sync: the server sends the price when the player joins (see\n', '    if g_client ~= nil and g_server == nil then\n        g_client:getServerConnection():sendEvent(FuelRequestSyncEvent.new())\n    end\n    -- Client join sync: the server sends the price when the player joins (see\n', 1)]),
    ('M7', 'request check inverted back', 'NET',
     [('    if connection:getIsServer() then return end\n    -- Server responds', '    if not connection:getIsServer() then return end\n    -- Server responds', 1)]),
    ('M8', 'request check dropped', 'NET',
     [('    if connection:getIsServer() then return end\n    -- Server responds', '    -- Server responds', 1)]),
    ('M9', 'shared sender broadcasts instead of sending to the connection', 'NET',
     [('        connection:sendEvent(\n            FuelPriceSyncEvent.new(pe.currentPrice, pe.shockActive, pe.shockDaysLeft)\n        )\n    end\nend\n\n-- -------------------------------------------------------\n-- FuelSettingChangeEvent', '        g_server:broadcastEvent(\n            FuelPriceSyncEvent.new(pe.currentPrice, pe.shockActive, pe.shockDaysLeft)\n        )\n    end\nend\n\n-- -------------------------------------------------------\n-- FuelSettingChangeEvent', 1)]),
    ('M10', 'shared sender drops the shock state', 'NET',
     [('        connection:sendEvent(\n            FuelPriceSyncEvent.new(pe.currentPrice, pe.shockActive, pe.shockDaysLeft)\n        )\n    end\nend\n\n-- -------------------------------------------------------\n-- FuelSettingChangeEvent', '        connection:sendEvent(\n            FuelPriceSyncEvent.new(pe.currentPrice)\n        )\n    end\nend\n\n-- -------------------------------------------------------\n-- FuelSettingChangeEvent', 1)]),
    ('M11', 'client check in place of the server check', 'MAIN',
     [('    if g_FuelCostsManager == nil or g_server == nil then return end\n    if FuelNetworkSyncBridge.active', '    if g_FuelCostsManager == nil or g_client ~= nil then return end\n    if FuelNetworkSyncBridge.active', 1)]),
    ('M12', 're-source guard removed', 'MAIN',
     [('if not FcJoinPriceHookInstalled then\n', 'if true then\n', 1)]),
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
