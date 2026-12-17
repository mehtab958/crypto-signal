#!/usr/bin/env python3
"""(bt49) Claude's gold PORTFOLIO on 6 months of real gold (1m path): three engines that each showed an edge.
 A  GoldPro: 5 tested setups (15m pullback / engulf / fvg / smc_choch, 5m cross), stop 2 ATR, break-even at +1R,
    trail 1.5 ATR, cap 6R, one trade at a time                                           (bt43: +115R, coin -84R)
 B  Hourly trend: at each hour 07-17 UTC, 15m+1h EMA50 agree -> trade, SL 1.5 ATR(1h), TP 1.5x SL, hold 4 h, max 3 open
                                                                                        (bt39: +50R, coin best +19R)
 C  US news straddle 60 s before 08:30 NY (D $3, SL $5, TP 3x) and 10:00 NY (D $3, SL $2, TP 3x), cancel after 10 min,
    hold 2 h, cost $0.60                                                                 (bt38: news 11-16/36 vs 0/36)
Each trade risks the same % of balance (1R). Results: each engine alone and all together, at 0.5% and 1% risk per
trade: total, worst drawdown, share of green days / weeks / months, worst day / week / month."""
import sys, json, gzip
from datetime import datetime, timezone
from zoneinfo import ZoneInfo
src = open("bt43.py").read()
exec(src[:src.index("MODES = [")])            # data, V6 setups, signals(), trade()

# ---------------- A: GoldPro
allsig = []
for si, st in enumerate(V6):
    for t, k, s, a in signals(*st[:4]): allsig.append((t, k, s, a, si))
allsig.sort()
A = []; busy = -1
for t, k, s, a, si in allsig:
    if k <= busy: continue
    r, j, sd = trade(k, s, a, V6[si][4], V6[si][5], "trail", 1.5)
    busy = j; A.append((T[k], T[j], r))
print("A GoldPro: %d trades, %+.1fR" % (len(A), sum(x[2] for x in A))); sys.stdout.flush()

def walk(k0, s, e, sl, tp, end, pending=None, expire=None):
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
                if q == 0 and (p <= sl or p >= tp): return p - e, j, s
                if b < p and b <= sl: return sl - e, j, s
                if b > p and b >= tp: return tp - e, j, s
            else:
                if q == 0 and (p >= sl or p <= tp): return e - p, j, s
                if b > p and b >= sl: return e - sl, j, s
                if b < p and b <= tp: return e - tp, j, s
    if state == 0: return None
    return (C[end - 1] - e) * s, end - 1, s

# ---------------- B: hourly trend
h1b = B.agg(m1, 60); m15b = B.agg(m1, 15)
starts = [k for k in range(n1) if T[k] % 3600 == 0 and k > 3000]
tsb = [T[k] for k in starts]
t15 = B.htf_trend(m15b, tsb); t60 = B.htf_trend(h1b, tsb)
pos = {b[0]: i for i, b in enumerate(h1b)}
TRh = [0.0] + [max(h1b[i][2] - h1b[i][3], abs(h1b[i][2] - h1b[i - 1][4]), abs(h1b[i][3] - h1b[i - 1][4])) for i in range(1, len(h1b))]
Bt = []; openx = []
for k, t, a15, a60 in zip(starts, tsb, t15, t60):
    if not (7 <= U(t).hour < 17) or a15 == 0 or a15 != a60: continue
    i = pos.get(t - 3600)
    if i is None or i < 15: continue
    atr = sum(TRh[i - 13:i + 1]) / 14
    if atr <= 0: continue
    openx = [x for x in openx if x > t]
    if len(openx) >= 3: continue
    e = O[k]; S = 1.5 * atr
    pnl, j, _ = walk(k, a15, e, e - a15 * S, e + a15 * 1.5 * S, min(n1, k + 240))
    openx.append(T[j]); Bt.append((t, T[j], (pnl - 0.30) / S))
print("B hourly: %d trades, %+.1fR" % (len(Bt), sum(x[2] for x in Bt))); sys.stdout.flush()

# ---------------- C: news straddle
ET = ZoneInfo("America/New_York")
days = sorted({U(t).date() for t in T})
Cn = []
for hh, mm, D, S, R in ((8, 30, 3.0, 5.0, 3.0), (10, 0, 3.0, 2.0, 3.0)):
    for d in days:
        if d.weekday() >= 5: continue
        tl = datetime(d.year, d.month, d.day, hh, mm, tzinfo=ET)
        k = idx.get(int(tl.timestamp()) - 60)
        if k is None: continue
        r = walk(k, 0, 0, 0, 0, min(n1, k + 120), pending=(O[k] + D, O[k] - D, S, R), expire=11)
        if r is None: continue
        pnl, j, s = r
        Cn.append((T[k], T[j], (pnl - 0.60) / S))
Cn.sort()
print("C news: %d trades, %+.1fR" % (len(Cn), sum(x[2] for x in Cn))); sys.stdout.flush()

# ---------------- combine
def stats(trades, risk, label):
    trades = sorted(trades, key=lambda x: x[1])
    bal = 1000.0; pk = bal; dd = 0.0
    day = {}; week = {}; month = {}
    for t0_, t1_, r in trades:
        pnl = bal * risk * r; bal += pnl; pk = max(pk, bal); dd = max(dd, (pk - bal) / pk)
        dt = U(t1_)
        day[dt.date()] = day.get(dt.date(), 0.0) + pnl
        wk = dt.isocalendar()[:2]; week[wk] = week.get(wk, 0.0) + pnl
        mo = dt.strftime("%Y-%m"); month[mo] = month.get(mo, 0.0) + pnl
    g = lambda dct: (sum(1 for v in dct.values() if v > 0), len(dct))
    gd, nd = g(day); gw, nw = g(week); gm, nm = g(month)
    print("  %-22s risk %.1f%%: $1,000 -> $%6.0f (%+4.0f%%) | worst dip %2.0f%% | green days %d/%d (%d%%) weeks %d/%d (%d%%) months %d/%d | worst day $%.0f, week $%.0f | months: %s" % (
        label, 100 * risk, bal, 100 * (bal / 1000 - 1), 100 * dd, gd, nd, round(100 * gd / max(1, nd)), gw, nw, round(100 * gw / max(1, nw)), gm, nm,
        min(day.values()) if day else 0, min(week.values()) if week else 0, " ".join("%s %+.0f" % (k[5:], v) for k, v in sorted(month.items()))))
    sys.stdout.flush()

print("\nEach engine alone and all together (compounding, every trade risks the same % of the balance):")
for risk in (0.005, 0.01):
    stats(A, risk, "A GoldPro")
    stats(Bt, risk, "B hourly trend")
    stats(Cn, risk, "C news")
    stats(A + Bt, risk, "A + B")
    stats(A + Bt + Cn, risk, "ALL THREE")
    print()
