#!/usr/bin/env python3
"""(bt38) NEWS trading on 6 months of real gold 1m (Dukascopy, from gold-180).
A) Straddle at US news times: 60 s before 08:30 and 10:00 New York time (weekdays, when CPI, NFP, retail sales, PPI,
   jobless claims, ISM, consumer confidence etc. come out): buy stop at price + D, sell stop at price - D; the first one
   hit wins, the other is cancelled; not hit within 10 minutes -> cancelled. SL = S, TP = R x S. Max hold 2 h.
   CONTROL: the same straddle at normal times (07:45, 11:30, 13:15 New York) to see whether news times are special.
B) Spike catcher (no calendar): a 1-minute candle with range > K x ATR(14) and body >= 60% of range -> trade its
   direction (follow) or against it (fade) at the next open. SL = m x spike range, TP = R x SL. Max hold 2 h.
   Luck check: same entries, coin-flip direction.
Costs: $0.60 per oz per trade for straddles (spread widens + slippage on news), $0.40 for spikes. 0.01 lot = 1 oz.
Results in R (1R = the stop) -> with 2% risk per trade, 1R = 2% of the balance. Walk-forward thirds P1/P2/P3."""
import json, gzip, random, sys
from datetime import datetime, timezone, timedelta, date
from zoneinfo import ZoneInfo
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
ET = ZoneInfo("America/New_York")
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
idx = {t: k for k, t in enumerate(T)}
t0, t1 = T[0], T[-1]
edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)
print("gold 1m %d candles %s -> %s" % (n1, U(t0).date(), U(t1).date())); sys.stdout.flush()

def walk(k0, s, e, sl, tp, end, pending=None, expire=None):
    """pending=(buy, sell): straddle not yet triggered. Returns (pnl per oz, exit index, side, entry) or None."""
    state = 0 if pending else 1
    for j in range(k0, end):
        if state == 0 and j - k0 > expire: return None
        path = (O[j], L[j], H[j], C[j]) if C[j] >= O[j] else (O[j], H[j], L[j], C[j])
        for q, (a, b) in enumerate(zip(path, path[1:])):
            p = a
            if state == 0:
                buy, sell, S, R = pending
                if q == 0 and p >= buy: s, e = 1, p
                elif q == 0 and p <= sell: s, e = -1, p
                elif b > p and b >= buy and p < buy: s, e, p = 1, buy, buy
                elif b < p and b <= sell and p > sell: s, e, p = -1, sell, sell
                else: continue
                state = 1; sl = e - s * S; tp = e + s * R * S
            if s > 0:
                if q == 0 and p <= sl: return p - e, j, s, e
                if q == 0 and p >= tp: return p - e, j, s, e
                if b < p and b <= sl: return sl - e, j, s, e
                if b > p and b >= tp: return tp - e, j, s, e
            else:
                if q == 0 and p >= sl: return e - p, j, s, e
                if q == 0 and p <= tp: return e - p, j, s, e
                if b > p and b >= sl: return e - sl, j, s, e
                if b < p and b <= tp: return e - tp, j, s, e
    if state == 0: return None
    return (C[end - 1] - e) * s, end - 1, s, e

# ---------------- A) straddle at news times vs normal times
days = sorted({U(t).date() for t in T})
def event_index(hh, mm):
    out = []
    for d in days:
        if d.weekday() >= 5: continue
        tl = datetime(d.year, d.month, d.day, hh, mm, tzinfo=ET)
        k = idx.get(int(tl.timestamp()) - 60)
        if k is not None: out.append(k)
    return out
NEWS = {"08:30 NY": event_index(8, 30), "10:00 NY": event_index(10, 0)}
CTRL = {"07:45 NY": event_index(7, 45), "11:30 NY": event_index(11, 30), "13:15 NY": event_index(13, 15)}
COST_N = 0.60
def straddle_set(ks, D, S, R):
    res = []
    for k in ks:
        r = walk(k, 0, 0, 0, 0, min(n1, k + 120), pending=(O[k] + D, O[k] - D, S, R), expire=11)
        if r is None: continue
        pnl, j, s, e = r
        res.append((T[k], (pnl - COST_N) / S, pnl - COST_N))
    return res
def summ(res):
    per = [[0, 0.0] for _ in range(3)]
    for t, r, usd in res: p = per[period(t)]; p[0] += 1; p[1] += r
    n = len(res); w = sum(1 for x in res if x[1] > 0)
    return n, w, sum(x[1] for x in res), sum(x[2] for x in res), per
