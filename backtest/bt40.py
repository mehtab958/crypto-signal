#!/usr/bin/env python3
"""(bt40) TREND PYRAMID on 6 months of real gold (1m path, 15m decisions).
Enter when the 15m and 1h EMA 50 trends agree (first trade 0.02 lot). Initial stop = ks x ATR(15m).
Pullback = price comes back at least pb x ATR(15m) from the best price since the last entry.
After a pullback, a 15m candle closing beyond the previous candle's high (long) / low (short) = trend resumes -> ADD:
lot = 0.02 + step x (number of adds), and the stop of ALL trades moves to the pullback's low (long) / high (short).
Exit: the shared stop, or (exit=ema) a 15m close on the wrong side of the 15m EMA 50 = trend over.
Max adds 0 (no pyramid), 3 or 6. Cost $0.30 per oz per trade. $ results for a 0.02 first lot (0.01 lot = 1 oz).
Luck check: same rules with coin-flip direction at the entries."""
import json, gzip, random, sys
from datetime import datetime, timezone
import backtest as B, bt2

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
idx = {t: k for k, t in enumerate(T)}
t0, t1 = T[0], T[-1]
edges = [t0 + (t1 - t0) * q // 3 for q in range(4)]
def period(t): return 0 if t < edges[1] else (1 if t < edges[2] else 2)
b15 = B.agg(m1, 15); n15 = len(b15)
ct = [b[0] + 900 for b in b15]
O15 = [b[1] for b in b15]; H15 = [b[2] for b in b15]; L15 = [b[3] for b in b15]; C15 = [b[4] for b in b15]
E50 = B.ema(C15, 50); A15 = bt2.atr(b15)
tr15 = B.htf_trend(b15, ct); tr60 = B.htf_trend(B.agg(m1, 60), ct)
trend = [a if a == b else 0 for a, b in zip(tr15, tr60)]
# m1 index range of each 15m bar
k_of = []
for i in range(n15):
    a = idx.get(b15[i][0]); k_of.append(a)
print("gold %s -> %s, %d 15m candles" % (U(t0).date(), U(t1).date(), n15)); sys.stdout.flush()

def run(ks, pb, maxadds, step, exitmode, coin=False, seed=1):
    rng = random.Random(seed)
    d = 0; pos = []; stop = 0.0; best = 0.0; pulled = False; pbx = 0.0; adds = 0
    eq = pk = dd = 0.0; per = [[0, 0.0] for _ in range(3)]; ntr = 0; nadd = 0; won = 0; start_t = 0
    def close_all(px, t):
        nonlocal d, pos, eq, pk, dd, ntr, won
        pnl = sum(l * (px - e) * d - l * 0.30 for e, l in pos)   # l in oz (0.01 lot = 1 oz)
        eq += pnl; pk = max(pk, eq); dd = max(dd, pk - eq)
        p = per[period(start_t)]; p[0] += 1; p[1] += pnl; ntr += 1; won += pnl > 0
        d = 0; pos = []
    for i in range(60, n15 - 1):
        ka = k_of[i]
        if ka is None: continue
        kb = k_of[i + 1] if k_of[i + 1] is not None else min(n1, ka + 15)
        # 1) stop check inside this 15m candle, on the 1m path
        if d != 0:
            hit = None
            for j in range(ka, kb):
                if d > 0 and L[j] <= stop: hit = min(O[j], stop); break
                if d < 0 and H[j] >= stop: hit = max(O[j], stop); break
            if hit is not None: close_all(hit, T[j])
        # 2) decisions at the close of candle i (trade at the next 1m open = O[kb])
        if kb >= n1: break
        nxt = O[kb]; atr = A15[i]
        if atr <= 0: continue
        if d == 0:
            s = trend[i]
            if s == 0: continue
            if coin: s = rng.choice((1, -1))
            d = s; pos = [(nxt, 2.0)]; stop = nxt - d * ks * atr; best = nxt; pulled = False; adds = 0; start_t = ct[i]
            pbx = H15[i] if d < 0 else L15[i]
            continue
        if exitmode == "ema" and ((d > 0 and C15[i] < E50[i]) or (d < 0 and C15[i] > E50[i])):
            close_all(nxt, ct[i]); continue
        if d > 0:
            best = max(best, H15[i])
            if best - L15[i] >= pb * atr:
                if not pulled: pbx = L15[i]
                pulled = True; pbx = min(pbx, L15[i])
            resume = pulled and C15[i] > H15[i - 1]
        else:
            best = min(best, L15[i])
            if H15[i] - best >= pb * atr:
                if not pulled: pbx = H15[i]
                pulled = True; pbx = max(pbx, H15[i])
            resume = pulled and C15[i] < L15[i - 1]
        if resume and adds < maxadds:
            adds += 1; nadd += 1
            pos.append((nxt, 2.0 + 100 * step * adds))
            newstop = pbx - d * 0.1 * atr
            stop = max(stop, newstop) if d > 0 else min(stop, newstop)
            pulled = False; best = nxt
    if d != 0: close_all(C[-1], T[-1])          # a trend still open at the end: count it at the last price
    return ntr, won, nadd, eq, dd, per

rows = []
for ks in (1.5, 2.5):
    for pb in (1.0, 1.5, 2.0):
        for maxadds in (0, 3, 6):
            for step in (0.0, 0.01):
                if maxadds == 0 and step > 0: continue
                for exitmode in ("ema", "stop"):
                    r = run(ks, pb, maxadds, step, exitmode)
                    c = run(ks, pb, maxadds, step, exitmode, coin=True)
                    rows.append(((ks, pb, maxadds, step, exitmode), r, c))
    sys.stdout.flush()
real_pos = sum(1 for _, r, _ in rows if r[3] > 0); coin_pos = sum(1 for _, _, c in rows if c[3] > 0)
real_all = sum(1 for _, r, _ in rows if all(p[1] > 0 for p in r[5])); coin_all = sum(1 for _, _, c in rows if all(p[1] > 0 for p in c[5]))
print("\n%d settings | in profit: trend %d, coin flips %d | profit in all 3 periods: trend %d, coin flips %d" % (len(rows), real_pos, coin_pos, real_all, coin_all))
for madd in (0, 3, 6):
    sub = [x for x in rows if x[0][2] == madd]
    print("  max adds %d: trend in profit %d of %d, coin flips %d of %d" % (madd, sum(1 for _, r, _ in sub if r[3] > 0), len(sub), sum(1 for _, _, c in sub if c[3] > 0), len(sub)))
rows.sort(key=lambda x: -x[1][3])
print("\nBest settings (first trade 0.02 lot, $ over 6 months):")
for (ks, pb, madd, step, ex), r, c in rows[:10]:
    n, w, na, eq, dd, per = r
    print("  stop %.1fATR pullback %.1fATR adds %d step +%.2f exit %-4s: %3d trends, %3d adds, won %2d%% | net %+8.0f $ | dip %6.0f $ | P1 %+6.0f P2 %+6.0f P3 %+6.0f | coin flips %+7.0f" % (
        ks, pb, madd, step, ex, n, na, round(100 * w / max(1, n)), eq, dd, per[0][1], per[1][1], per[2][1], c[3]))
