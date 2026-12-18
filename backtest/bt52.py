#!/usr/bin/env python3
"""(bt52) One trade at a time on gold, 0.03 lot, close at +$10 or -$10 (= $3.33 price move), then open the next one
immediately. Which way should each new trade go?  Real gold 1m path, spread cost $0.30/oz ($0.90 per trade at 0.03)."""
import json, gzip, sys, random, ctypes, subprocess
from datetime import datetime, timezone
import numpy as np
import backtest as B

U = lambda t: datetime.fromtimestamp(t, timezone.utc)
m1 = [tuple(x) for x in json.load(gzip.open("gold180.json.gz", "rt")) if B.gold_open(x[0])]
m1.sort(); n1 = len(m1)
T = [b[0] for b in m1]
O = np.array([b[1] for b in m1]); H = np.array([b[2] for b in m1]); L = np.array([b[3] for b in m1]); C = np.array([b[4] for b in m1])
print("gold %s -> %s  open %.0f close %.0f" % (U(T[0]).date(), U(T[-1]).date(), O[0], C[-1])); sys.stdout.flush()
LOT_OZ = 3.0; USD = 10.0; D = USD / LOT_OZ; COST = 0.30 * LOT_OZ

open("walk1.c", "w").write(r"""
int walk1(int n, const double*O, const double*H, const double*L, const double*C, int k, int s, double d, double*pnl){
  double e=O[k], sl=e-s*d, tp=e+s*d;
  for(int j=k;j<n;j++){
    double pth[4]; pth[0]=O[j]; if(C[j]>=O[j]){pth[1]=L[j];pth[2]=H[j];} else {pth[1]=H[j];pth[2]=L[j];} pth[3]=C[j];
    for(int q=0;q<3;q++){
      double p=pth[q], b=pth[q+1];
      if(s>0){
        if(q==0 && p<=sl){*pnl=p-e;return j;} if(q==0 && p>=tp){*pnl=p-e;return j;}
        if(b<p && b<=sl){*pnl=sl-e;return j;} if(b>p && b>=tp){*pnl=tp-e;return j;}
      } else {
        if(q==0 && p>=sl){*pnl=e-p;return j;} if(q==0 && p<=tp){*pnl=e-p;return j;}
        if(b>p && b>=sl){*pnl=e-sl;return j;} if(b<p && b<=tp){*pnl=e-tp;return j;}
      }
    }
  }
  *pnl=(C[n-1]-e)*s; return n;
}
""")
subprocess.check_call(["gcc", "-O2", "-shared", "-fPIC", "walk1.c", "-o", "walk1.so"])
lib = ctypes.CDLL("./walk1.so"); lib.walk1.restype = ctypes.c_int
dp = lambda a: a.ctypes.data_as(ctypes.POINTER(ctypes.c_double))
pO, pH, pL, pC = dp(O), dp(H), dp(L), dp(C)
def walk(k, s):
    p = ctypes.c_double(0); j = lib.walk1(n1, pO, pH, pL, pC, k, s, ctypes.c_double(D), ctypes.byref(p)); return p.value, j

# features known at the open of 1m bar k (only closed bars used)
def last_closed_dir(tf):
    bars = B.agg(m1, tf); out = np.zeros(n1, np.int8); j = -1
    starts = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and starts[j + 1] + tf * 60 <= t: j += 1
        if j >= 0: out[k] = 1 if bars[j][4] >= bars[j][1] else -1
    return out
def ema_trend(tf, n=50):
    bars = B.agg(m1, tf); e = B.ema([b[4] for b in bars], n); out = np.zeros(n1, np.int8); j = -1
    starts = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and starts[j + 1] + tf * 60 <= t: j += 1
        if j >= n: out[k] = 1 if bars[j][4] > e[j] else -1
    return out
