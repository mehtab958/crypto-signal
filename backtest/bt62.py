#!/usr/bin/env python3
"""(bt62) The TikTok 'gold stack' idea on real gold 1m (Dukascopy, 1 Jun - 3 Dec 2026): when flat, open ONE basket (many equal positions = one big lot),
lot grows with the balance (compounding), close the whole basket at a small take profit move, or at a stop move. Spread $0.25 paid per trade.
Inside a 1-minute candle the path is O-L-H-C (green) or O-H-L-C (red); a stop is checked before a take profit when both fit (pessimistic)."""
import json, gzip, sys
from datetime import datetime, timezone
import numpy as np
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = sorted(tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0]))
n = len(m1); T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
days = (T[-1] - T[0]) / 86400 * 5 / 7
print("gold %s -> %s | %d minutes | ~%.0f trading days" % (U(T[0]).date(), U(T[-1]).date(), n, days)); sys.stdout.flush()
def trend15(nn=50):
    bars = B.agg(m1, 15); e = B.ema([b[4] for b in bars], nn); st = [b[0] for b in bars]; out = [1] * n; j = -1
    for k, t in enumerate(T):
        while j + 1 < len(bars) and st[j + 1] + 900 <= t: j += 1
        if j >= nn: out[k] = 1 if bars[j][4] > e[j] else -1
    return out
tr = trend15(); last = [1] + [1 if C[i - 1] >= O[i - 1] else -1 for i in range(1, n)]
rr = np.random.default_rng(62); coin = list(np.where(rr.random(n) < 0.5, 1, -1))
DIRS = {"15m trend": tr, "follow last 1m": last, "fade last 1m": [-x for x in last], "coin flip": coin}
def run(d, tp, sl, risk, start=200.0, spread=0.25, maxlot=100.0, ratio=0.0):
    bal = start; pk = start; mdd = 0.0; w = l = 0; bust = None; i = 0; peak_lot = 0.0
    while i < n - 1:
        s = d[i]; e = O[i + 1]
        if ratio > 0: lot = bal * ratio
        else: lot = bal * risk / ((sl + spread) * 100.0)
        lot = min(maxlot, max(0.01, int(lot * 100) / 100.0)); peak_lot = max(peak_lot, lot)
        j = i + 1; res = None
        while j < n:
            path = (L[j], H[j]) if C[j] >= O[j] else (H[j], L[j])
            for px in ((O[j],) if j == i + 1 else ()) + path + (C[j],):
                mv = (px - e) * s
                if mv >= tp + spread: res = tp; break
                if sl > 0 and mv <= -sl: res = -sl - spread; break
                if sl <= 0 and bal + (mv - spread) * lot * 100.0 <= 0: res = (-bal / (lot * 100.0)) + 0.0; break
            if res is not None: break
            j += 1
            if j - i > 3000: break
        if res is None: res = (C[min(j, n - 1)] - e) * s - spread
        if res == tp: res = tp - spread * 0.0
        pnl = res * lot * 100.0
        if sl <= 0 and bal + pnl <= 0: bal = 0; bust = T[min(j, n - 1)]; break
        bal += pnl; w += pnl > 0; l += pnl <= 0
        pk = max(pk, bal); mdd = max(mdd, 1 - bal / pk)
        if bal <= 1.0: bust = T[min(j, n - 1)]; break
        i = j
    return bal, bust, w, l, mdd, peak_lot
def show(lbl, r, start=200.0):
    bal, bust, w, l, mdd, pl = r; tot = w + l
    print("  %-44s %s | trades %5d  win %4.1f%% | worst drop %3.0f%% | biggest lot %.2f" % (lbl, ("BUST %s" % U(bust).strftime("%d %b")) if bust else "$%.0f -> $%.0f" % (start, bal), tot, 100.0 * w / max(1, tot), 100 * mdd, pl)); sys.stdout.flush()
print("\n== A. Like the video: NO stop, lot = 1/1300 of balance (e.g. 7.7 lots on $10,000), take profit $1 / $2 / $3 ==")
for nm in ("15m trend", "follow last 1m", "coin flip"):
    for tp in (1.0, 2.0, 3.0): show("%s, TP $%.0f, no stop" % (nm, tp), run(DIRS[nm], tp, 0.0, 0.0, ratio=1 / 1300.0))
print("\n== B. With a stop: risk % of balance on each stop, compounding ==")
for nm in DIRS:
    for tp, sl in ((1.0, 3.0), (2.0, 4.0), (3.0, 3.0), (1.0, 10.0)):
        for rk in (0.02, 0.10):
            show("%s TP%.0f SL%.0f risk %d%%" % (nm, tp, sl, rk * 100), run(DIRS[nm], tp, sl, rk))
