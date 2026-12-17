#!/usr/bin/env python3
"""(bt46) The user's 3-minute basket on 6 months of real gold, standard account from $500, 0.01 lot (= 1 oz) trades:
- every new 3-minute candle with no basket open: 1 trade in the 15m + 1h EMA 50 trend direction (15m trend if they disagree)
- price goes AGAINST the last trade by 1 x ATR(3m): add another 0.01 trade the same way (averaging), max 10 trades
- price goes WITH the last trade by 0.5 x ATR(3m): add another trade (trend following), within the same limit
- close ALL when the total profit reaches the target ($1 or $2), or at the emergency stop (basket loss = 15% of balance)
Cost $0.30 per trade. Inside a 1-minute candle the path is open-low-high-close (green) or open-high-low-close (red).
Luck check: same rules with coin-flip direction for the first trade."""
import json, gzip, random, sys
from datetime import datetime, timezone
import backtest as B, bt2

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]; O = [b[1] for b in m1]; H = [b[2] for b in m1]; L = [b[3] for b in m1]; C = [b[4] for b in m1]
b3 = B.agg(m1, 3); a3 = bt2.atr(b3); t3 = {b[0]: i for i, b in enumerate(b3)}
ts = T[:]
tr15 = B.htf_trend(B.agg(m1, 15), ts); tr60 = B.htf_trend(B.agg(m1, 60), ts)
print("gold %s -> %s" % (U(T[0]).date(), U(T[-1]).date())); sys.stdout.flush()
COST = 0.30

def run(tp, adv=1.0, fav=0.5, maxn=10, stop_pct=0.15, start=500.0, coin=False, seed=3):
    rng = random.Random(seed)
    bal = start; pk = start; dd = 0.0; legs = []; s = 0; last = 0.0; atr = 0.0
    nb = won = stopped = 0; mon = {}; blown = None
    for k in range(1, n1):
        i3 = t3.get(T[k])
        if not legs and i3 is not None and i3 > 20:
            s = tr15[k] if tr15[k] == tr60[k] else tr15[k]
            if coin: s = rng.choice((1, -1))
            if s != 0 and a3[i3 - 1] > 0:
                atr = a3[i3 - 1]; legs = [O[k]]; last = O[k]
        if not legs: continue
        path = (O[k], L[k], H[k], C[k]) if C[k] >= O[k] else (O[k], H[k], L[k], C[k])
        closed = None
        for a, b in zip(path, path[1:]):
            n = len(legs); X = sum(legs)
            ptp = (X + s * (tp + n * COST)) / n            # total = +tp
            lim = bal * stop_pct
            pst = (X + s * (n * COST - lim)) / n           # total = -lim
            hi, lo = max(a, b), min(a, b)
            if (s > 0 and hi >= ptp and b > a) or (s < 0 and lo <= ptp and b < a): closed = tp; break
            if (s > 0 and lo <= pst and b < a) or (s < 0 and hi >= pst and b > a): closed = -lim; break
            # adds
            if n < maxn:
                lv_adv = last - s * adv * atr; lv_fav = last + s * fav * atr
                if (s > 0 and lo <= lv_adv and b < a) or (s < 0 and hi >= lv_adv and b > a): legs.append(lv_adv); last = lv_adv
                elif (s > 0 and hi >= lv_fav and b > a) or (s < 0 and lo <= lv_fav and b < a): legs.append(lv_fav); last = lv_fav
        if closed is not None:
            bal += closed; nb += 1; won += closed > 0; stopped += closed < 0
            mk = U(T[k]).strftime("%m"); mon[mk] = mon.get(mk, 0.0) + closed
            pk = max(pk, bal); dd = max(dd, pk - bal); legs = []
            if bal <= 50 and blown is None: blown = U(T[k]).date(); break
    return nb, won, stopped, bal, dd, blown, mon

print("\nStart $500, 0.01 lot per trade (standard), max 10 trades, emergency stop 15% of balance:")
for tp in (1.0, 2.0):
    for coin in (False, True):
        nb, w, st, bal, dd, blown, mon = run(tp, coin=coin)
        print("  TP $%.0f %-6s: %5d baskets (%.0f/day) | won %3d%% | emergency stops %3d | $500 -> $%7.0f | worst dip $%5.0f%s | by month: %s" % (
            tp, "coin" if coin else "trend", nb, nb / 130.0, round(100 * w / max(1, nb)), st, bal, dd, ("  BLOWN %s" % blown) if blown else "",
            " ".join("%s %+.0f" % kv for kv in sorted(mon.items()))))
        sys.stdout.flush()
print("\nWithout the emergency stop (max 10 trades, basket held until +TP):")
for tp in (1.0, 2.0):
    nb, w, st, bal, dd, blown, mon = run(tp, stop_pct=0.95)
    print("  TP $%.0f trend : %5d baskets | won %3d%% | $500 -> $%7.0f | worst dip $%5.0f%s" % (tp, nb, round(100 * w / max(1, nb)), bal, dd, ("  BLOWN %s" % blown) if blown else ""))
