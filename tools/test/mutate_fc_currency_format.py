#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Money shows in the game's currency, not a fixed "$": does the bar catch the wrong fixes?

21 mutants, each a plausible wrong version, and each must send FC-currency-format_test.lua RED:

  M1  sign behind the number                      base game puts it in front for prices
  M2  no currency sign                            the money has no unit
  M3  decimals ignored: always 2                  the price per litre loses its 4 decimals
  M4  no thousands grouping                       a large cost shows as one block of digits
  M5  leading separator not stripped              153 shows as ,153
  M6  decimal point fixed to "."                  a German game shows 1.53, not 1,53
  M7  no pcall around getCurrencySymbol           a failing sign function throws out of draw
  M8  nil value not guarded                       a nil price throws
  M9  minus sign dropped                          a negative value shows as positive
  M10  minus also on a value that rounds to 0     -0.00 shows
  M11  plain fallback writes a dollar sign        the old fixed sign comes back with no sign function
  M12  HUD chip price with 0 decimals             the price per litre shows whole money
  M13  HUD chip back to the fixed dollar text     the bug
  M14  panel back to the fixed dollar text        the bug in the panel
  M15  fill flash passes the raw number           no currency in the flash
  M16  fill flash rounds the cost to whole money  the cost loses its cents
  M17  fill text guard removed                    a missing text flashes the engine's Missing line
  M18  fill pcall removed                         an old translation with a number specifier throws out of update
  M19  monthly flash passes the raw price         the month text has no currency
  M20  FuelCostsTestNotif back to the fixed text  the test message shows "$60.00" in every currency
  M21  long currency name (useShort false)        the price reads "Euro 1.5300/L"

M1 to M11 change the shared formatter FuelConstants.formatMoney; M12 to M14 change the
HUD chip and the panel price, M15 to M19 change the two flashes in FuelCostsManager, M20
the FuelCostsTestNotif message, M21 the short sign. run-tests.mjs takes no selection, so
every mutant runs against the whole suite. The modDesc.xml texts are held by
tools/test/currency-format-check.mjs, not by this battery.

Selection: run-tests.mjs (the whole suite). A stale .bak next to a source means an earlier run was
killed mid-mutant; the script refuses to start until it is restored by hand.

Every edit asserts it LANDED by exact occurrence count. Restore is proved by sha256.
A mutation that fails to apply aborts rather than reporting a survivor. A bar that
crashes (a Lua error) counts as red, and its line is printed.

Run from tools/test:  python3 mutate_fc_currency_format.py   (--list prints the ids; --only M1,M3 runs some)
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
BAR = 'FC-currency-format_test.lua'
SELECT = []
BAR_RE = re.compile(re.escape(BAR) + r"([^\n(]*)\((\d+) passed, (\d+) failed")
FILES = {
    "HUD": os.path.join(ROOT, *['src', 'FuelHUD.lua']),
    "CONST": os.path.join(ROOT, *['src', 'config', 'Constants.lua']),
    "PANEL": os.path.join(ROOT, *['src', 'ui', 'FuelSettingsPanel.lua']),
    "MGR": os.path.join(ROOT, *['src', 'FuelCostsManager.lua']),
}

