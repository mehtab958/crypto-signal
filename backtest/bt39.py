#!/usr/bin/env python3
"""(bt39) ONE TRADE EVERY HOUR on 6 months of real gold 1m. At the open of every hour a market trade:
  trend : 15m + 1h EMA 50 agree (skip the hour if they disagree)
  h1    : 1h EMA 50 side only (always has a direction)
  last  : same way as the last closed 1-hour candle
  fade  : against the last closed 1-hour candle
  coin  : coin flip (luck baseline)
SL = k x ATR(14) of 1-hour candles, TP = R x SL, max hold 4 h, at most 3 hourly trades open at once.
Hours: all, or London+NY only (07-17 UTC). Cost $0.30 per oz. Results in R (1R = the stop) and $ per 0.01 lot.
Walk-forward thirds P1/P2/P3."""
import json, gzip, random, sys
from datetime import datetime, timezone
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
idx = {t: k for k, t in enumerate(T)}
t0, t1 = T[0], T[-1]
edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)

def walk(k0, s, e, sl, tp, end):
    for j in range(k0, end):
        path = (O[j], L[j], H[j], C[j]) if C[j] >= O[j] else (O[j], H[j], L[j], C[j])
        for q, (a, b) in enumerate(zip(path, path[1:])):
            if s > 0:
                if q == 0 and (a <= sl or a >= tp): return a - e, j
                if b < a and b <= sl: return sl - e, j
                if b > a and b >= tp: return tp - e, j
            else:
                if q == 0 and (a >= sl or a <= tp): return e - a, j
                if b > a and b >= sl: return e - sl, j
                if b < a and b <= tp: return e - tp, j
    return (C[end - 1] - e) * s, end - 1

h1b = B.agg(m1, 60); m15b = B.agg(m1, 15)
starts = [k for k in range(n1) if T[k] % 3600 == 0 and k > 3000]
ts = [T[k] for k in starts]
tr15 = B.htf_trend(m15b, ts); tr60 = B.htf_trend(h1b, ts)
# last closed 1h candle and ATR(14) of 1h candles at each hour start
h1t = [b[0] for b in h1b]; pos = {t: i for i, t in enumerate(h1t)}
TRh = [0.0] + [max(h1b[i][2] - h1b[i][3], abs(h1b[i][2] - h1b[i - 1][4]), abs(h1b[i][3] - h1b[i - 1][4])) for i in range(1, len(h1b))]
info = []
for k, t, a15, a60 in zip(starts, ts, tr15, tr60):
    i = pos.get(t - 3600)
    if i is None or i < 15: info.append(None); continue
    atr = sum(TRh[i - 13:i + 1]) / 14
    lastdir = 1 if h1b[i][4] > h1b[i][1] else (-1 if h1b[i][4] < h1b[i][1] else 0)
    info.append((atr, a15, a60, lastdir))
print("gold %s -> %s, %d hour starts" % (U(t0).date(), U(t1).date(), len(starts))); sys.stdout.flush()

rng = random.Random(3)
coins = [rng.choice((1, -1)) for _ in starts]
rows = []
for mode in ("trend", "h1", "last", "fade", "coin"):
    for ln in (0, 1):
        for ks in (0.5, 1.0, 1.5):
            for R in (1.0, 1.5, 2.0):
                openx = []; per = [[0, 0.0] for _ in range(3)]; n = w = 0; totR = usd = 0.0
                for k, t, inf, cn in zip(starts, ts, info, coins):
                    if inf is None: continue
                    atr, a15, a60, ld = inf
                    if ln and not (7 <= U(t).hour < 17): continue
                    if mode == "trend": s = a15 if a15 == a60 else 0
                    elif mode == "h1": s = a60
                    elif mode == "last": s = ld
                    elif mode == "fade": s = -ld
                    else: s = cn
                    if s == 0 or atr <= 0: continue
                    openx = [x for x in openx if x > t]
                    if len(openx) >= 3: continue
                    e = O[k]; S = ks * atr
                    pnl, j = walk(k, s, e, e - s * S, e + s * R * S, min(n1, k + 240))
                    openx.append(T[j]); pnl -= 0.30
                    r = pnl / S; n += 1; w += r > 0; totR += r; usd += pnl
                    p = per[period(t)]; p[0] += 1; p[1] += r
                rows.append((mode, ln, ks, R, n, w, totR, usd, per))
    sys.stdout.flush()

for mode in ("trend", "h1", "last", "fade", "coin"):
    rr = [x for x in rows if x[0] == mode]
    posn = sum(1 for x in rr if x[6] > 0); allp = sum(1 for x in rr if all(p[1] > 0 for p in x[8]))
    rr.sort(key=lambda x: -x[6])
    print("\n%-6s settings in profit %2d of %d | profit in all 3 periods %2d" % (mode, posn, len(rr), allp))
    for mode_, ln, ks, R, n, w, totR, usd, per in rr[:3]:
        print("   hours %-3s SL %.1fxATR(1h) TP %.1fx: %4d trades (%.1f/day) won %2d%% total %+6.1fR (%+7.1f $ per 0.01 lot) | P1 %+5.1fR P2 %+5.1fR P3 %+5.1fR" % (
            "LN" if ln else "all", ks, R, n, n / 130.0, round(100 * w / max(1, n)), totR, usd, per[0][1], per[1][1], per[2][1]))
