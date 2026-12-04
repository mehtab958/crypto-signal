#!/usr/bin/env python3
"""HOD/LOD zone fade (the practical part of the TikTok 'quant' indicator) on 6 months of real gold 1m.
Day = UTC day. Daily ATR = Wilder ATR(14) of previous days (no look-ahead).
HOD zone = open + k*ATR .. + (k+0.15)*ATR ; LOD zone mirrored.
Entry: a 5-minute candle trades into the zone and closes back outside it (rejection) -> fade, once per side per day.
Stop: zone edge + buffer*ATR beyond. Target: the day's open ('open'), or 1R / 2R. Exit at the end of the day.
0.01 lot (1 oz) per trade, cost $0.30. Coin-flip copy uses the same entries with a random direction."""
import json, gzip, random
from datetime import datetime, timezone
import backtest as B
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
n1 = len(m1); idx = {b[0]: k for k, b in enumerate(m1)}
# daily bars (UTC days)
days = {}
for b in m1:
    k = b[0] // 86400
    if k not in days: days[k] = [b[1], b[2], b[3], b[4]]
    else: d = days[k]; d[1] = max(d[1], b[2]); d[2] = min(d[2], b[3]); d[3] = b[4]
dk = sorted(days); atr = {}; a = None; pc = None
for k in dk:
    o, h, l, c = days[k]
    if a is not None and len(atr) >= 0: atr[k] = a              # ATR known BEFORE this day
    tr = (h - l) if pc is None else max(h - l, abs(h - pc), abs(l - pc))
    a = tr if a is None else (a * 13 + tr) / 14; pc = c
dk = [k for k in dk if k in atr and len(atr) > 14][14:]
print("gold %d days %s -> %s, avg daily ATR $%.1f" % (len(dk), U(dk[0] * 86400).date(), U(dk[-1] * 86400).date(), sum(atr[k] for k in dk) / len(dk)))
print("How often the day's HIGH stays below open + k x ATR (where '91%%' claims come from):")
for kk in (0.5, 0.75, 1.0, 1.25, 1.5):
    inside = sum(1 for k in dk if days[k][1] < days[k][0] + kk * atr[k]) / len(dk)
    print("   k=%.2f: high stays below the zone on %d%% of days" % (kk, round(100 * inside)))

def first_touch(k, s, sl, tp, end_k):
    for j in range(k, min(n1, end_k)):
        _, o, h, l, c, _v = m1[j]
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]):
            if s > 0:
                if b2 < a2 and b2 <= sl: return (sl if a2 > sl else a2)
                if b2 > a2 and b2 >= tp: return (tp if a2 < tp else a2)
            else:
                if b2 > a2 and b2 >= sl: return (sl if a2 < sl else a2)
                if b2 < a2 and b2 <= tp: return (tp if a2 > tp else a2)
    return m1[min(n1, end_k) - 1][4]

# 5-minute candles with their 1m index range
m5 = []
for k, b in enumerate(m1):
    t5 = b[0] - b[0] % 300
    if not m5 or m5[-1][0] != t5: m5.append([t5, b[1], b[2], b[3], b[4], k, k])
    else: x = m5[-1]; x[2] = max(x[2], b[2]); x[3] = min(x[3], b[3]); x[4] = b[4]; x[6] = k
day_end = {}
for k, b in enumerate(m1): day_end[b[0] // 86400] = k + 1
edges = [dk[0] * 86400 + (dk[-1] - dk[0]) * 86400 * q // 3 for q in range(4)]

def run(kz=1.0, buf=0.15, target="open", flip=False, seed=1):
    rng = random.Random(seed); res = []; used = set()
    dset = set(dk)
    for x in m5:
        t, o, h, l, c, k0, k1 = x
        d = t // 86400
        if d not in dset: continue
        A = atr[d]; op = days[d][0]
        hz0, hz1 = op + kz * A, op + (kz + 0.15) * A
        lz1, lz0 = op - kz * A, op - (kz + 0.15) * A
        s = 0
        if h >= hz0 and c < hz0 and (d, -1) not in used: s = -1; zone_edge = max(h, hz1)
        elif l <= lz1 and c > lz1 and (d, 1) not in used: s = 1; zone_edge = min(l, lz0)
        if not s: continue
        used.add((d, s))
        e_k = k1 + 1
        if e_k >= n1 or m1[e_k][0] // 86400 != d: continue
        e = m1[e_k][1]
        sl = zone_edge - s * buf * A if s > 0 else zone_edge + buf * A
        risk = abs(e - sl)
        if risk <= 0: continue
        dr = s
        if flip: dr = rng.choice((1, -1)); sl = e - dr * risk
        tp = op if (target == "open" and not flip) else e + dr * (risk if target in ("1R", "open") else 2 * risk)
        if target == "open" and (tp - e) * dr <= 0: continue
        px = first_touch(e_k, dr, sl, tp, day_end[d])
        res.append((t, dr * (px - e) - 0.30))
    return res

def summ(res):
    n = len(res); w = sum(1 for _, p in res if p > 0); net = sum(p for _, p in res)
    per = [sum(p for t, p in res if edges[q] <= t < edges[q + 1]) for q in range(3)]
    eq = pk = dd = 0.0
    for _, p in res: eq += p; pk = max(pk, eq); dd = max(dd, pk - eq)
    return n, w, net, per, dd

print("\nFade at the zone, 0.01 lot per trade ($ per 0.01 lot), 6 months:")
rows = []
for kz in (0.5, 0.75, 1.0, 1.25):
    for buf in (0.15, 0.3):
        for tg in ("open", "1R", "2R"):
            r = summ(run(kz, buf, tg)); f = summ(run(kz, buf, tg, flip=True))
            rows.append((kz, buf, tg, r, f))
for kz, buf, tg, r, f in rows:
    n, w, net, per, dd = r
    print("  k=%.2f stop+%.2fATR target %-4s | trades %3d | won %3d%% | net %+7.1f | thirds %+6.1f %+6.1f %+6.1f | worst dip %5.1f | coin-flip net %+7.1f" % (
        kz, buf, tg, n, round(100 * w / max(1, n)), net, per[0], per[1], per[2], dd, f[2]))
pos = sum(1 for *_, r, f in rows if r[2] > 0); posf = sum(1 for *_, r, f in rows if f[2] > 0)
allp = sum(1 for *_, r, f in rows if all(x > 0 for x in r[3]))
print("\nprofitable over 6 months: %d of %d (coin flips: %d of %d) | profitable in all 3 thirds: %d" % (pos, len(rows), posf, len(rows), allp))
