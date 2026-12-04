#!/usr/bin/env python3
"""(bt25) The ladder bot on GOLD, with safety exits, on ~6 months of real Nasdaq 100 (US Tech 100) 1-minute prices (Dukascopy).
Ladder: 20 buy stops above and 20 sell stops below the price, 4 points apart, lots 0.01,0.01,0.02,0.02,...,5.12,5.12.
Close everything when the total profit reaches the target (or the loss reaches the stop), then a new ladder.
Value: $1 per point per 1 lot (0.01 lot = $0.01 per point). Spread 1.5 points unless noted. Start $10,000."""
import sys, os, time, json, gzip, lzma, struct, urllib.request
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
DAYS = 45
U = lambda t: datetime.fromtimestamp(t, timezone.utc)
def duka_day(t, tries=5):
    d = U(t)
    url = "https://datafeed.dukascopy.com/datafeed/USATECHIDXUSD/%04d/%02d/%02d/BID_candles_min_1.bi5" % (d.year, d.month - 1, d.day)
    for a in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=25) as r:
                data = r.read()
            break
        except Exception as e:
            if "404" in str(e): return []
            time.sleep(1.5 * (a + 1))
    else:
        return None
    if not data: return []
    raw = lzma.decompress(data, format=lzma.FORMAT_ALONE); out = []
    for k in range(0, len(raw) - 23, 24):
        sec, o, c, l, h, v = struct.unpack(">IIIIIf", raw[k:k + 24])
        if v > 0: out.append((t + sec, o, h, l, c, v))
    return out


import glob
def _gold_open(t):
    d = U(t); w = d.weekday()
    if w == 5: return False
    if w == 6 and d.hour < 22: return False
    if w == 4 and d.hour >= 21: return False
    return True
m1 = {}
for f in sorted(glob.glob("gold_part_*.json.gz")):
    for x in json.load(gzip.open(f, "rt")): m1[x[0]] = tuple(x)
m1 = [m1[k] for k in sorted(m1) if _gold_open(k)]
print("1-minute candles %d, %s -> %s, price %.0f -> %.0f, avg 1-min range $%.2f" % (
    len(m1), U(m1[0][0]).date(), U(m1[-1][0]).date(), m1[0][4], m1[-1][4], sum(b[2] - b[3] for b in m1) / len(m1)))
sys.stdout.flush()

