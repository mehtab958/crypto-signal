#!/usr/bin/env python3
"""(bt50) DERIV BOOM 1000 / CRASH 1000: real 1-minute candles from Deriv's public API (ticks_history), ~120 days.
Boom 1000 drifts down slowly with an up-spike on average every 1,000 ticks; Crash 1000 is the mirror.
Strategies (Boom shown; Crash mirrored), cost = one spread per trade (Deriv MT5 min spread ~1.27 points on Boom 1000):
  DRIFT   : trade WITH the drift (Boom: sell) at a candle open, hold H minutes, emergency stop k x spike size
  SPIKE   : trade FOR the spike (Boom: buy) after N quiet minutes (no spike), hold until a spike or M minutes
  CLASSIC : the 13 classic setups on 5-minute candles with ATR stop / target, vs coin flips
Everything is also run with coin-flip direction (luck check). Results in index points per 1 lot-point."""
import json, sys, time, random, os, gzip
import numpy as np

def fetch(symbol, days=120):
    import websocket
    ws = None
    for host in ("ws.derivws.com", "ws.binaryws.com", "green.derivws.com", "blue.derivws.com", "red.derivws.com"):
        for app in ("1089", "16929"):
            for origin in (None, "https://app.deriv.com"):
                try:
                    ws = websocket.create_connection("wss://%s/websockets/v3?app_id=%s&l=EN" % (host, app), timeout=30, origin=origin)
                    print("connected to", host, "app", app, "origin", origin); break
                except Exception as ex:
                    print("could not connect to", host, app, origin, str(ex)[:80])
            if ws: break
        if ws: break
    if ws is None: return []
    out = {}; end = "latest"; target = int(time.time()) - days * 86400
    while True:
        ws.send(json.dumps({"ticks_history": symbol, "style": "candles", "granularity": 60, "count": 5000, "end": end, "start": 1, "adjust_start_time": 1}))
        r = json.loads(ws.recv())
        if "error" in r: print("API error", r["error"]); break
        cs = r.get("candles", [])
        if not cs: break
        for c in cs: out[int(c["epoch"])] = (int(c["epoch"]), float(c["open"]), float(c["high"]), float(c["low"]), float(c["close"]))
        first = min(int(c["epoch"]) for c in cs)
        if first <= target or len(cs) < 10: break
        end = first - 60
        time.sleep(0.3)
    ws.close()
    return [out[k] for k in sorted(out)]

