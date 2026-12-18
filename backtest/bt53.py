#!/usr/bin/env python3
"""(bt53) Every minute open a set of 3 gold trades (0.01 lot each), each closes at +$0.30 profit or -$0.70 loss.
Profit is counted after the spread (a trade starts at -spread). Real gold 1m path."""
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

open("walk1.c", "w").write(r"""
int walk1(int n, const double*O, const double*H, const double*L, const double*C, int k, int s, double dsl, double dtp, double*pnl){
  double e=O[k], sl=e-s*dsl, tp=e+s*dtp;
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
def walk(k, s, dsl, dtp):
    p = ctypes.c_double(0); j = lib.walk1(n1, pO, pH, pL, pC, k, s, ctypes.c_double(dsl), ctypes.c_double(dtp), ctypes.byref(p)); return p.value, j


def last_closed_dir(tf):
    bars = B.agg(m1, tf); out = np.zeros(n1, np.int8); j = -1; starts = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and starts[j + 1] + tf * 60 <= t: j += 1
        if j >= 0: out[k] = 1 if bars[j][4] >= bars[j][1] else -1
    return out
def ema_trend(tf, n=50):
    bars = B.agg(m1, tf); e = B.ema([b[4] for b in bars], n); out = np.zeros(n1, np.int8); j = -1; starts = [b[0] for b in bars]
    for k, t in enumerate(T):
        while j + 1 < len(bars) and starts[j + 1] + tf * 60 <= t: j += 1
        if j >= n: out[k] = 1 if bars[j][4] > e[j] else -1
    return out
c1 = last_closed_dir(1); e15 = ema_trend(15); e60 = ema_trend(60)
print("features ready"); sys.stdout.flush()
TP_USD, SL_USD, OZ, SET = 0.30, 0.70, 1.0, 3

def run(rule, spread, seed=0):
    rng = random.Random(seed); tr = []
    dtp = (TP_USD / OZ) + spread          # price must move spread + target before the trade shows +$0.30
    dsl = (SL_USD / OZ) - spread          # ...and only (0.70 - spread) against before it shows -$0.70
    for k in range(300, n1 - 1):
        if rule == "trend":
            if e15[k] == 0 or e15[k] != e60[k]: continue
            s = int(e15[k])
        elif rule == "c1": s = int(c1[k]) or 1
        elif rule == "e60": s = int(e60[k]) or 1
        elif rule == "buy": s = 1
        elif rule == "coin": s = rng.choice((1, -1))
        p, j = walk(k, s, dsl, dtp)
        pnl = (p - spread) * OZ                  # walk() measures from the mid price; subtract the spread once
        if p >= dtp - 1e-9: pnl = TP_USD
        elif p <= -dsl + 1e-9: pnl = -SL_USD + min(0.0, p + dsl) * OZ   # gaps can make it worse than -0.70
        tr.append((T[k], T[min(j, n1 - 1)], pnl * SET))     # a set of 3 identical trades
    return tr

def report(name, tr):
    n = len(tr); tot = sum(x[2] for x in tr); wins = sum(1 for x in tr if x[2] > 0)
    day = {}; month = {}; ev = []
    for t0, t1, p in tr:
        d = U(t1).date(); day[d] = day.get(d, 0) + p; m = U(t1).strftime("%m"); month[m] = month.get(m, 0) + p
        ev.append((t0, 1)); ev.append((t1, -1))
    ev.sort(); cur = mx = 0
    for t_, d_ in ev: cur += d_; mx = max(mx, cur)
    eq = pk = dd = 0.0
    for t0, t1, p in sorted(tr, key=lambda x: x[1]): eq += p; pk = max(pk, eq); dd = max(dd, pk - eq)
    gd = sum(1 for v in day.values() if v > 0)
    print("  %-26s %6d sets x3 = %6d trades (%4.0f/day) win %4.1f%%  total $%+8.0f  per day $%+6.0f  worst dip $%6.0f  green days %3d/%3d  worst day $%5.0f  most sets open %3d | months %s" % (
        name, n, 3 * n, 3 * n / max(1, len(day)), 100.0 * wins / max(1, n), tot, tot / max(1, len(day)), dd, gd, len(day),
        min(day.values()) if day else 0, mx, " ".join("%s %+.0f" % kv for kv in sorted(month.items()))))
    sys.stdout.flush()

for spread in (0.16, 0.20, 0.30):
    print("\nSpread $%.2f (0.01 lot): +$0.30 needs a $%.2f move, -$0.70 comes after only $%.2f against" % (spread, 0.30 + spread, 0.70 - spread))
    for rule, label in (("trend", "15m+1h trend agree"), ("e60", "1h trend"), ("c1", "last 1m candle"), ("buy", "always BUY"), ("coin", "coin flip")):
        report(label, run(rule, spread))
