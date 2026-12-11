"""Reference model of the FuelCosts monthly diesel price model (issue #35).
It prints the statistics that FC-price-model-stats_test.lua checks, plus
game-only checks, and it made test_vector.txt.
Usage: python3 -I simulate.py [years] [seed] [NAME=value ...]"""
import sys, os, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stats_common import monthly_stats, pct, TANK_FEE

# ---- model constants (the same values as src/config/Constants.lua) ----
SEASON = {"spring": 0.03, "summer": 0.00, "autumn": 0.02, "winter": -0.05}
A_TREND = 0.45        # trend persistence per month
SIGMA = 0.018         # trend shock sd per month (log units)
KAPPA = 0.12          # pull back to normal per month
EVENT_P = 0.20        # chance per month that an event starts, when the gate is open
EVENT_GATE = 0.5      # gate open: no event is building and every event is under half its peak
EVENT_MIN, EVENT_MAX = 0.15, 0.35   # peak size, fraction of the price
EVENT_UP_SHARE = 0.5
BUILD_MIN, BUILD_MAX = 2, 4         # whole months to reach the peak
FADE_HALF = 4.0       # months, half-life of the fade after the peak
EVENT_END = 0.05      # an event is dropped when its shape is under this
CLAMP_LO, CLAMP_HI = 0.60, 1.80     # safety bound on price / normal
VOL_W = {"none": 0.0, "low": 0.5, "normal": 1.0, "high": 1.25}
# game period 1..12 -> season (period 1 = early spring; the engine gives the season)
PERIOD_SEASON = ["spring"] * 3 + ["summer"] * 3 + ["autumn"] * 3 + ["winter"] * 3


class Rng:
    """Park-Miller minimal standard generator, exact in doubles (Lua 5.1 numbers)."""
    M = 2147483647

    def __init__(self, seed):
        self.s = seed % self.M or 1

    def u(self):
        self.s = (self.s * 16807) % self.M
        return self.s / self.M          # in (0, 1)


class Model:
    def __init__(self, seed):
        self.rng = Rng(seed)
        self.x = 0.0
        self.v = 0.0
        self.events = []   # [signed magnitude, build months, age in months]
        self.clamped = False

    @staticmethod
    def shape(build, age):
        if age <= build:
            return age / build
        return 0.5 ** ((age - build) / FADE_HALF)

    def step(self):
        """One game month. Always exactly 6 draws, in this order."""
        u1, u2, u_start, u_mag, u_sign, u_build = (self.rng.u() for _ in range(6))
        z = math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
        self.v = A_TREND * self.v + SIGMA * z
        self.x = (1 - KAPPA) * self.x + self.v
        keep = []
        for ev in self.events:
            ev[2] += 1
            if ev[2] <= ev[1] or self.shape(ev[1], ev[2]) >= EVENT_END:
                keep.append(ev)
        self.events = keep
        gate = all(e[2] > e[1] and self.shape(e[1], e[2]) < EVENT_GATE for e in self.events)
        if gate and u_start < EVENT_P:
            mag = EVENT_MIN + u_mag * (EVENT_MAX - EVENT_MIN)
            sign = 1 if u_sign < EVENT_UP_SHARE else -1
            build = BUILD_MIN + min(int(u_build * (BUILD_MAX - BUILD_MIN + 1)), BUILD_MAX - BUILD_MIN)
            self.events.append([sign * mag, build, 1])

    def factor(self, period, vol_w=1.0, season_on=True, events_on=True):
        """Price over normal for this month. Settings only weight; they never change state."""
        f = math.exp(vol_w * self.x)
        if events_on:
            for m, b, age in self.events:
                f *= 1 + vol_w * m * self.shape(b, age)
        if season_on:
            f *= 1 + SEASON[PERIOD_SEASON[period - 1]]
        c = min(CLAMP_HI, max(CLAMP_LO, f))
        self.clamped = c != f
        return c


def run(years, seed, burn=120, **kw):
    m = Model(seed)
    for _ in range(burn):   # burn-in so the start state does not matter for statistics
        m.step()
    lvl, per, evs, clamps = [], [], [], 0
    for k in range(years * 12):
        m.step()
        p = k % 12 + 1
        lvl.append(m.factor(p, **kw))
        clamps += m.clamped
        per.append(p)
        evs.append([e[:] for e in m.events])
    return lvl, per, evs, clamps


class MonthCounter:
    """The month rule. No year field is used.
    init: remember the calendar, take no step.
    poll: if the monotonic day went back, resync with 0 steps;
          else n = (period - lastPeriod) mod 12."""

    def __init__(self, period, mono):
        self.last_period, self.last_mono = period, mono

    def poll(self, period, mono):
        if mono < self.last_mono:
            n = 0
        else:
            n = (period - self.last_period) % 12
        self.last_period, self.last_mono = period, mono
        return n


