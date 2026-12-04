#!/usr/bin/env python3
"""(bt37) NonStop every-minute basket on Bitcoin, cent account: every new 1-minute candle opens 5 trades (max 25 open),
ALL close together at +30 USC total profit or -90 USC total loss. Start 10,000 USC. 6 months of BTCUSDT 1m (from bt36).
Trade size per trade q BTC (unknown on the account, so 3 sizes); 1 USC = $0.01, so P&L in USC = q * move * 100.
Cost: 0.04% of price per trade (spread). Inside a candle the path is open-low-high-close (green) or open-high-low-close (red).
Direction for each candle:
  nonstop : latest signal of NonStop's 10 tested BTC m15 setups (if under 4 h old), else the m15+h1 EMA50 trend, else skip
  trend   : m15+h1 EMA50 trend (both agree), else skip
  last    : same way as the last 1-minute candle
  coin    : coin flip (luck baseline)"""
import json, gzip, random, sys
from datetime import datetime, timezone
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("btc186.json.gz", "rt"))]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
print("BTC %d candles %s -> %s, price %.0f -> %.0f" % (n1, U(T[0]).date(), U(T[-1]).date(), C[0], C[-1])); sys.stdout.flush()

m15b = B.agg(m1, 15); h1b = B.agg(m1, 60)
tr15 = B.htf_trend(m15b, T); tr60 = B.htf_trend(h1b, T)
trend = [a if a == b else 0 for a, b in zip(tr15, tr60)]

# NonStop's 10 tested Bitcoin setups (m15): strategy, trend filter, London+NY hours
TESTED = [("snr", 0, 1), ("pullback", 1, 0), ("bb", 0, 0), ("pullback", 0, 0), ("snr", 0, 1), ("pinbar", 1, 0),
          ("sweep", 1, 0), ("sweep", 1, 0), ("sweep", 1, 0), ("sweep", 1, 0)]
FN = dict(B.STRATS)
d = B.Ind(m15b); ct = [b[0] + 900 for b in m15b]
c15 = B.htf_trend(m15b, ct); c60 = B.htf_trend(h1b, ct)
sigs = []
for i in range(110, len(m15b) - 1):
    t = ct[i]
    for name, tf_, ses in set(TESTED):
        s = FN[name](d, i)
        if not s: continue
        if tf_ and not (c15[i] == s and c60[i] == s): continue
        if ses and not (7 <= U(t).hour < 17): continue
        sigs.append((t, s))
sigs.sort()
print("NonStop signals: %d (%.1f a day)" % (len(sigs), len(sigs) / 186.0)); sys.stdout.flush()
nonstop = [0] * n1; j = 0; last = None
for k in range(n1):
    while j < len(sigs) and sigs[j][0] <= T[k]: last = sigs[j]; j += 1
    nonstop[k] = last[1] if last and T[k] - last[0] < 240 * 60 else trend[k]

def run(mode, q, per=5, maxopen=25, tgt=30.0, stp=90.0, start=10000.0, seed=1):
    rng = random.Random(seed); f = q * 100.0          # USC per $1 move per trade
    bal = start; pk = start; dd = 0.0; A = 0.0; Bc = 0.0; n_open = 0; won = lost = 0; blown = None; mon = {}
    for k in range(1, n1):
        # new candle: add trades at its open
        if mode == "nonstop": s = nonstop[k]
        elif mode == "trend": s = trend[k]
        elif mode == "last": s = 1 if C[k - 1] > O[k - 1] else (-1 if C[k - 1] < O[k - 1] else 0)
        else: s = rng.choice((1, -1))
        add = min(per, maxopen - n_open) if s else 0
        if add > 0:
            e = O[k]; cost = 0.0004 * e * f
            A += s * f * add; Bc += add * (-s * f * e - cost); n_open += add
        if n_open == 0: continue
        # walk the candle; close all at the first crossing of +tgt or -stp
        path = (O[k], L[k], H[k], C[k]) if C[k] >= O[k] else (O[k], H[k], L[k], C[k])
        hit = None
        for a, b in zip(path, path[1:]):
            pa, pb = A * a + Bc, A * b + Bc
            if pa >= tgt or pa <= -stp: hit = pa; break
            if pb >= tgt: hit = tgt; break        # crossing: closes at the target (no overshoot)
            if pb <= -stp: hit = -stp; break
        if hit is not None:
            bal += hit; won += hit > 0; lost += hit <= 0
            mk = U(T[k]).strftime("%m"); mon[mk] = mon.get(mk, 0.0) + hit
            A = Bc = 0.0; n_open = 0
            pk = max(pk, bal); dd = max(dd, pk - bal)
            if bal <= 0 and blown is None: blown = U(T[k]).date(); break
    return won, lost, bal - start, dd, blown, mon

print("\nStart 10,000 USC. Close all at +30 / -90 USC. 5 trades per 1-minute candle, max 25 open.")
for q, note in ((0.0001, "0.0001 BTC per trade: +30 USC needs a ~$600 move with 5 trades"),
                (0.001, "0.001 BTC per trade: +30 USC needs a ~$60 move with 5 trades"),
                (0.01, "0.01 BTC per trade: spread alone of 5 trades is about -100 USC")):
    print("\n%s" % note)
    for mode in ("nonstop", "trend", "last", "coin"):
        w, l, net, dd, blown, mon = run(mode, q)
        n = w + l
        print("  %-8s baskets %6d (%5.1f/day) | won %3d%% | net %+9.0f USC | worst dip %7.0f USC%s | by month: %s" % (
            mode, n, n / 186.0, round(100 * w / max(1, n)), net, dd, ("  BLOWN on %s" % blown) if blown else "",
            " ".join("%s %+.0f" % kv for kv in sorted(mon.items()))))
        sys.stdout.flush()
