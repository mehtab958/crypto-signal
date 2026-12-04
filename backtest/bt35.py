#!/usr/bin/env python3
"""Asia-open volume-profile sweep (fxtrader317 style) on 6 months of real gold 1m.
Each UTC day: 1-minute candles from START to START+15 min -> volume profile ($0.10 bins, each candle's volume
spread evenly over its range) -> POC and 70% value area (VAH / VAL).
After the range: a candle that trades above VAH and closes back below it -> SELL; below VAL and closes back above -> BUY.
Entry at the next candle's open. Fixed SL / TP in $ (1 pip = $0.10). 0.01 lot = 1 oz. Exit at the window end
(or end of day). Coin-flip copy: same entries, random direction."""
import json, gzip, random
from datetime import datetime, timezone
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
n1 = len(m1)
byday = {}
for k, b in enumerate(m1): byday.setdefault(b[0] // 86400, []).append(k)
print("gold 1m candles %d, %s -> %s, %d days" % (n1, U(m1[0][0]).date(), U(m1[-1][0]).date(), len(byday)))

def value_area(ks, bin_=0.10, pct=0.70):
    vol = {}
    for k in ks:
        _, o, h, l, c, v = m1[k]
        lo, hi = int(l / bin_), int(h / bin_)
        n = hi - lo + 1
        for b in range(lo, hi + 1): vol[b] = vol.get(b, 0.0) + v / n
    if not vol: return None
    bins = sorted(vol); poc = max(vol, key=vol.get); tot = sum(vol.values())
    lo = hi = poc; acc = vol[poc]
    while acc < pct * tot and (lo > bins[0] or hi < bins[-1]):
        up = sum(vol.get(hi + i, 0) for i in (1, 2)) if hi < bins[-1] else -1
        dn = sum(vol.get(lo - i, 0) for i in (1, 2)) if lo > bins[0] else -1
        if up >= dn: acc += sum(vol.get(hi + i, 0) for i in (1, 2)); hi += 2
        else: acc += sum(vol.get(lo - i, 0) for i in (1, 2)); lo -= 2
    return (hi + 1) * bin_, lo * bin_, poc * bin_          # VAH, VAL, POC

def first_touch(k, s, sl, tp, end_k):
    for j in range(k, end_k):
        _, o, h, l, c, _v = m1[j]
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b in zip(path, path[1:]):
            if s > 0:
                if b < a and b <= sl: return (sl if a > sl else a), j
                if b > a and b >= tp: return (tp if a < tp else a), j
            else:
                if b > a and b >= sl: return (sl if a < sl else a), j
                if b < a and b <= tp: return (tp if a > tp else a), j
    j = max(k, end_k - 1)
    return m1[j][4], j

def run(start_min=0, rng_min=15, tp=8.5, sl=3.25, end_hour=10, per_side=True, max_trades=2, cost=0.30, flip=False, seed=3):
    rnd = random.Random(seed); res = []
    for d, ks in sorted(byday.items()):
        t0 = d * 86400 + start_min * 60; t1 = t0 + rng_min * 60; tend = d * 86400 + end_hour * 3600
        rk = [k for k in ks if t0 <= m1[k][0] < t1]
        if len(rk) < rng_min * 0.6: continue
        va = value_area(rk)
        if not va: continue
        vah, val, poc = va
        after = [k for k in ks if t1 <= m1[k][0] < tend]
        if not after: continue
        end_k = after[-1] + 1
        used = set(); n = 0; busy = -1
        for k in after:
            if k <= busy or n >= max_trades: continue
            _, o, h, l, c, v = m1[k]
            s = 0
            if h > vah and c < vah and ("S" not in used or not per_side): s = -1
            elif l < val and c > val and ("B" not in used or not per_side): s = 1
            if not s or k + 1 >= end_k: continue
            used.add("S" if s < 0 else "B"); n += 1
            dr = rnd.choice((1, -1)) if flip else s
            e = m1[k + 1][1]
            px, j = first_touch(k + 1, dr, e - dr * sl, e + dr * tp, end_k)
            res.append((m1[k][0], dr * (px - e) - cost)); busy = j
    return res

def summ(res):
    n = len(res); w = sum(1 for _, p in res if p > 0); net = sum(p for _, p in res)
    t0, t1 = m1[0][0], m1[-1][0]; ed = [t0 + (t1 - t0) * q // 3 for q in range(4)] + [t1 + 1]
    per = [sum(p for t, p in res if ed[q] <= t < ed[q + 1]) for q in range(3)]
    eq = pk = dd = 0.0; mon = {}
    for t, p in res:
        eq += p; pk = max(pk, eq); dd = max(dd, pk - eq); mk = U(t).strftime("%m"); mon[mk] = mon.get(mk, 0) + p
    return n, w, net, per, dd, mon

print("$ per 0.01 lot (1 oz). TP/SL in $: 1 pip = $0.10.")
rows = []
for start_min, lab in ((0, "05:30 India = 00:00 UTC"), (30, "05:30 Pakistan = 00:30 UTC")):
    for tp, sl in ((7.0, 3.0), (8.5, 3.25), (10.0, 3.5), (7.0, 3.5), (10.0, 3.0)):
        for end_hour in (6, 10, 16):
            r = summ(run(start_min, 15, tp, sl, end_hour)); f = summ(run(start_min, 15, tp, sl, end_hour, flip=True))
            rows.append((lab, tp, sl, end_hour, r, f))
for lab, tp, sl, eh, r, f in rows:
    n, w, net, per, dd, mon = r
    print("%-27s TP %4.1f SL %4.2f until %02d UTC | trades %3d | won %2d%% | net %+7.1f | thirds %+6.1f %+6.1f %+6.1f | worst dip %5.1f | months up %d/%d | coin-flip %+7.1f" % (
        lab, tp, sl, eh, n, round(100 * w / max(1, n)), net, per[0], per[1], per[2], dd, sum(1 for v in mon.values() if v > 0), len(mon), f[2]))
pos = sum(1 for r in rows if r[4][2] > 0); posf = sum(1 for r in rows if r[5][2] > 0); allp = sum(1 for r in rows if all(x > 0 for x in r[4][3]))
print("\nprofitable: %d of %d (coin flips %d of %d) | profitable in all 3 thirds: %d" % (pos, len(rows), posf, len(rows), allp))
best = max(rows, key=lambda r: r[4][2])
print("best: %s TP %.1f SL %.2f until %02d UTC -> net %+.1f ; with cost $0.20: %+.1f" % (best[0], best[1], best[2], best[3], best[4][2],
      summ(run(0 if best[0].startswith("05:30 India") else 30, 15, best[1], best[2], best[3], cost=0.20))[2]))
