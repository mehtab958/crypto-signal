#!/usr/bin/env python3
"""Why is GoldBasketScalper not trading? Its exact entry rules on the last days of 1-minute gold (PAXG)."""
from bisect import bisect_right
from datetime import datetime, timezone
import backtest as B
B.DAYS = 12
m1 = [b for b in B.fetch() if B.gold_open(b[0])]
m5 = B.agg(m1, 5); m15 = B.agg(m1, 15)
o5 = [b[0] for b in m5]; o15 = [b[0] for b in m15]
r5 = B.rsi([b[4] for b in m5], 7)
c15 = [b[4] for b in m15]; f = B.ema(c15, 50); s = B.ema(c15, 200)
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
def trend(t):
    j = bisect_right(o15, t - 900) - 1
    if f[j] > s[j] and c15[j] > s[j]: return 1, j
    if f[j] < s[j] and c15[j] < s[j]: return -1, j
    return 0, j
day0 = m1[-1][0] // 86400 * 86400 - 86400      # yesterday 00:00 UTC to now
print("last candle %s UTC, price %.2f" % (U(m1[-1][0]), m1[-1][4]))
print("hour(UTC)  trend   EMA50    EMA200   close   RSI range   signals")
sig_all = []
for hstart in range(day0, m1[-1][0] + 1, 3600):
    tr_set = set(); rs = []; sigs = []
    for i in range(1, len(m5)):
        T = o5[i]
        if not (hstart <= T < hstart + 3600): continue
        tr, j = trend(T); tr_set.add(tr); rs.append(r5[i - 1])
        a, b = r5[i - 2], r5[i - 1]
        if tr == 1 and a < 35 <= b: sigs.append("BUY %s" % U(T).strftime("%H:%M"))
        if tr == -1 and a > 65 >= b: sigs.append("SELL %s" % U(T).strftime("%H:%M"))
    if not rs: continue
    tr, j = trend(hstart + 3599)
    name = {1: "UP", -1: "DOWN", 0: "NONE"}[tr]
    print("%s  %-5s %8.2f %8.2f %8.2f  %5.1f-%5.1f  %s" % (U(hstart).strftime("%m-%d %H"), name, f[j], s[j], c15[j], min(rs), max(rs), ", ".join(sigs)))
    sig_all += sigs
print("signals in this window: %d" % len(sig_all))
tr, j = trend(m1[-1][0] + 60)
print("NOW: trend %s | EMA50 %.2f EMA200 %.2f last m15 close %.2f | m5 RSI(7) last two closed bars %.1f, %.1f"
      % ({1: "UP", -1: "DOWN", 0: "NONE"}[tr], f[j], s[j], c15[j], r5[-3], r5[-2]))
