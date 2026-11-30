#!/usr/bin/env python3
"""GoldBasketScalper (user's cBot) with its exact default settings, on ~6 months of 1-minute PAXG
(1 PAXG = 1 oz gold = 0.01 lot XAUUSD, so $1 of move on 0.01 lot = $1).
Rules copied from the C# code:
  trend  = m15 EMA50 > EMA200 and close > EMA200 (sell: the opposite), last closed m15 bar
  signal = m5 RSI(7) crosses back above 35 (buy, uptrend) / below 65 (sell, downtrend), checked only
           on the first tick of each new m5 bar, and only when no basket is open
  lots   = 0.01 per $1000 balance, then x1.4 per added trade (rounded to 0.01), max 7 trades
  adds   = when price is max(ATR14exp(m5) x1.0, $2) x 1.15^(n-1) beyond the worst entry
  exit   = basket net profit >= $1 x total oz -> trail, close when profit falls 30% from its peak
  re-entry right after a win if the m15 trend still agrees (any time, no new signal needed)
  hard stop: basket loss >= 20% of balance -> close all, no new baskets until the next UTC day
  daily loss: equity <= 70% of the day's starting balance -> close all, stop for the day
  new baskets 01-21 UTC; Friday none from 18 UTC, close everything at 20 UTC
Costs: spread + commission per oz (0.01 lot) per trade, two levels shown.
Inside each 1-minute candle price moves open-low-high-close (green) or open-high-low-close (red),
continuously, so adds, stops and trailing exits fill at their exact level (no slippage)."""
import math
from bisect import bisect_right
from datetime import datetime, timezone
import backtest as B

import os, lzma, struct, time, urllib.request
from concurrent.futures import ThreadPoolExecutor
SRC = os.environ.get("SRC", "paxg")
B.DAYS = 186

def duka_day(t):
    """Dukascopy XAUUSD 1-minute BID candles for one UTC day (month is 0-based in their URL)."""
    d = datetime.fromtimestamp(t, timezone.utc)
    url = "https://datafeed.dukascopy.com/datafeed/XAUUSD/%04d/%02d/%02d/BID_candles_min_1.bi5" % (d.year, d.month - 1, d.day)
    for a in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=30) as r:
                data = r.read()
            break
        except Exception as e:
            if "404" in str(e): return []
            time.sleep(2 + a)
    else:
        return None
    if not data: return []
    raw = lzma.decompress(data, format=lzma.FORMAT_ALONE)
    out = []
    for k in range(0, len(raw) - 23, 24):
        sec, o, c, l, h, v = struct.unpack(">IIIIIf", raw[k:k + 24])
        if v > 0: out.append((t + sec, o / 1000, h / 1000, l / 1000, c / 1000, v))
    return out

