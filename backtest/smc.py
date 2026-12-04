"""SMC / IDM / MMC signals, computed once per candle series (needs d.T = candle open times, UTC seconds).
Swings: 2-candle fractals. BOS = close beyond the last unbroken swing in the trend direction, CHoCH = against it.
Order block (OB) = last opposite-colour candle between the swing that started the move and the break.
smc_ob    : first return into a fresh OB with a candle closing in the OB direction (any break)
smc_choch : same, but only OBs created by a CHoCH (reversal)
smc_idm   : same as smc_ob, but only after the inducement (first pullback swing after the break) was swept
mmc_asia  : Asian range (00-06 UTC); between 07-16 UTC a candle sweeps the Asian high/low and closes back inside
            -> trade back into the range (once per side per day)"""
from datetime import datetime, timezone
_cache = {}

def _prep(d):
    key = id(d)
    if key in _cache: return _cache[key]
    H, L, O, C, T = d.H, d.L, d.O, d.C, d.T
    n = len(C)
    out = {k: [0] * n for k in ("ob", "choch", "idm", "mmc")}
    sh = [False] * n; sl = [False] * n
    for j in range(2, n - 2):
        if H[j] > max(H[j - 2:j]) and H[j] > max(H[j + 1:j + 3]): sh[j] = True
        if L[j] < min(L[j - 2:j]) and L[j] < min(L[j + 1:j + 3]): sl[j] = True
    last_sh = last_sl = None; sh_used = sl_used = False; trend = 0
    zones = []                     # dict(dir, lo, hi, born, choch, idm_level, idm_swept, done)
    for i in range(4, n):
        j = i - 2                  # a swing at j is confirmed at i
        if sh[j]: last_sh = j; sh_used = False
        if sl[j]: last_sl = j; sl_used = False
        # inducement: first pullback swing after a break; swept when price trades beyond it
        for z in zones:
            if z["done"]: continue
            if z["idm"] is None and i - z["born"] >= 3:
                if z["dir"] > 0 and sl[j] and j > z["born"]: z["idm"] = L[j]
                if z["dir"] < 0 and sh[j] and j > z["born"]: z["idm"] = H[j]
            if z["idm"] is not None and not z["swept"]:
                if (z["dir"] > 0 and L[i] < z["idm"]) or (z["dir"] < 0 and H[i] > z["idm"]): z["swept"] = True
        # entries on fresh zones
        for z in zones:
            if z["done"] or i <= z["born"]: continue
            if i - z["born"] > 150: z["done"] = True; continue
            if z["dir"] > 0:
                if C[i] < z["lo"]: z["done"] = True; continue          # invalidated
                if L[i] <= z["hi"] and C[i] > z["lo"] and C[i] > O[i]:
                    out["ob"][i] = 1
                    if z["choch"]: out["choch"][i] = 1
                    if z["swept"]: out["idm"][i] = 1
                    z["done"] = True
            else:
                if C[i] > z["hi"]: z["done"] = True; continue
                if H[i] >= z["lo"] and C[i] < z["hi"] and C[i] < O[i]:
                    out["ob"][i] = -1
                    if z["choch"]: out["choch"][i] = -1
                    if z["swept"]: out["idm"][i] = -1
                    z["done"] = True
        # breaks of structure
        if last_sh is not None and not sh_used and C[i] > H[last_sh]:
            sh_used = True; choch = trend < 0; trend = 1
            start = last_sl if (last_sl is not None and last_sl < i) else max(0, i - 20)
            ob = None
            for m in range(i - 1, start - 1, -1):
                if C[m] < O[m]: ob = m; break
            if ob is not None: zones.append(dict(dir=1, lo=L[ob], hi=H[ob], born=i, choch=choch, idm=None, swept=False, done=False))
        if last_sl is not None and not sl_used and C[i] < L[last_sl]:
            sl_used = True; choch = trend > 0; trend = -1
            start = last_sh if (last_sh is not None and last_sh < i) else max(0, i - 20)
            ob = None
            for m in range(i - 1, start - 1, -1):
                if C[m] > O[m]: ob = m; break
            if ob is not None: zones.append(dict(dir=-1, lo=L[ob], hi=H[ob], born=i, choch=choch, idm=None, swept=False, done=False))
        if len(zones) > 60: zones = [z for z in zones if not z["done"]][-30:]
    # MMC: Asian range sweep and reclaim
    day = None; ah = al = None; used = set()
    for i in range(n):
        t = datetime.fromtimestamp(T[i], timezone.utc)
        if t.date() != day: day = t.date(); ah = al = None; used = set()
        if t.hour < 6:
            ah = H[i] if ah is None else max(ah, H[i]); al = L[i] if al is None else min(al, L[i])
        elif 7 <= t.hour < 16 and ah is not None:
            if H[i] > ah and C[i] < ah and "s" not in used: out["mmc"][i] = -1; used.add("s")
            elif L[i] < al and C[i] > al and "b" not in used: out["mmc"][i] = 1; used.add("b")
    _cache[key] = out
    return out

def smc_ob(d, i): return _prep(d)["ob"][i]
def smc_choch(d, i): return _prep(d)["choch"][i]
def smc_idm(d, i): return _prep(d)["idm"][i]
def mmc_asia(d, i): return _prep(d)["mmc"][i]
def smc_all(d, i):
    p = _prep(d)
    return p["idm"][i] or p["choch"][i] or p["mmc"][i] or p["ob"][i]

SMC = [("smc_ob", smc_ob), ("smc_choch", smc_choch), ("smc_idm", smc_idm), ("mmc_asia", mmc_asia), ("smc_all", smc_all)]

# ---- SMC + VSA confirmation ----
from vsa import vsa_ndns, vsa_sv, vsa_utsp, vsa_test

def _vsa_any(d, i, s):
    for k in (i, i - 1):
        for f in (vsa_sv, vsa_utsp, vsa_test, vsa_ndns):
            if f(d, k) == s: return True
    return False

def _with(fn, mode):
    def g(d, i):
        s = fn(d, i)
        if not s: return 0
        if mode == "any": return s if _vsa_any(d, i, s) else 0
        a = d.av(i, 20)
        if mode == "low": return s if d.V[i] < a else 0              # quiet tap: no supply / no demand at the zone
        if mode == "high": return s if d.V[i] > 1.5 * a else 0       # strong reaction: stopping volume at the zone
        return 0
    return g

SMC_VSA = [("smc_ob", smc_ob), ("smc_choch", smc_choch), ("smc_all", smc_all),
           ("ob+vsa", _with(smc_ob, "any")), ("ob+lowvol", _with(smc_ob, "low")), ("ob+highvol", _with(smc_ob, "high")),
           ("choch+vsa", _with(smc_choch, "any")), ("all+vsa", _with(smc_all, "any")), ("mmc+vsa", _with(mmc_asia, "any"))]
