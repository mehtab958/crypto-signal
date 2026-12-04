"""Raja Banks style Malaysian SnR on the closing-price line.
A-level = a close higher than the closes on each side (resistance); V-level = lower (support).
Fresh = no wick has touched the level since it formed. Return +1 buy, -1 sell, 0 nothing."""

def _levels(d, i, look=100, k=1):
    """A and V levels formed in the last `look` candles (before i-1), newest first: (j, price, kind)"""
    out = []
    for j in range(i - 2, max(k, i - look), -1):
        c = d.C[j]
        left = all(c > d.C[j - m] for m in range(1, k + 1)); right = all(c > d.C[j + m] for m in range(1, k + 1) if j + m < i)
        if left and right: out.append((j, c, "A")); continue
        left = all(c < d.C[j - m] for m in range(1, k + 1)); right = all(c < d.C[j + m] for m in range(1, k + 1) if j + m < i)
        if left and right: out.append((j, c, "V"))
    return out

def _fresh(d, j, i, lv, kind):
    for m in range(j + 1, i):
        if kind == "A" and d.H[m] >= lv: return False
        if kind == "V" and d.L[m] <= lv: return False
    return True

def msnr_rej(d, i, k=1):
    """first touch of a FRESH level, rejected: wick through, close back, candle in the rejection direction"""
    for j, lv, kind in _levels(d, i, 100, k):
        if kind == "A" and d.H[i] >= lv and d.C[i] < lv and d.C[i] < d.O[i] and _fresh(d, j, i, lv, kind): return -1
        if kind == "V" and d.L[i] <= lv and d.C[i] > lv and d.C[i] > d.O[i] and _fresh(d, j, i, lv, kind): return 1
    return 0

def msnr_rej2(d, i): return msnr_rej(d, i, k=2)

def msnr_rbs(d, i):
    """RBS / SBR: a level was broken by a close beyond it (within the last 30 candles), now price comes back,
    touches it and closes on the broken side: resistance-becomes-support (buy) / support-becomes-resistance (sell)"""
    for j, lv, kind in _levels(d, i, 100, 1):
        brk = None
        for m in range(j + 2, i):
            if kind == "A" and d.C[m] > lv: brk = m; break
            if kind == "V" and d.C[m] < lv: brk = m; break
        if brk is None or i - brk > 30 or i - brk < 2: continue
        if kind == "A":
            if all(d.L[m] > lv for m in range(brk + 1, i)) and d.L[i] <= lv and d.C[i] > lv and d.C[i] > d.O[i]: return 1
        else:
            if all(d.H[m] < lv for m in range(brk + 1, i)) and d.H[i] >= lv and d.C[i] < lv and d.C[i] < d.O[i]: return -1
    return 0

def msnr_all(d, i):
    for f in (msnr_rej, msnr_rbs):
        s = f(d, i)
        if s: return s
    return 0

MSNR = [("msnr_rej", msnr_rej), ("msnr_rej2", msnr_rej2), ("msnr_rbs", msnr_rbs), ("msnr_all", msnr_all)]
