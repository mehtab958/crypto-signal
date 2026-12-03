#!/usr/bin/env python3
"""NonStop's 10 tested Bitcoin setups (m15) with different ways of booking profit, ~6 months of BTCUSDT 1m.
Cost 0.04% of price per trade. $ per 0.01 lot (0.01 BTC). One trade (stack) per setup at a time, 4 h max hold.
Modes:
  fixed  : stop and target as tested (the current NonStop)
  be1R   : move stop to break-even at +1R
  book50 : close 50% at +1R, stop to break-even, rest to the target
  book50T: close 50% at +1R, stop to break-even, then trail the rest 1 ATR behind price, rest to the target
  book50X: like book50T but the rest has no target (trail only)
  book33 : close 1/3 at +1R, 1/3 at +2R, last 1/3 trails 1 ATR, stop to break-even after the first
Inside each 1-minute candle the path is open-low-high-close (green) or open-high-low-close (red)."""
import sys, time
from datetime import datetime, timezone
import backtest as B, bt2

DAYS = 186
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
SETUPS = [("snr", 0, 1, 2.0, 2.0), ("pullback", 1, 0, 2.0, 2.0), ("bb", 0, 0, 2.0, 2.0), ("pullback", 0, 0, 2.0, 2.0),
          ("snr", 0, 1, 2.0, 1.5), ("pinbar", 1, 0, 2.0, 1.0), ("sweep", 1, 0, 1.5, 1.5), ("sweep", 1, 0, 2.0, 1.0),
          ("sweep", 1, 0, 2.0, 2.0), ("sweep", 1, 0, 2.0, 1.5)]
MODES = ["fixed", "be1R", "book50", "book50T", "book50X", "book33"]

end = int(time.time() // 60 * 60 * 1000); t = end - DAYS * 86400 * 1000; m1 = []
while t < end:
    rows = B.get("https://data-api.binance.vision/api/v3/klines?symbol=BTCUSDT&interval=1m&limit=1000&startTime=%d" % t)
    if not rows: break
    for k in rows: m1.append((int(k[0]) // 1000, float(k[1]), float(k[2]), float(k[3]), float(k[4]), float(k[5])))
    t = rows[-1][0] + 60000
n1 = len(m1); idx = {b[0]: k for k, b in enumerate(m1)}
t0, t1 = m1[0][0] + 5 * 86400, m1[-1][0]
edges = [t0 + (t1 - t0) * k // 3 for k in range(4)]
print("BTC %d candles %s -> %s, price %.0f -> %.0f" % (n1, U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4])); sys.stdout.flush()

def sim(k, s, atr, stop, tgt, mode):
    e = m1[k][1]; sd = stop * atr; R = sd; sl = e - s * sd; tp = e + s * tgt * sd
    frac = 1.0; pnl = 0.0; stage = 0
    trail = mode in ("book50T", "book50X", "book33")
    if mode == "book50X": tp = None
    for j in range(k, min(n1, k + 240)):
        _, o, h, l, c, _v = m1[j]
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b in zip(path, path[1:]):
            if s * (b - a) <= 0:
                if s * (b - sl) <= 0:
                    px = sl if s * (a - sl) > 0 else a
                    return pnl + frac * s * (px - e), j
                continue
            # favourable move a -> b: book levels first, then target, then trail
            if mode == "be1R" and stage == 0 and s * (b - (e + s * R)) >= 0:
                sl = e; stage = 1
            if mode in ("book50", "book50T", "book50X") and stage == 0 and s * (b - (e + s * R)) >= 0:
                pnl += 0.5 * R; frac = 0.5; sl = e; stage = 1
            if mode == "book33":
                if stage == 0 and s * (b - (e + s * R)) >= 0: pnl += R / 3; frac = 2 / 3; sl = e; stage = 1
                if stage == 1 and s * (b - (e + s * 2 * R)) >= 0: pnl += 2 * R / 3; frac = 1 / 3; stage = 2
            if tp is not None and mode != "book33" and s * (b - tp) >= 0:
                return pnl + frac * s * (tp - e), j
            if trail and stage >= 1:
                ns = b - s * atr
                if s * (ns - sl) > 0: sl = ns
    return pnl + frac * s * (m1[min(n1, k + 240) - 1][4] - e), min(n1, k + 240) - 1

bars = B.agg(m1, 15); d = B.Ind(bars); a = bt2.atr(bars)
ct = [b[0] + 900 for b in bars]
m15 = B.htf_trend(B.agg(m1, 15), ct); h1 = B.htf_trend(B.agg(m1, 60), ct)
fns = dict(B.STRATS)
res = {m: [] for m in MODES}                      # (entry_t, exit_t, pnl$) per mode, all setups
per = {m: {} for m in MODES}
for (name, tr, sess, stop, tgt) in SETUPS:
    busy = {m: 0 for m in MODES}
    for i in range(110, len(bars) - 1):
        t = ct[i]
        if t < t0 or t not in idx: continue
        s = fns[name](d, i)
        if not s or a[i] <= 0: continue
        if tr and not (m15[i] == s and h1[i] == s): continue
        if sess and not (7 <= U(t).hour < 17): continue
        k = idx[t]
        for m in MODES:
            if t < busy[m]: continue
            p, j = sim(k, s, a[i], stop, tgt, m)
            usd = (p - 0.0004 * m1[k][1]) * 0.01
            busy[m] = m1[j][0] + 60
            res[m].append((t, m1[j][0], usd))
            key = "%s %s%s %.1f/%.1f" % (name, "T" if tr else "", "LN" if sess else "", stop, tgt)
            per[m][key] = per[m].get(key, 0.0) + usd

days = (t1 - t0) / 86400
print("\nAll 10 setups together, 0.01 BTC per trade (x8 for an 8-trade stack):")
for m in MODES:
    tr = sorted(res[m], key=lambda x: x[1]); eq = pk = dd = 0.0; mon = {}; pp = [0.0, 0.0, 0.0]
    for t, te, p in tr:
        eq += p; pk = max(pk, eq); dd = max(dd, pk - eq)
        mon[U(t).strftime("%Y-%m")] = mon.get(U(t).strftime("%Y-%m"), 0.0) + p
        pp[0 if t < edges[1] else (1 if t < edges[2] else 2)] += p
    w = sum(1 for x in tr if x[2] > 0)
    print("%-8s net %+7.1f | %4d trades, %2d%% in profit | worst dip %6.1f | net/dip %.2f | thirds %+.0f %+.0f %+.0f | months+ %d/%d"
          % (m, eq, len(tr), round(100 * w / len(tr)), dd, eq / dd if dd else 0, pp[0], pp[1], pp[2],
             sum(1 for v in mon.values() if v > 0), len(mon)))
print("\nBy setup ($ per 0.01 BTC):")
for key in per["fixed"]:
    print("  %-26s " % key + "  ".join("%s %+6.1f" % (m, per[m].get(key, 0.0)) for m in MODES))