# (id, what it does, file key, [(needle, replacement, exact count), ...])
MUTATIONS = [
    ('M1', 'sign behind the number', 'CONST',
     [('            return sign .. NBSP .. text\n', '            return text .. NBSP .. sign\n', 1)]),
    ('M2', 'no currency sign', 'CONST',
     [('            return sign .. NBSP .. text\n', '            return text\n', 1)]),
    ('M3', 'decimals ignored: always 2', 'CONST',
     [('    local digits = string.format("%." .. decimals .. "f", math.abs(value))\n', '    local digits = string.format("%.2f", math.abs(value))\n', 1)]),
    ('M4', 'no thousands grouping', 'CONST',
     [('    whole = string.reverse((string.gsub(string.reverse(whole), "(%d%d%d)", "%1" .. group)))\n', '', 1)]),
    ('M5', 'leading separator not stripped', 'CONST',
     [('    if string.sub(whole, 1, #group) == group then whole = string.sub(whole, #group + 1) end\n', '', 1)]),
    ('M6', 'decimal point fixed to "."', 'CONST',
     [('    local point = (i18n ~= nil and type(i18n.decimalSeparator) == "string") and i18n.decimalSeparator or "."\n', '    local point = "."\n', 1)]),
    ('M7', 'no pcall around getCurrencySymbol', 'CONST',
     [('        local ok, sign = pcall(i18n.getCurrencySymbol, i18n, true)\n', '        local ok, sign = true, i18n:getCurrencySymbol(true)\n', 1)]),
    ('M8', 'nil value not guarded', 'CONST',
     [('    value = tonumber(value) or 0\n', '', 1)]),
    ('M9', 'minus sign dropped', 'CONST',
     [('    if value < 0 and tonumber(digits) ~= 0 then text = "-" .. text end\n', '', 1)]),
    ('M10', 'minus also on a value that rounds to 0', 'CONST',
     [('    if value < 0 and tonumber(digits) ~= 0 then text = "-" .. text end\n', '    if value < 0 then text = "-" .. text end\n', 1)]),
    ('M11', 'plain fallback writes a dollar sign', 'CONST',
     [('    return text\nend\n', '    return "$" .. text\nend\n', 1)]),
    ('M12', 'HUD chip price with 0 decimals', 'HUD',
     [('        FuelConstants.formatMoney(price, 4) .. "/L")\n', '        FuelConstants.formatMoney(price, 0) .. "/L")\n', 1)]),
    ('M13', 'HUD chip back to the fixed dollar text', 'HUD',
     [('        FuelConstants.formatMoney(price, 4) .. "/L")\n', '        string.format("$%.4f/L", price))\n', 1)]),
    ('M14', 'panel back to the fixed dollar text', 'PANEL',
     [('FuelConstants.formatMoney(price, 4) .. " / L"', 'string.format("$%.4f / L", price)', 1)]),
    ('M15', 'fill flash passes the raw number', 'MGR',
     [('    local ok, text = pcall(string.format, fmt, litres, FuelConstants.formatMoney(cost, 2))\n', '    local ok, text = pcall(string.format, fmt, litres, cost)\n', 1)]),
    ('M16', 'fill flash rounds the cost to whole money', 'MGR',
     [('    local ok, text = pcall(string.format, fmt, litres, FuelConstants.formatMoney(cost, 2))\n', '    local ok, text = pcall(string.format, fmt, litres, FuelConstants.formatMoney(cost, 0))\n', 1)]),
    ('M17', 'fill text guard removed', 'MGR',
     [('    if type(fmt) ~= "string" or fmt == "" or fmt == "fc_notification_fill" or not string.find(fmt, "%%") then\n', '    if fmt == nil then\n', 1)]),
    ('M18', 'fill pcall removed', 'MGR',
     [('    local ok, text = pcall(string.format, fmt, litres, FuelConstants.formatMoney(cost, 2))\n', '    local ok, text = true, string.format(fmt, litres, FuelConstants.formatMoney(cost, 2))\n', 1)]),
    ('M19', 'monthly flash passes the raw price', 'MGR',
     [('    local ok, text = pcall(string.format, fmt, FuelConstants.formatMoney(pe:getDisplayPrice(), 2), pct)\n', '    local ok, text = pcall(string.format, fmt, pe:getDisplayPrice(), pct)\n', 1)]),
    ('M20', 'FuelCostsTestNotif back to the fixed text', 'MGR',
     [('    self.hud:flash(self:_fillText(50, 60) or "Fuelled 50L")\n', '    self.hud:flash("Fuelled 50L, $60.00")\n', 1)]),
    ('M21', 'long currency name (useShort false)', 'CONST',
     [('        local ok, sign = pcall(i18n.getCurrencySymbol, i18n, true)\n', '        local ok, sign = pcall(i18n.getCurrencySymbol, i18n, false)\n', 1)]),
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
