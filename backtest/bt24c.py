#!/usr/bin/env python3
"""Candle5 v5 candidates on 6 months of real gold 1-minute prices: enter ONLY on a strategy signal (no more
last-candle trades), 5 trades x 0.01 lot per signal, one basket at a time. Exit styles compared:
  atr      : the setup's own tested stop/target (ATR based)
  b1/15    : Candle5 basket, close all at total +$1 / -$15
  b5/15    : close all at +$5 / -$15
  b10/20   : close all at +$10 / -$20
  +rec     : Candle5 v4 recovery mode after a loss (0.02 lots, target + up to $5 of the loss, stop $20, give up past $60)
0.01 lot = 1 oz ($1 per $1). Cost per oz per trade as noted. Start $10,000. Max hold 24 h.
Signal sets come from the 6-month gold search: the best families of 'survivors' and walk-forward picks."""
import json, gzip, sys
from datetime import datetime, timezone
import backtest as B, bt2
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt"))]
m1 = [b for b in m1 if B.gold_open(b[0])]
n1 = len(m1); idx = {b[0]: k for k, b in enumerate(m1)}
print("gold 1m candles %d, %s -> %s" % (n1, U(m1[0][0]).date(), U(m1[-1][0]).date())); sys.stdout.flush()
import smc as SM
fns = dict(B.STRATS); fns.update(dict(SM.SMC)); fns.update(dict(SM.SMC_VSA))
_cache = {}
def signals(tf, name, trend, sess):
    key = (tf, name, trend, sess)
    if key in _cache: return _cache[key]
    if tf not in _cache:
        bars = B.agg(m1, tf); ct = [b[0] + tf * 60 for b in bars]
        _d = B.Ind(bars); _d.T = [b[0] for b in bars]
        _cache[tf] = (bars, _d, bt2.atr(bars), ct, B.htf_trend(B.agg(m1, 15), ct), B.htf_trend(B.agg(m1, 60), ct))
    bars, d, a, ct, m15, h1 = _cache[tf]
    out = []
    for i in range(110, len(bars) - 1):
        t = ct[i]
        if t not in idx or not B.gold_open(t): continue
        s = fns[name](d, i)
        if not s or a[i] <= 0: continue
        if trend and not (m15[i] == s and h1[i] == s): continue
        if sess and not (7 <= U(t).hour < 17): continue
        out.append((t, idx[t], s, a[i]))
    _cache[key] = out
    return out

def first_touch(k, s, sl, tp, hold=1440):
    """walk the 1-minute path from candle k; return (exit_price, exit_index)"""
    for j in range(k, min(n1, k + hold)):
        _, o, h, l, c, _v = m1[j]
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b in zip(path, path[1:]):
            if s > 0:
                if b < a and b <= sl: return (sl if a > sl else a), j
                if b > a and b >= tp: return (tp if a < tp else a), j
            else:
                if b > a and b >= sl: return (sl if a < sl else a), j
                if b < a and b <= tp: return (tp if a > tp else a), j
    j = min(n1, k + hold) - 1
    return m1[j][4], j

def run(setups, mode, rec=False, cost=0.30, per=5, start=10000.0):
    sig = sorted({x[1]: (x, st) for st in setups for x in signals(*st[:4])}.values(), key=lambda v: v[0][1])
    bal = start; low = start; peak = start; dd = 0.0; busy = -1; n = won = 0; debt = 0.0; gave = 0; mon = {}
    for (t, k, s, atr), st in sig:
        if k <= busy: continue
        recov = rec and debt > 0
        oz = per * (2 if recov else 1)
        e = m1[k][1]
        if mode == "atr":
            sd = st[4] * atr; sl = e - s * sd; tp = e + s * st[5] * sd
        else:
            tgt, stp = mode
            if recov: tgt = tgt + min(debt, 5.0); stp = 20.0
            tp = e + s * (tgt / oz + cost); sl = e - s * (stp / oz - cost)
        px, j = first_touch(k, s, sl, tp)
        pnl = oz * (s * (px - e) - cost)
        bal += pnl; n += 1; won += pnl > 0; busy = j
        if rec:
            if pnl > 0 and debt > 0: debt = max(0.0, debt - pnl)
            elif pnl <= 0:
                debt += -pnl
                if debt > 60: debt = 0.0; gave += 1
        peak = max(peak, bal); dd = max(dd, peak - bal); low = min(low, bal)
        mk = U(t).strftime("%Y-%m"); mon[mk] = mon.get(mk, 0.0) + pnl
    return dict(n=n, won=won, net=bal - start, dd=dd, low=low, mon=mon, gave=gave)

SETS = {
  "v5.1 (4 signals)":                [(15, "pullback", 0, 1, 2.0, 2.0), (15, "engulf", 0, 1, 2.0, 1.0), (15, "fvg", 1, 0, 2.0, 1.0), (5, "cross", 0, 0, 2.0, 2.0)],
  "v5.1 + SMC order block m15 trend": [(15, "pullback", 0, 1, 2.0, 2.0), (15, "engulf", 0, 1, 2.0, 1.0), (15, "fvg", 1, 0, 2.0, 1.0), (5, "cross", 0, 0, 2.0, 2.0), (15, "smc_ob", 1, 0, 2.0, 2.0)],
  "v5.1 + SMC CHoCH m15 trend":       [(15, "pullback", 0, 1, 2.0, 2.0), (15, "engulf", 0, 1, 2.0, 1.0), (15, "fvg", 1, 0, 2.0, 1.0), (5, "cross", 0, 0, 2.0, 2.0), (15, "smc_choch", 1, 0, 2.0, 2.0)],
  "v5.1 + SMC OB+CHoCH+IDM+MMC":      [(15, "pullback", 0, 1, 2.0, 2.0), (15, "engulf", 0, 1, 2.0, 1.0), (15, "fvg", 1, 0, 2.0, 1.0), (5, "cross", 0, 0, 2.0, 2.0), (15, "smc_all", 1, 0, 2.0, 2.0)],
  "v5.1 + OB high-volume (VSA) LN":   [(15, "pullback", 0, 1, 2.0, 2.0), (15, "engulf", 0, 1, 2.0, 1.0), (15, "fvg", 1, 0, 2.0, 1.0), (5, "cross", 0, 0, 2.0, 2.0), (15, "ob+highvol", 0, 1, 1.5, 2.0)],
  "SMC all m15 trend alone":          [(15, "smc_all", 1, 0, 2.0, 2.0)],
  "MMC Asian sweep m15 alone":        [(15, "mmc_asia", 0, 0, 2.0, 2.0)],
}
for name, st in SETS.items():
    for cost in (0.30, 0.20):
        r = run(st, "atr", False, cost=cost)
        mon = sorted(r["mon"].items())
        print("%-38s cost %.2f | baskets %4d (%.1f/day) | won %2d%% | net %+7.0f $ | worst dip %5.0f $ | months up %d/%d | %s" % (
            name, cost, r["n"], r["n"] / 132.0, round(100 * r["won"] / max(1, r["n"])), r["net"], r["dd"],
            sum(1 for k, v in mon if v > 0), len(mon), "  ".join("%s %+.0f" % (k[5:], v) for k, v in mon)))