def run(gap=0.5, levels=20, base=0.01, every=2, tgt=10.0, stop=0.0, spread=0.20, start=10000.0, lock=20, hours=6.0, value=100.0):
    lots = [round(base * 2 ** (i // every), 2) for i in range(levels)]
    buys, sells = [], []                 # open: [entry_price, lots]
    pb, ps = [], []                      # pending: [level_price, lots] (buy levels are ASK prices)
    bal = start; low = start; cycles = won = lost = 0; worst = 0.0; maxlots = 0.0; blown = None; days = {}
    first = [None]; why = {}; lotnights = [0.0]
    def ladder(mid):
        pb[:] = [[mid + gap * (i + 1), lots[i]] for i in range(levels)]
        ps[:] = [[mid - gap * (i + 1), lots[i]] for i in range(levels)]
    def P(p):     # p = bid
        return value * (sum(l * (p - e) for e, l in buys) + sum(l * (e - (p + spread)) for e, l in sells))
    def slope(): return value * (sum(l for _, l in buys) - sum(l for _, l in sells))
    def close_all(p, t, reason="target/stop"):
        nonlocal bal, cycles, won, lost, worst, low, blown
        r = P(p); bal += r; cycles += 1; worst = min(worst, r); first[0] = None; why[reason] = why.get(reason, 0) + 1
        if r > 0: won += 1
        else: lost += 1
        buys.clear(); sells.clear(); low = min(low, bal)
        if bal <= 0 and blown is None: blown = U(t).strftime("%b %d")
        ladder(p + spread / 2)
        k = U(t).strftime("%m-%d"); days[k] = days.get(k, 0.0) + r
    def walk(a, b, t):
        nonlocal maxlots
        while True:
            if (buys or sells):
                Pa = P(a)
                if Pa >= tgt or (stop > 0 and Pa <= -stop): close_all(a, t); return
            if a == b: return
            up = b > a; ev = []
            if up and pb: ev.append((pb[0][0] - spread, "buy"))
            if (not up) and ps: ev.append((ps[0][0], "sell"))
            if buys or sells:
                s = slope(); Pa = P(a)
                if s != 0:
                    for L in ([tgt] + ([-stop] if stop > 0 else [])):
                        px = a + (L - Pa) / s
                        ev.append((px, "basket"))
            ev = [(px, k) for px, k in ev if (px - a) * (b - a) > 0 and abs(px - a) <= abs(b - a) + 1e-9]
            if not ev: return
            px, k = min(ev, key=lambda e: abs(e[0] - a))
            if k == "buy": lv, l = pb.pop(0); buys.append([lv, l])
            elif k == "sell": lv, l = ps.pop(0); sells.append([lv, l])
            maxlots = max(maxlots, sum(x[1] for x in buys) + sum(x[1] for x in sells))
            a = px
            if k in ("buy", "sell") and first[0] is None: first[0] = t
            if lock and len(buys) >= lock and len(sells) >= lock: close_all(a, t, "locked"); return
            if k == "basket": close_all(a, t); return
    ladder(m1[0][1] + spread / 2); prev_t = None; prev_c = None
    for (t, o, h, l, c, v) in m1:
        if blown: break
        if prev_c is not None:
            if t - prev_t > 300:                     # market break: price jumps
                for lv, lt in list(pb):
                    if o + spread >= lv: pb.remove([lv, lt]); buys.append([o + spread, lt])
                for lv, lt in list(ps):
                    if o <= lv: ps.remove([lv, lt]); sells.append([o, lt])
            else:
                walk(prev_c, o, t)
        if hours and first[0] is not None and t - first[0] >= hours * 3600 and (buys or sells): close_all(o, t, "time")
        if (buys or sells) and U(t).hour == 21 and U(t).minute == 0: lotnights[0] += sum(x[1] for x in buys) + sum(x[1] for x in sells)
        path = (o, l, h, c) if c >= o else (o, h, l, c)
        for a2, b2 in zip(path, path[1:]): walk(a2, b2, t)
        prev_t, prev_c = t, c
        if buys or sells: low = min(low, bal + P(c))
    return dict(why=why, lotnights=lotnights[0], bal=bal, low=low, cycles=cycles, won=won, lost=lost, worst=worst, maxlots=maxlots, blown=blown,
                up=sum(1 for x in days.values() if x > 0), days=len(days))

for name, args in (("gap $0.30, +$10", dict(gap=0.30)),
                   ("gap $0.50, +$10", dict(gap=0.50)),
                   ("gap $1, +$10", dict(gap=1.0)),
                   ("gap $2, +$10", dict(gap=2.0)),
                   ("gap $3, +$10", dict(gap=3.0)),
                   ("gap $0.50, +$20", dict(gap=0.50, tgt=20.0)),
                   ("gap $1, +$20", dict(gap=1.0, tgt=20.0)),
                   ("gap $0.50, +$10, 10 levels (max 0.16)", dict(gap=0.50, levels=10, lock=10)),
                   ("gap $1, +$10, 10 levels (max 0.16)", dict(gap=1.0, levels=10, lock=10)),
                   ("gap $0.50, +$10, no exits", dict(gap=0.50, lock=0, hours=0)),
                   ("gap $0.50, +$10, spread 0.30", dict(gap=0.50, spread=0.30)),
                   ("gap $1, +$10, spread 0.30", dict(gap=1.0, spread=0.30))):
    r = run(**args)
    print("%-40s cycles %5d | won %5d, lost %4d | end %8.0f $ | lowest equity %8.0f $ %s| worst cycle %7.0f $ | most lots %.2f | lot-nights %.0f | exits %s | days up %d/%d" % (
        name, r["cycles"], r["won"], r["lost"], r["bal"], r["low"], ("(gone %s) " % r["blown"]) if r["blown"] else "", r["worst"], r["maxlots"],
        r["lotnights"], r["why"], r["up"], r["days"]))