F = {"c1": last_closed_dir(1), "c5": last_closed_dir(5), "c15": last_closed_dir(15), "c60": last_closed_dir(60),
     "e15": ema_trend(15), "e60": ema_trend(60), "e240": ema_trend(240)}
print("features ready"); sys.stdout.flush()

def hour(k): return U(T[k]).hour

def run(rule, seed=0, session=False):
    rng = random.Random(seed); k = 300; out = []; last_s = 1; last_win = True
    while k < n1 - 1:
        if session and not (7 <= hour(k) < 17): k += 1; continue
        if rule == "buy": s = 1
        elif rule == "sell": s = -1
        elif rule == "coin": s = rng.choice((1, -1))
        elif rule in F: s = int(F[rule][k]) or 1
        elif rule == "e15+e60":
            if F["e15"][k] == 0 or F["e15"][k] != F["e60"][k]: k += 1; continue
            s = int(F["e15"][k])
        elif rule == "follow winner": s = last_s if last_win else -last_s
        elif rule == "always flip": s = -last_s
        else: raise ValueError(rule)
        p, j = walk(k, s); pnl = p * LOT_OZ - COST
        out.append((T[k], T[min(j, n1 - 1)], s, pnl))
        last_s = s; last_win = pnl > 0
        k = j + 1
    return out

def report(name, tr):
    n = len(tr); tot = sum(x[3] for x in tr); wins = sum(1 for x in tr if x[3] > 0)
    eq = pk = dd = 0.0; day = {}; month = {}
    for t0, t1, s, p in tr:
        eq += p; pk = max(pk, eq); dd = max(dd, pk - eq)
        d = U(t1).date(); day[d] = day.get(d, 0) + p; m = U(t1).strftime("%m"); month[m] = month.get(m, 0) + p
    gd = sum(1 for v in day.values() if v > 0)
    thirds = [0.0, 0.0, 0.0]; e0, e1 = T[0], T[-1]
    for t0, t1, s, p in tr: thirds[min(2, int(3 * (t0 - e0) / (e1 - e0 + 1)))] += p
    print("  %-22s %5d trades (%4.1f/day) win %4.1f%%  total $%+8.0f  worst dip $%6.0f  green days %3d/%3d  worst day $%5.0f | thirds %+6.0f %+6.0f %+6.0f | months %s" % (
        name, n, n / max(1, len(day)), 100.0 * wins / max(1, n), tot, dd, gd, len(day), min(day.values()) if day else 0,
        thirds[0], thirds[1], thirds[2], " ".join("%s %+.0f" % kv for kv in sorted(month.items()))))
    sys.stdout.flush()
    return tot

print("\n0.03 lot, close at +$10 / -$10, one trade at a time, next trade right after (spread $0.90 per trade):")
res = {}
for rule, label in (("buy", "always BUY"), ("sell", "always SELL"), ("c1", "last 1m candle"), ("c5", "last 5m candle"),
                    ("c15", "last 15m candle"), ("c60", "last 1h candle"), ("e15", "15m EMA50 trend"), ("e60", "1h EMA50 trend"),
                    ("e240", "4h EMA50 trend"), ("e15+e60", "15m+1h trend agree"), ("follow winner", "repeat win, flip loss"),
                    ("always flip", "always flip")):
    res[rule] = report(label, run(rule))
coins = []
for sd in range(20):
    tr = run("coin", seed=sd); coins.append(sum(x[3] for x in tr))
coins.sort()
print("  %-22s 20 runs: worst $%+.0f, middle $%+.0f, best $%+.0f" % ("COIN FLIP (luck check)", coins[0], coins[10], coins[-1]))
print("\nSame rules, 07-17 UTC only (London + New York, 12:00-22:00 Pakistan time):")
for rule, label in (("e60", "1h EMA50 trend"), ("e240", "4h EMA50 trend"), ("e15+e60", "15m+1h trend agree"), ("c15", "last 15m candle"), ("coin", "coin flip")):
    report(label, run(rule, session=True))