grid = [(D, S, R) for D in (1.0, 2.0, 3.0) for S in (2.0, 3.0, 5.0) for R in (1.0, 1.5, 2.0, 3.0)]
print("\nA) STRADDLE (buy stop + sell stop +-D around the price 60 s before), %d settings per time" % len(grid))
best = {}
for label, ks in list(NEWS.items()) + list(CTRL.items()):
    rows = []
    for D, S, R in grid:
        n, w, totR, usd, per = summ(straddle_set(ks, D, S, R))
        rows.append((totR, D, S, R, n, w, usd, per))
    pos = sum(1 for x in rows if x[0] > 0)
    allthirds = sum(1 for x in rows if all(p[1] > 0 and p[0] >= 5 for p in x[7]))
    rows.sort(key=lambda x: -x[0])
    tag = "NEWS   " if label in NEWS else "control"
    print("  %s %s: %3d events | settings in profit %2d of %d | profit in all 3 periods %2d" % (tag, label, len(ks), pos, len(rows), allthirds))
    for totR, D, S, R, n, w, usd, per in rows[:3]:
        print("        D %.1f SL %.1f TP %.1fx: %3d trades won %2d%% total %+6.1fR (%+7.1f $ per 0.01 lot) | P1 %+5.1fR P2 %+5.1fR P3 %+5.1fR" % (
            D, S, R, n, round(100 * w / max(1, n)), totR, usd, per[0][1], per[1][1], per[2][1]))
    best[label] = rows[0]
    sys.stdout.flush()

# ---------------- B) spike catcher
TR = [0.0] + [max(H[k] - L[k], abs(H[k] - C[k - 1]), abs(L[k] - C[k - 1])) for k in range(1, n1)]
ATR = [0.0] * n1; acc = 0.0
for k in range(n1):
    acc += TR[k]
    if k >= 14: acc -= TR[k - 14]
    ATR[k] = acc / 14 if k >= 14 else 0.0
COST_S = 0.40
rng = random.Random(5)
print("\nB) SPIKE CATCHER (1-minute candle > K x ATR, strong body), one trade at a time")
srows = []
for K in (3.0, 4.0, 6.0):
    spikes = []
    for k in range(15, n1 - 2):
        a = ATR[k - 1]; rg = H[k] - L[k]
        if a <= 0 or rg < K * a or abs(C[k] - O[k]) < 0.6 * rg: continue
        if T[k + 1] - T[k] > 120: continue
        spikes.append((k, 1 if C[k] > O[k] else -1, rg, rng.choice((1, -1))))
    for m in (0.5, 1.0):
        for R in (1.0, 1.5, 2.0):
            for mode in ("follow", "fade", "coin"):
                busy = 0; res = []
                for k, s, rg, coin in spikes:
                    if T[k] < busy: continue
                    d = s if mode == "follow" else (-s if mode == "fade" else coin)
                    e = O[k + 1]; S = m * rg
                    r = walk(k + 1, d, e, e - d * S, e + d * R * S, min(n1, k + 121))
                    pnl, j, _, _ = r; busy = T[j] + 60
                    res.append((T[k], (pnl - COST_S) / S, pnl - COST_S))
                n, w, totR, usd, per = summ(res)
                srows.append((mode, K, m, R, n, w, totR, usd, per))
    print("  K %.0f: %d spikes (%.1f a day)" % (K, len(spikes), len(spikes) / len(days))); sys.stdout.flush()
for mode in ("follow", "fade", "coin"):
    rr = [x for x in srows if x[0] == mode]
    pos = sum(1 for x in rr if x[6] > 0); allp = sum(1 for x in rr if all(p[1] > 0 and p[0] >= 5 for p in x[8]))
    rr.sort(key=lambda x: -x[6])
    print("  %-6s settings in profit %2d of %d | profit in all 3 periods %2d" % (mode, pos, len(rr), allp))
    for mode_, K, m, R, n, w, totR, usd, per in rr[:2]:
        print("        K %.0f SL %.1fx spike TP %.1fx: %4d trades won %2d%% total %+6.1fR (%+7.1f $ per 0.01 lot) | P1 %+5.1fR P2 %+5.1fR P3 %+5.1fR" % (
            K, m, R, n, round(100 * w / max(1, n)), totR, usd, per[0][1], per[1][1], per[2][1]))

# ---------------- what the best news straddle would mean for a 5,000-cent account at 2% risk
print("\nIf the best 08:30 NY straddle were real: 2% risk per trade (100 cents on 5,000):")
totR, D, S, R, n, w, usd, per = best["08:30 NY"]
print("  %d trades in %d weekdays -> total %+.1fR = %+.0f cents over 6 months (%.1f cents a weekday)" % (
    n, sum(1 for d in days if d.weekday() < 5), totR, totR * 100, totR * 100 / max(1, sum(1 for d in days if d.weekday() < 5))))