def day_driven(seed, dpp, years, skip_at=None, frames=None):
    """Drive the model the way the mod would: poll the calendar, step n times.
    Monthly prices are keyed by the absolute month (test bookkeeping only).
    skip_at: a day on which time jumps 3 months at once (sleep / time set).
    frames: optional list of (period, mono) polls that replace the day loop."""
    m = Model(seed)
    prices = {}
    day = 0
    mc = MonthCounter(1, 0)
    total_days = years * 12 * dpp
    while day < total_days:
        period, mono = (day // dpp) % 12 + 1, day
        for _ in range(mc.poll(period, mono)):
            m.step()
        prices[day // dpp] = round(m.factor(period), 12)
        day += 1
        if skip_at is not None and day == skip_at:
            day += 3 * dpp   # jump 3 months
    return prices


def counter_cases():
    """Edge cases of the month rule."""
    out = {}
    mc = MonthCounter(12, 100)
    out["12 to 1, year changes in a later frame"] = [mc.poll(1, 101), mc.poll(1, 101), mc.poll(1, 102)]
    mc = MonthCounter(5, 50)
    out["period goes back (time set back)"] = [mc.poll(4, 40), mc.poll(5, 41)]
    mc = MonthCounter(6, 10)
    out["first poll after init"] = [mc.poll(6, 10)]
    mc = MonthCounter(2, 10)
    out["3 months in one frame"] = [mc.poll(5, 13)]
    mc = MonthCounter(2, 10)
    out["exactly 12 months in one frame (dev tool)"] = [mc.poll(2, 22)]
    return out


def old_model_mean(dpp, years, seed=1):
    """Today's FuelPriceEngine at default settings (Low volatility = +-3%/day,
    shocks on, Realistic difficulty, base 1.20, season clamp-only). Returns the
    mean price over the vanilla 1.50 and the share of days at a clamp."""
    import random
    r = random.Random(seed)
    seas = {0: 0.97, 1: 1.00, 2: 1.05, 3: 1.10}
    base, price = 1.20, 1.20
    shock, mag, left = False, 0.0, 0
    tot, n, pinned = 0.0, 0, 0
    for d in range(years * 12 * dpp):
        price *= 1 + (r.random() * 2 - 1) * 0.03
        season = (d // (3 * dpp)) % 4
        if shock:
            left -= 1
            if left <= 0:
                shock = False
        elif r.random() < 0.03:
            mg = 0.15 + r.random() * 0.20
            mag = mg if r.random() > 0.5 else -mg
            left = 3 + int(r.random() * 5)
            shock = True
        if shock:
            price *= 1 + mag
        eb = base * seas[season]
        price = max(eb * 0.5, min(eb * 2.5, price))
        pinned += price in (eb * 0.5, eb * 2.5)
        tot += price
        n += 1
    return tot / n / 1.50, pinned / n


def main():
    years = int(sys.argv[1]) if len(sys.argv) > 1 else 2000
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 12345
    for a in sys.argv[3:]:
        k, v = a.split("=")
        globals()[k] = int(v) if isinstance(globals()[k], int) else float(v)
    lvl, per, evs, clamps = run(years, seed)
    dev = [math.log(x) for x in lvl]
    cal = [(p + 1) % 12 + 1 for p in per]   # period 1 -> March
    for k, v in monthly_stats(lvl, dev, cal, years).items():
        print(f"{k}: {v}")
    print(f"clamp_hit_%: {100 * clamps / len(lvl):.2f}")
    l3, _, _, _ = run(years, seed, season_on=False)
    ch = [math.log(l3[i] / l3[i - 1]) for i in range(1, len(l3))]
    print(f"season_off: monthly sd {100 * math.sqrt(sum(c * c for c in ch) / len(ch)):.2f}%",
          f"median_abs {100 * pct([abs(c) for c in ch], 50):.2f}%")
    print(f"mean_price_over_normal: {sum(lvl) / len(lvl):.3f}")
    acc = {}
    for x, p in zip(lvl, per):
        acc.setdefault((p - 1) // 3, []).append(x)
    print("mean_level_by_season (spring,summer,autumn,winter):",
          tuple(round(sum(v) / len(v), 3) for _, v in sorted(acc.items())))
    starts = sum(1 for k in range(len(evs)) for e in evs[k] if e[2] == 1)
    print(f"events_started_per_year: {starts / years:.2f}")

    def gain(k):
        return 1 - TANK_FEE * lvl[k] / (sum(lvl[k + 1:k + 13]) / 12)
    g = [gain(k) for k in range(len(evs) - 12) for e in evs[k] if e[0] < 0 and e[2] == e[1]]
    print("stock_gain_down_event_low_p10_p25_p50_p75_p90_%:",
          tuple(round(100 * pct(g, q), 1) for q in (10, 25, 50, 75, 90)))
    gb = [gain(k) for k in range(len(evs) - 12) for e in evs[k] if e[0] <= -0.25 and e[2] == e[1]]
    print("stock_gain_down_event>=25%_low_p10_p25_p50_p75_p90_%:",
          tuple(round(100 * pct(gb, q), 1) for q in (10, 25, 50, 75, 90)))
    g2 = [gain(k) for k in range(len(lvl) - 12) if lvl[k] <= 0.88]
    print("stock_rule_buy_when_<=0.88: p10_p50_p90_%",
          tuple(round(100 * pct(g2, q), 1) for q in (10, 50, 90)),
          "months_%", round(100 * len(g2) / len(lvl), 1),
          "losing_%", round(100 * sum(x < 0 for x in g2) / len(g2), 1))
    gw = [gain(k) for k in range(len(lvl) - 12) if per[k] == 12]
    print("stock_end_of_winter_own_tank_p10_p50_p90_%:", tuple(round(100 * pct(gw, q), 1) for q in (10, 50, 90)))
    gv = [1 - lvl[k] / lvl[k + 1] for k in range(len(lvl) - 1) if per[k] == 12]
    print("vehicle_fill_last_winter_vs_first_spring_month_p50_%:", round(100 * pct(gv, 50), 1))
    W = {1: .10, 2: .12, 3: .13, 4: .08, 5: .08, 6: .09, 7: .12, 8: .12, 9: .09, 10: .03, 11: .02, 12: .02}
    bills = [sum(W[p] * lvl[y * 12 + p - 1] for p in range(1, 13)) for y in range(years)]
    print("year_bill_over_vanilla_p5_p50_p95:", tuple(round(pct(bills, q), 3) for q in (5, 50, 95)),
          "mean", round(sum(bills) / len(bills), 3))
    for name in ("none", "low", "high"):
        l2, _, _, c2 = run(years, seed, vol_w=VOL_W[name])
        ch = [math.log(l2[i] / l2[i - 1]) for i in range(1, len(l2))]
        sd = math.sqrt(sum(c * c for c in ch) / len(ch))
        print(f"movement {name}: monthly sd {100 * sd:.2f}%  p5-p95 {pct(l2, 5):.3f}-{pct(l2, 95):.3f}  clamp {100 * c2 / len(l2):.2f}%")
    l2, _, _, _ = run(years, seed, events_on=False)
    print(f"events off: p5-p95 {pct(l2, 5):.3f}-{pct(l2, 95):.3f}")
    # days per month invariance and time skip
    ref = day_driven(seed, 1, 5)
    for dpp in (3, 15, 28):
        print(f"dpp {dpp}: same monthly prices as dpp 1 over 5 years:", day_driven(seed, dpp, 5) == ref)
    sk = day_driven(seed, 10, 5, skip_at=25)
    print("3-month skip: prices after the skip equal the no-skip path:",
          all(sk[k] == ref[k] for k in sk if k >= 6), "| months missing during skip:", sorted(set(ref) - set(sk)))
    for k, v in counter_cases().items():
        print(f"month rule, {k}: steps {v}")
    # single-player toggle strategies against the yearly bill (usage weighted)
    l_off, _, _, _ = run(years, seed, events_on=False)
    def bill(series):
        return sum(W[p] * series[y * 12 + p - 1] for y in range(years) for p in range(1, 13)) / years
    base = bill(lvl)
    print(f"toggle: events off whenever that is cheaper: bill {bill([min(a, b) for a, b in zip(lvl, l_off)]) / base:.3f} of honest play")
    print(f"toggle: mod off whenever price is over the map price: bill {bill([min(a, 1.0) for a in lvl]) / base:.3f} of honest play")
    print(f"for scale: difficulty Simple pays {0.6:.3f} of Realistic at all times")
    # test vector: seed 12345, x = v = 0, no events, no burn-in, periods 1..12, Normal, all parts on
    tv = Model(12345)
    r = Rng(12345)
    print("test vector: first 6 draws:", [f"{r.u():.12f}" for _ in range(6)])
    vec = []
    for k in range(24):
        tv.step()
        vec.append(f"{tv.factor(k % 12 + 1):.12f}")
    print("test vector: F months 1..24 (period 1 first):", vec)
    print("test vector: x, v, events after 24 months:", f"{tv.x:.12f}", f"{tv.v:.12f}", tv.events)
    for dpp in (1, 28):
        mo, pin = old_model_mean(dpp, 200)
        print(f"today's code dpp {dpp}: mean price over vanilla {mo:.3f}, days at a clamp {100 * pin:.1f}%")


if __name__ == "__main__":
    main()
