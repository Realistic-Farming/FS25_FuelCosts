"""Shared statistics for real and simulated monthly diesel prices."""
import math

TANK_FEE = 1.10  # own-tank purchase multiple (measured in game on development 0cf89f9)


def pct(xs, q):
    ys = sorted(xs)
    if not ys:
        return float("nan")
    k = (len(ys) - 1) * q / 100.0
    f = math.floor(k)
    c = min(f + 1, len(ys) - 1)
    return ys[f] + (ys[c] - ys[f]) * (k - f)


def acf(xs, lag):
    n = len(xs)
    m = sum(xs) / n
    v = sum((x - m) ** 2 for x in xs)
    return sum((xs[i] - m) * (xs[i + lag] - m) for i in range(n - lag)) / v


def season_of_cal_month(m):
    # northern hemisphere calendar month -> season (game periods 1-3 = Mar-May)
    return {3: "spring", 4: "spring", 5: "spring", 6: "summer", 7: "summer", 8: "summer",
            9: "autumn", 10: "autumn", 11: "autumn", 12: "winter", 1: "winter", 2: "winter"}[m]


def big_moves(lp, thresh=math.log(1.15), gap=6):
    """3-month log moves beyond +-15%, counted at least `gap` months apart."""
    ups = downs = 0
    last = -10 ** 9
    for i in range(3, len(lp)):
        d = lp[i] - lp[i - 3]
        if abs(d) >= thresh and i - last >= gap:
            last = i
            if d > 0:
                ups += 1
            else:
                downs += 1
    return ups, downs


def monthly_stats(price, dev, cal_month, years_label):
    """price: monthly price; dev: log deviation from 'normal';
    cal_month: 1..12 calendar month (game: period 1 = March)."""
    lp = [math.log(p) for p in price]
    ch = [lp[i] - lp[i - 1] for i in range(1, len(lp))]
    m = sum(ch) / len(ch)
    sd = math.sqrt(sum((c - m) ** 2 for c in ch) / (len(ch) - 1))
    absch = [abs(c) for c in ch]
    out = {}
    out["monthly_change_sd_%"] = round(100 * sd, 2)
    out["monthly_change_median_abs_%"] = round(100 * pct(absch, 50), 2)
    out["monthly_change_p90_abs_%"] = round(100 * pct(absch, 90), 2)
    out["monthly_change_max_up_%"] = round(100 * (math.exp(max(ch)) - 1), 1)
    out["monthly_change_max_down_%"] = round(100 * (math.exp(min(ch)) - 1), 1)
    out["acf_changes_lag1_2_3"] = tuple(round(acf(ch, k), 2) for k in (1, 2, 3))
    lvl = [math.exp(d) for d in dev]
    out["price_over_normal_p5_p50_p95"] = tuple(round(pct(lvl, q), 3) for q in (5, 50, 95))
    out["price_over_normal_min_max"] = (round(min(lvl), 3), round(max(lvl), 3))
    r1 = acf(dev, 1)
    out["dev_acf_lag1"] = round(r1, 3)
    out["dev_halflife_months"] = round(math.log(0.5) / math.log(r1), 1) if 0 < r1 < 1 else None
    r12 = acf(dev, 12)
    out["dev_acf_lag12"] = round(r12, 3)
    u, d = big_moves(lp)
    yrs = years_label
    out["big_3m_moves_per_year_up_down"] = (round(u / yrs, 2), round(d / yrs, 2), round((u + d) / yrs, 2))
    # within-year range on the level over normal, game-year blocks starting at March
    rngs = []
    start = next(i for i, c in enumerate(cal_month) if c == 3)
    for i in range(start, len(lvl) - 11, 12):
        blk = lvl[i:i + 12]
        rngs.append(max(blk) / min(blk) - 1)
    out["within_year_range_median_p90_%"] = (round(100 * pct(rngs, 50), 1), round(100 * pct(rngs, 90), 1))
    # season shape: mean of (dev - centred 12-month mean of dev)
    acc = {}
    for i in range(6, len(dev) - 6):
        c12 = (0.5 * dev[i - 6] + sum(dev[i - 5:i + 6]) + 0.5 * dev[i + 6]) / 12
        acc.setdefault(season_of_cal_month(cal_month[i]), []).append(dev[i] - c12)
    out["season_mean_%"] = {k: round(100 * sum(v) / len(v), 1) for k, v in sorted(acc.items())}
    # stockpiling: buy into own tank (x1.10) at month t, use evenly over t+1..t+12
    # bought at the station (x1.00). gain > 0 means the tank purchase was cheaper.
    gains = []
    for t in range(len(lvl) - 12):
        later = sum(lvl[t + 1:t + 13]) / 12
        gains.append(1 - TANK_FEE * lvl[t] / later)
    out["stock_gain_all_months_p50_p90_max_%"] = (round(100 * pct(gains, 50), 1),
                                                  round(100 * pct(gains, 90), 1),
                                                  round(100 * max(gains), 1))
    out["stock_share_months_gain>0_%"] = round(100 * sum(g > 0 for g in gains) / len(gains), 1)
    # hindsight best buy month in each game year (the 'good call')
    best = []
    for i in range(start, len(lvl) - 23, 12):
        blk = range(i, i + 12)
        t = min(blk, key=lambda j: lvl[j])
        best.append(gains[t])
    out["stock_gain_best_month_each_year_p25_p50_p75_%"] = tuple(round(100 * pct(best, q), 1) for q in (25, 50, 75))
    # same for station-to-station (vehicle tanks, no fee)
    g0 = []
    for i in range(start, len(lvl) - 23, 12):
        t = min(range(i, i + 12), key=lambda j: lvl[j])
        g0.append(1 - lvl[t] / (sum(lvl[t + 1:t + 13]) / 12))
    out["no_fee_gain_best_month_each_year_p50_%"] = round(100 * pct(g0, 50), 1)
    return out