if SRC == "duka":
    day0 = int(time.time()) // 86400 * 86400 - B.DAYS * 86400
    with ThreadPoolExecutor(8) as ex:
        days = list(ex.map(duka_day, [day0 + k * 86400 for k in range(B.DAYS + 1)]))
    print("Dukascopy days fetched: %d ok, %d failed" % (sum(1 for x in days if x is not None), sum(1 for x in days if x is None)))
    raw = [b for x in days if x for b in x]
    print("sample candle:", raw[len(raw) // 2])
else:
    raw = B.fetch()
m1 = [b for b in raw if B.gold_open(b[0])]
print("DATA: %s" % ("real XAUUSD (Dukascopy)" if SRC == "duka" else "PAXG token (Binance)"))
m5 = B.agg(m1, 5); m15 = B.agg(m1, 15)
o5 = [b[0] for b in m5]; o15 = [b[0] for b in m15]
rsi5 = B.rsi([b[4] for b in m5], 7)

def atr_exp(bars, n):
    out, e, k = [], None, 2 / (n + 1)
    for i, b in enumerate(bars):
        pc = bars[i - 1][4] if i else b[4]
        tr = max(b[2] - b[3], abs(b[2] - pc), abs(b[3] - pc))
        e = tr if e is None else tr * k + e * (1 - k)
        out.append(e)
    return out
atr5 = atr_exp(m5, 14)
c15 = [b[4] for b in m15]; f15 = B.ema(c15, 50); s15 = B.ema(c15, 200)

def last5(t): return bisect_right(o5, t - 300) - 1      # last m5 bar closed by time t
def last15(t): return bisect_right(o15, t - 900) - 1

def trend(t):
    j = last15(t)
    if j < 202: return 0
    if f15[j] > s15[j] and c15[j] > s15[j]: return 1
    if f15[j] < s15[j] and c15[j] < s15[j]: return -1
    return 0

def signal(t):
    j = last5(t)
    if j < 20: return 0
    tr = trend(t); r1, r2 = rsi5[j], rsi5[j - 1]
    if tr == 1 and r2 < 35 and r1 >= 35: return 1
    if tr == -1 and r2 > 65 and r1 <= 65: return -1
    return 0

def step_need(t, count):
    j = last5(t); a = atr5[j] if j >= 0 else 0
    return max(a * 1.0, 2.0) * 1.15 ** max(count - 1, 0)

def units_for(balance, level):
    base = max(1, math.floor(balance / 1000 * 1 + 0.5))          # 0.01 lot per $1000 = 1 oz per $1000
    return max(1, math.floor(base * 1.4 ** level + 0.5))

def utc(t): return datetime.fromtimestamp(t, timezone.utc)

def run(COST, START=1000.0, verbose=False):
    bal = START
    pos = []; d = 0; extreme = 0.0; armed = False; peak = 0.0
    day = None; day_start = bal; locked = False
    last_close = -1; last_dir = 0; reenter = False; last_bucket = None
    baskets = []; cur = None
    eq_peak = bal; max_dd = 0.0; max_dd_pct = 0.0
    month_end = {}

    def U(): return sum(u for _, u in pos)
    def S(): return sum(u * e for e, u in pos)
    def profit(p):
        u = U(); return d * (u * p - S()) - COST * u
    def price_at(x):                     # price where basket profit == x
        u = U(); return S() / u + d * (x + COST * u) / u

    def close(p, t, reason, win):
        nonlocal bal, pos, armed, peak, last_close, last_dir, reenter, cur
        pr = profit(p); bal += pr
        cur.update(end=t, pnl=pr, reason=reason, n=len(pos), oz=U())
        baskets.append(cur); cur = None
        pos = []; armed = False; peak = 0.0
        last_close = t; last_dir = d; reenter = win

    def track(p):
        nonlocal eq_peak, max_dd, max_dd_pct
        eq = bal + (profit(p) if pos else 0.0)
        if eq > eq_peak: eq_peak = eq
        if eq_peak - eq > max_dd: max_dd = eq_peak - eq
        if (eq_peak - eq) / eq_peak > max_dd_pct: max_dd_pct = (eq_peak - eq) / eq_peak

    def point(p, t):
        """Checks at a single tick (used for the bar open, which can gap)."""
        nonlocal armed, peak, locked, extreme
        if not pos: return
        pr = profit(p)
        if bal + pr <= day_start * 0.7:
            close(p, t, "daily loss", False); locked = True; return
        if pr <= -bal * 0.20:
            close(p, t, "HARD STOP", False); locked = True; return
        w = utc(t)
        if w.weekday() == 4 and w.hour >= 20:
            close(p, t, "Friday close", False); return
        if pr >= U() * 1.0: armed = True
        if armed:
            peak = max(peak, pr)
            if pr <= peak * 0.7: close(p, t, "trailed win", True)
            return
        if len(pos) < 7 and pr < 0:
            dist = (extreme - p) * d
            if dist >= step_need(t, len(pos)):
                pos.append((p, units_for(bal, len(pos)))); extreme = p

    def walk(pa, pb, t):
        """Continuous move from pa to pb with a basket open: fire events at their exact level."""
        nonlocal armed, peak, locked, extreme
        p = pa
        while pos and p != pb:
            m = 1 if pb > p else -1
            if m == d:                                   # moving in favour
                if not armed:
                    q = price_at(U() * 1.0)
                    if (q - p) * m <= 0: armed = True
                    elif (pb - q) * m >= 0: armed = True; peak = profit(q); p = q; continue
                    else: p = pb; continue
                peak = max(peak, profit(pb)); p = pb; continue
            # moving against: candidate events, nearest first; ties keep code order
            ev = [(price_at(day_start * 0.7 - bal), 0, "daily loss"),
                  (price_at(-bal * 0.20), 1, "HARD STOP")]
            if armed: ev.append((price_at(peak * 0.7), 2, "trailed win"))
            elif len(pos) < 7: ev.append((extreme - d * step_need(t, len(pos)), 3, "add"))
            ev = [(q, k, r) for q, k, r in ev if (pb - q) * m >= 0]      # reached within this segment (or already passed)
            if not ev: p = pb; continue
            q, k, r = min(ev, key=lambda e: (max(0.0, (e[0] - p) * m), e[1]))
            q = q if (q - p) * m > 0 else p
            if k == 3:
                pos.append((q, units_for(bal, len(pos)))); extreme = q; p = q; continue
            close(q, t, r, k == 2)
            if k in (0, 1): locked = True
            return

    prev_c = None
    for (t, o, h, l, c, v) in m1:
        dd = t // 86400
        if dd != day: day = dd; day_start = bal; locked = False
        bucket = t // 300; new_bar = bucket != last_bucket; last_bucket = bucket
        # ---- first tick of this minute (may gap from the last close)
        if pos:
            point(o, t)
        if not pos:
            if bal <= day_start * 0.7: locked = True
            sig = signal(t) if new_bar else 0
            chain = False
            if sig == 0 and reenter and trend(t) == last_dir and last_dir != 0:
                sig = last_dir; chain = True
            w = utc(t)
            if (sig and not locked and 1 <= w.hour < 21 and not (w.weekday() == 4 and w.hour >= 18)
                    and t > last_close):
                d = sig; pos = [(o, units_for(bal, 0))]; extreme = o; armed = False; peak = 0.0
                reenter = False
                cur = dict(start=t, dir=d, chain=chain)
        # ---- the rest of the minute
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a, b2 in zip(path, path[1:]):
            if pos: walk(a, b2, t)
            track(b2)
        month_end[utc(t).strftime("%Y-%m")] = bal + (profit(c) if pos else 0.0)
    if pos: close(m1[-1][4], m1[-1][0], "end of test (open)", False)
    return bal, baskets, max_dd, max_dd_pct, month_end

print("1-minute gold candles: %d, %s to %s" % (len(m1), utc(m1[0][0]).date(), utc(m1[-1][0]).date()))
_dr = {}
for b in m1:
    k = b[0] // 86400; r = _dr.setdefault(k, [b[2], b[3]]); r[0] = max(r[0], b[2]); r[1] = min(r[1], b[3])
print("price %.0f -> %.0f | avg m5 ATR $%.2f | avg daily range $%.1f | avg 1-min candle range $%.2f" % (
    m1[0][4], m1[-1][4], sum(atr5[200:]) / len(atr5[200:]), sum(h - l for h, l in _dr.values()) / len(_dr),
    sum(b[2] - b[3] for b in m1) / len(m1)))
for COST in (0.30, 0.15):
    bal, bk, mdd, mddp, me = run(COST)
    wins = [b for b in bk if b["pnl"] > 0]; losses = [b for b in bk if b["pnl"] <= 0]
    hs = [b for b in bk if b["reason"] == "HARD STOP"]; dl = [b for b in bk if b["reason"] == "daily loss"]
    fr = [b for b in bk if b["reason"] == "Friday close"]
    print("\n================ cost $%.2f per 0.01 lot per trade, start $1000 ================" % COST)
    print("End balance $%.2f (%+.1f%%) | baskets %d | won %d (%.1f%%) | hard stops %d | daily-loss stops %d | Friday closes %d"
          % (bal, (bal / 1000 - 1) * 100, len(bk), len(wins), 100 * len(wins) / max(1, len(bk)), len(hs), len(dl), len(fr)))
    print("Total won $%.2f, avg win $%.2f | total lost $%.2f | worst basket $%.2f | max drawdown $%.2f (%.1f%%)"
          % (sum(b["pnl"] for b in wins), sum(b["pnl"] for b in wins) / max(1, len(wins)),
             sum(b["pnl"] for b in losses), min(b["pnl"] for b in bk), mdd, 100 * mddp))
    print("Baskets by trades used: " + "  ".join("%d:%d" % (k, sum(1 for b in bk if b["n"] == k)) for k in range(1, 8)))
    print("Win rate by trades used: " + "  ".join("%d:%s" % (k, ("%d%%" % round(100 * sum(1 for b in bk if b["n"] == k and b["pnl"] > 0) / max(1, sum(1 for b in bk if b["n"] == k)))) if any(b["n"] == k for b in bk) else "-") for k in range(1, 8)))
    print("Month-end equity: " + "  ".join("%s $%.0f" % (m, x) for m, x in sorted(me.items())))
    mon = {}
    for b in bk:
        k = utc(b["start"]).strftime("%Y-%m"); r = mon.setdefault(k, [0, 0, 0, 0.0])
        r[0] += 1; r[1] += b["pnl"] > 0; r[2] += b["reason"] in ("HARD STOP", "daily loss"); r[3] += b["pnl"]
    print("Month     baskets  won  stops   net $")
    for k in sorted(mon): print("%s  %7d %4d %6d %8.2f" % (k, *mon[k]))
    print("Big losses (hard stop / daily loss):")
    for b in hs + dl:
        print("  %s %s %d trades %.2f lots  %+.2f  (held %.0f min)" % (utc(b["start"]).strftime("%Y-%m-%d %H:%M"),
              "BUY " if b["dir"] > 0 else "SELL", b["n"], b["oz"] / 100, b["pnl"], (b["end"] - b["start"]) / 60))
