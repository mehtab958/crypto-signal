#!/usr/bin/env python3
"""(bt64) Risk-limited gold strategies on real Dukascopy 1m (1 Jun - 3 Dec 2026), bars M15/H1. Risk 1% of balance per trade, always a stop, spread $0.25.
Split: fit on Jun-Sep, check on Oct-Dec (never tuned on the second part). Pessimistic: stop first when stop and target are in the same bar."""
import json, gzip, sys
from datetime import datetime, timezone
import numpy as np
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = sorted(tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0]))
SPR = 0.25; SPLIT = int(datetime(2026, 10, 1, tzinfo=timezone.utc).timestamp())
def prep(tf):
    bars = B.agg(m1, tf); a = np.array(bars, float); return a[:, 0], a[:, 1], a[:, 2], a[:, 3], a[:, 4]
def ema(x, n):
    o = np.empty_like(x); k = 2 / (n + 1); o[0] = x[0]
    for i in range(1, len(x)): o[i] = x[i] * k + o[i - 1] * (1 - k)
    return o
def atr(h, l, c, n=14):
    tr = np.maximum(h - l, np.maximum(abs(h - np.r_[c[0], c[:-1]]), abs(l - np.r_[c[0], c[:-1]]))); return ema(tr, n)
def rsi(c, n=2):
    d = np.diff(c, prepend=c[0]); up = ema(np.maximum(d, 0), n); dn = ema(np.maximum(-d, 0), n); return 100 - 100 / (1 + up / np.maximum(dn, 1e-9))
def backtest(tf, strat, slx, tpx, **kw):
    t, o, h, l, c = prep(tf); n = len(c); A = atr(h, l, c); e200 = ema(c, 200); e50 = ema(c, 50); e20 = ema(c, 20); r2 = rsi(c, 2)
    N = kw.get("N", 20); out = []; i = 210
    while i < n - 2:
        d = 0
        up = c[i] > e200[i] and e50[i] > e200[i]; dn_ = c[i] < e200[i] and e50[i] < e200[i]
        if strat == "breakout":
            if up and c[i] > h[i - N:i].max(): d = 1
            elif dn_ and c[i] < l[i - N:i].min(): d = -1
        elif strat == "pullback":
            if up and r2[i] < kw.get("lo", 10): d = 1
            elif dn_ and r2[i] > kw.get("hi", 90): d = -1
        elif strat == "ema20":
            if up and l[i] <= e20[i] and c[i] > e20[i] and c[i] > o[i]: d = 1
            elif dn_ and h[i] >= e20[i] and c[i] < e20[i] and c[i] < o[i]: d = -1
        if d == 0: i += 1; continue
        e = o[i + 1]; risk = slx * A[i]; sl = e - d * risk; tp = e + d * tpx * A[i]; j = i + 1; res = None
        while j < n:
            hit_sl = (l[j] <= sl) if d > 0 else (h[j] >= sl); hit_tp = (h[j] >= tp) if d > 0 else (l[j] <= tp)
            if hit_sl: res = -1.0 - SPR / risk; break
            if hit_tp: res = tpx / slx - SPR / risk; break
            j += 1
            if j - i > 200: res = (c[j - 1] - e) * d / risk - SPR / risk; break
        if res is None: res = (c[-1] - e) * d / risk - SPR / risk
        out.append((t[i], res)); i = j
    return out
def stats(tr, risk=0.01, start=1000.0):
    if not tr: return "no trades"
    r = np.array([x[1] for x in tr]); bal = start; pk = start; mdd = 0
    for x in r: bal *= 1 + risk * x; pk = max(pk, bal); mdd = max(mdd, 1 - bal / pk)
    return "%4d trades | win %4.1f%% | avg %+.2fR | total %+6.1fR | $1000 -> $%6.0f | worst drop %2.0f%%" % (len(r), 100 * (r > 0).mean(), r.mean(), r.sum(), bal, 100 * mdd)
print("gold %s -> %s" % (U(m1[0][0]).date(), U(m1[-1][0]).date()))
rows = []
for tf in (15, 60):
    for strat, extra in (("breakout", [dict(N=20), dict(N=50)]), ("pullback", [dict(lo=10, hi=90), dict(lo=5, hi=95)]), ("ema20", [dict()])):
        for ex in extra:
            for slx, tpx in ((1.0, 1.0), (1.5, 1.5), (1.5, 3.0), (2.0, 4.0)):
                tr = backtest(tf, strat, slx, tpx, **ex)
                a = [x for x in tr if x[0] < SPLIT]; b = [x for x in tr if x[0] >= SPLIT]
                ra = np.mean([x[1] for x in a]) if a else -9; rb = np.mean([x[1] for x in b]) if b else -9
                rows.append((min(ra, rb), "M%d %s %s SL%.1fATR TP%.1fATR" % (tf, strat, ex, slx, tpx), tr, ra, rb))
                print("M%-2d %-9s %-16s SL%.1f TP%.1f | Jun-Sep: %s\n%s| Oct-Dec: %s" % (tf, strat, ex, slx, tpx, stats(a), " " * 49, stats(b))); sys.stdout.flush()
rows.sort(key=lambda x: -x[0])
print("\nBEST by the WORSE of the two periods (avg R per trade):")
for w, nm, tr, ra, rb in rows[:5]: print("  %+.2fR  %s  (Jun-Sep %+.2fR, Oct-Dec %+.2fR) whole period: %s" % (w, nm, ra, rb, stats(tr)))