COST = {"BOOM1000": 1.27, "CRASH1000": 1.27}
for sym, spike_dir in (("BOOM1000", 1), ("CRASH1000", -1)):
    fn = sym.lower() + ".json.gz"
    if os.path.exists(fn): m1 = [tuple(x) for x in json.load(gzip.open(fn, "rt"))]
    else:
        m1 = fetch(sym); json.dump(m1, gzip.open(fn, "wt"))
    n = len(m1)
    if n < 1000: print(sym, "not enough data", n); continue
    O = np.array([b[1] for b in m1]); H = np.array([b[2] for b in m1]); L = np.array([b[3] for b in m1]); C = np.array([b[4] for b in m1])
    rng = H - L; med = float(np.median(rng)); cost = COST[sym]
    spike = (H - O > 8 * med) if spike_dir > 0 else (O - L > 8 * med)
    sp_idx = np.nonzero(spike)[0]
    sizes = (H - O)[sp_idx] if spike_dir > 0 else (O - L)[sp_idx]
    print("\n==== %s: %d one-minute candles (%.0f days), price %.1f -> %.1f | median candle range %.2f | spikes %d (one per %.0f min), median spike %.1f points, cost %.2f per trade" % (
        sym, n, n / 1440, C[0], C[-1], med, len(sp_idx), n / max(1, len(sp_idx)), float(np.median(sizes)) if len(sizes) else 0, cost))
    drift_per_min = float(np.mean((C - O)[~spike]))
    print("  average move per quiet minute %+.3f points, average spike %+.1f -> expected move per minute about %+.3f" % (
        drift_per_min, float(np.mean((C - O)[spike])) if len(sp_idx) else 0, float(np.mean(C - O))))
    sys.stdout.flush()
    R = random.Random(5)

    def hold_trade(k, d, hold, stop):
        """enter at O[k], direction d, exit after `hold` minutes or at the stop (price units)"""
        e = O[k]; end = min(n, k + hold)
        for j in range(k, end):
            adverse = (e - L[j]) if d > 0 else (H[j] - e)
            if stop > 0 and adverse >= stop: return -stop - cost, j
        return (C[end - 1] - e) * d - cost, end - 1

    print("  DRIFT (with the drift, every minute when flat):")
    for hold in (5, 15, 60, 240):
        for stopk in (0.0, 0.5, 1.0):
            stop = stopk * float(np.median(sizes)) if len(sizes) else 0
            for coin in (0, 1):
                k = 50; tot = 0.0; nt = w = 0; worst = 0.0; eq = 0.0; pk = 0.0
                while k < n - 1:
                    d = -spike_dir if not coin else R.choice((1, -1))
                    p, j = hold_trade(k, d, hold, stop); tot += p; nt += 1; w += p > 0; eq += p; pk = max(pk, eq); worst = max(worst, pk - eq); k = j + 1
                print("    hold %3d min, stop %s %-5s: %5d trades won %2d%% total %+9.1f points (%+.2f per trade) | worst dip %.0f" % (
                    hold, ("%.1fx spike" % stopk) if stopk else "none     ", "coin" if coin else "drift", nt, round(100 * w / max(1, nt)), tot, tot / max(1, nt), worst))
            sys.stdout.flush()

    print("  SPIKE hunting (for the spike after N quiet minutes, hold up to M minutes, exit at the first spike):")
    for quiet in (30, 60, 120):
        for M in (15, 60):
            for coin in (0, 1):
                k = 200; tot = 0.0; nt = w = 0
                while k < n - 1:
                    if spike[k - quiet:k].any(): k += 1; continue
                    d = spike_dir if not coin else R.choice((1, -1))
                    e = O[k]; end = min(n, k + M); px = C[end - 1]; jx = end - 1
                    for j in range(k, end):
                        if spike[j]: px = C[j]; jx = j; break
                    p = (px - e) * d - cost; tot += p; nt += 1; w += p > 0; k = jx + 1
                print("    quiet %3d min, hold up to %2d min %-5s: %5d trades won %2d%% total %+9.1f points (%+.2f per trade)" % (
                    quiet, M, "coin" if coin else "spike", nt, round(100 * w / max(1, nt)), tot, tot / max(1, nt)))
            sys.stdout.flush()

    print("  CLASSIC setups on 5-minute candles (stop 2 ATR, target 2x), vs coin flips:")
    sys.path.insert(0, ".")
    import backtest as B
    bars5 = B.agg([(b[0], b[1], b[2], b[3], b[4], 1.0) for b in m1], 5)
    d5 = B.Ind(bars5)
    TR = [0.0] + [max(bars5[i][2] - bars5[i][3], abs(bars5[i][2] - bars5[i - 1][4]), abs(bars5[i][3] - bars5[i - 1][4])) for i in range(1, len(bars5))]
    idx = {b[0]: i for i, b in enumerate(m1)}
    pos_real = pos_coin = 0
    for name, fnc in B.STRATS:
        res = {0: [0, 0.0], 1: [0, 0.0]}
        for coin in (0, 1):
            busy = 0
            for i in range(60, len(bars5) - 1):
                s = fnc(d5, i)
                if not s: continue
                k = idx.get(bars5[i][0] + 300)
                if k is None or k < busy: continue
                atr = sum(TR[i - 13:i + 1]) / 14
                if atr <= 0: continue
                d = s if not coin else R.choice((1, -1))
                e = O[k]; sd = 2 * atr; td = 2 * sd; end = min(n, k + 240); p = None
                for j in range(k, end):
                    if d > 0:
                        if L[j] <= e - sd: p = -sd; break
                        if H[j] >= e + td: p = td; break
                    else:
                        if H[j] >= e + sd: p = -sd; break
                        if L[j] <= e - td: p = td; break
                if p is None: p = (C[end - 1] - e) * d; j = end - 1
                res[coin][0] += 1; res[coin][1] += p - cost; busy = j + 1
        pos_real += res[0][1] > 0; pos_coin += res[1][1] > 0
        print("    %-10s real %4d trades %+9.1f points | coin %4d trades %+9.1f points" % (name, res[0][0], res[0][1], res[1][0], res[1][1]))
    print("    classic setups in profit: real %d of 13, coin flips %d of 13" % (pos_real, pos_coin))
    sys.stdout.flush()

    # ---------------- the user's idea: LAYERS with growing lots, close all at the spike
    print("  LAYERS for the spike: a layer every 5 minutes (lots growing), close ALL at the first spike; Deriv MT5 min lot 0.2,")
    print("  $1 per point per 1 lot, spread %.2f points per layer; emergency close at 50%% of balance:" % cost)
    for start in (100.0, 500.0):
        for mult, label in ((1.0, "same lot"), (1.5, "x1.5 each layer"), (2.0, "x2 each layer")):
            for maxl in (6, 12):
                bal = start; pk = start; dd = 0.0; cycles = won = 0; blown = None; k = 100
                while k < n - 1 and bal > 0:
                    layers = []; j = k; closed = False
                    while j < n:
                        if (j - k) % 5 == 0 and len(layers) < maxl:
                            lot = 0.2 * (mult ** len(layers)); layers.append((O[j], lot))
                        pnl_now = sum(l * (C[j] - e) * spike_dir for e, l in layers) - sum(l * cost for _, l in layers)
                        if spike[j]:
                            bal += pnl_now; closed = True; won += pnl_now > 0; break
                        worst = sum(l * ((L[j] if spike_dir > 0 else H[j]) - e) * spike_dir for e, l in layers) - sum(l * cost for _, l in layers)
                        if worst <= -0.5 * bal:
                            bal += worst; closed = True; break
                        j += 1
                    cycles += 1; pk = max(pk, bal); dd = max(dd, (pk - bal) / pk if pk > 0 else 0)
                    if bal <= start * 0.1 and blown is None: blown = j; break
                    k = j + 1
                print("    $%4.0f start, %-16s max %2d layers: %4d cycles, %3d%% closed in profit | end $%8.0f | worst dip %3.0f%%%s" % (
                    start, label, maxl, cycles, round(100 * won / max(1, cycles)), bal, 100 * dd,
                    ("  BLOWN after %.0f days" % (blown / 1440)) if blown is not None else ""))
                sys.stdout.flush()
