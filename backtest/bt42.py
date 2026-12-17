#!/usr/bin/env python3
"""(bt42) AUCTION ACCEPTANCE (the TradingView indicator's rules) on 6 months of gold and Bitcoin 1m.
Value = the previous UTC day's volume profile (40 rows, 70% value area) -> VAH, VAL, POC.
On 5m or 15m closes:
  ACC  : N closes in a row above VAH (accepted) -> first pullback with low <= VAH + 0.15 ATR and close > VAH -> BUY,
         SL = that candle's low - 0.2 ATR, TP = VAH + value-area width. Mirror below VAL -> SELL.
  REJ  : high > VAH and close back below VAH before acceptance (failed auction) -> SELL, SL = high + 0.2 ATR, TP = POC.
         Mirror below VAL -> BUY. (Skipped if the entry is already past the POC.)
Stops at least 0.5 ATR away. One signal of each kind per day. Entry at the next 1m open, max hold 12 h.
Costs: gold $0.30 per oz, BTC 0.04% of price. Results in R (1R = the stop) and $ per 0.01 lot (gold 1 oz, BTC 0.01 BTC).
Luck check: same entries, same stop/target distances, coin-flip direction."""
import json, gzip, random, sys, os
from datetime import datetime, timezone
import backtest as B, bt2

U = lambda t: datetime.fromtimestamp(t, timezone.utc)

def load(sym):
    if sym == "gold":
        m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
    else:
        m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
    m1.sort(); return m1

def profile(bars, rows=40, pct=70.0):
    hi = max(b[2] for b in bars); lo = min(b[3] for b in bars)
    if hi <= lo: return None
    st = (hi - lo) / rows; prof = [0.0] * rows
    for b in bars:
        v = b[5] if b[5] > 0 else 1.0
        r0 = max(0, min(rows - 1, int((b[3] - lo) / st))); r1 = max(0, min(rows - 1, int((b[2] - lo) / st)))
        sh = v / (r1 - r0 + 1)
        for r in range(r0, r1 + 1): prof[r] += sh
    tot = sum(prof); pr = max(range(rows), key=lambda r: prof[r]); up = dn = pr; acc = prof[pr]
    while acc < tot * pct / 100 and (up < rows - 1 or dn > 0):
        vu = prof[up + 1] if up < rows - 1 else -1.0; vd = prof[dn - 1] if dn > 0 else -1.0
        if vu >= vd: up += 1; acc += vu
        else: dn -= 1; acc += vd
    return lo + (up + 1) * st, lo + dn * st, lo + (pr + 0.5) * st

def test(sym):
    m1 = load(sym); n1 = len(m1)
    T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
    idx = {t: k for k, t in enumerate(T)}
    t0, t1 = T[0], T[-1]; edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
    period = lambda t: 0 if t < edges[1] else (1 if t < edges[2] else 2)
    # value per UTC day from the previous day's 1m candles
    byday = {}
    for b in m1: byday.setdefault(b[0] // 86400, []).append(b)
    days = sorted(byday); value = {}
    for a, b in zip(days, days[1:]):
        if len(byday[a]) >= 300: value[b] = profile(byday[a])
    cost = (lambda e: 0.30) if sym == "gold" else (lambda e: 0.0004 * e)
    unit = 1.0 if sym == "gold" else 0.01
    print("\n==== %s: %s -> %s, %d days with value" % (sym.upper(), U(t0).date(), U(t1).date(), len(value))); sys.stdout.flush()

    def walk(k, s, e, sl, tp):
        end = min(n1, k + 720)
        for j in range(k, end):
            path = (O[j], L[j], H[j], C[j]) if C[j] >= O[j] else (O[j], H[j], L[j], C[j])
            for q, (a, b) in enumerate(zip(path, path[1:])):
                if s > 0:
                    if q == 0 and (a <= sl or a >= tp): return a - e
                    if b < a and b <= sl: return sl - e
                    if b > a and b >= tp: return tp - e
                else:
                    if q == 0 and (a >= sl or a <= tp): return e - a
                    if b > a and b >= sl: return e - sl
                    if b < a and b <= tp: return e - tp
        return (C[end - 1] - e) * s

    for tf in (5, 15):
        bars = B.agg(m1, tf); atr = bt2.atr(bars); ct = [b[0] + tf * 60 for b in bars]
        for accN in (2, 3, 4):
            sigs = []   # (t, kind, dir, k, sl_dist, tp_dist)
            day = None; above = below = 0; accUp = accDn = False; accBar = -1; done = set()
            for i in range(20, len(bars) - 1):
                d = bars[i][0] // 86400
                if d != day:
                    day = d; above = below = 0; accUp = accDn = False; done = set()
                v = value.get(d)
                if not v or atr[i] <= 0: continue
                vah, val, poc = v; a = atr[i]
                pa, pb_ = above, below
                above = above + 1 if bars[i][4] > vah else 0
                below = below + 1 if bars[i][4] < val else 0
                if not accUp and above >= accN: accUp, accDn, accBar = True, False, i
                if not accDn and below >= accN: accDn, accUp, accBar = True, False, i
                k = idx.get(ct[i])
                if k is None or k + 1 >= n1: continue
                e = O[k]; hi, lo, cl = bars[i][2], bars[i][3], bars[i][4]; w = vah - val
                cand = []
                if accUp and i > accBar and lo <= vah + 0.15 * a and cl > vah: cand.append(("ACC", 1, lo - 0.2 * a, vah + w))
                if accDn and i > accBar and hi >= val - 0.15 * a and cl < val: cand.append(("ACC", -1, hi + 0.2 * a, val - w))
                if not accUp and hi > vah and cl < vah and pa < accN: cand.append(("REJ", -1, hi + 0.2 * a, poc))
                if not accDn and lo < val and cl > val and pb_ < accN: cand.append(("REJ", 1, lo - 0.2 * a, poc))
                for kind, s, sl, tp in cand:
                    if (kind, s) in done: continue
                    sd = (e - sl) * s; td = (tp - e) * s
                    if td <= 0: continue
                    sd = max(sd, 0.5 * a)          # stop at least 0.5 ATR away (no tiny stops)
                    done.add((kind, s)); sigs.append((ct[i], kind, s, k, sd, td))
            rng = random.Random(9)
            for kind in ("ACC", "REJ", "both"):
                for coin in (0, 1):
                    per = [[0, 0.0] for _ in range(3)]; n = w = 0; R = usd = 0.0
                    for t, kd, s, k, sd, td in sigs:
                        if kind != "both" and kd != kind: continue
                        dd = rng.choice((1, -1)) if coin else s
                        e = O[k]; pnl = walk(k, dd, e, e - dd * sd, e + dd * td) - cost(e)
                        r = pnl / sd; n += 1; w += r > 0; R += r; usd += pnl * unit
                        p = per[period(t)]; p[0] += 1; p[1] += r
                    tag = "coin" if coin else "real"
                    print("  m%-2d accept %d %-4s %-4s: %4d trades won %2d%% total %+6.1fR (%+8.1f $ per 0.01 lot) | P1 %+5.1fR P2 %+5.1fR P3 %+5.1fR" % (
                        tf, accN, kind, tag, n, round(100 * w / max(1, n)), R, usd, per[0][1], per[1][1], per[2][1]))
            sys.stdout.flush()

for sym in ("gold", "btc"):
    if os.path.exists("gold180.json.gz" if sym == "gold" else "btc186.json.gz"): test(sym)
