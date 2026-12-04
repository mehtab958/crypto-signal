"""VSA (Volume Spread Analysis) signals, Tom Williams style. Spread = candle range; volume = tick volume.
All compare the candle with the previous 20 candles. Return +1 buy, -1 sell, 0 nothing."""

def _avs(d, i, n=20): return sum(d.H[k] - d.L[k] for k in range(i - n, i)) / n
def _pos(d, i):
    r = d.H[i] - d.L[i]
    return (d.C[i] - d.L[i]) / r if r > 0 else 0.5

def vsa_ndns(d, i):
    """No Supply (buy) / No Demand (sell), with the trend: narrow candle on less volume than the previous two."""
    sp = d.H[i] - d.L[i]
    if not (sp < 0.7 * _avs(d, i) and d.V[i] < d.V[i - 1] and d.V[i] < d.V[i - 2]): return 0
    if d.C[i] < d.O[i] and d.C[i] > d.e50[i] and d.e21[i] > d.e50[i]: return 1
    if d.C[i] > d.O[i] and d.C[i] < d.e50[i] and d.e21[i] < d.e50[i]: return -1
    return 0

def vsa_sv(d, i):
    """Stopping Volume (buy) / Buying Climax (sell): ultra-high volume, wide candle at a 10-candle extreme,
    closing away from that extreme."""
    sp = d.H[i] - d.L[i]
    if d.V[i] < 2.0 * d.av(i, 20) or sp < 1.2 * _avs(d, i): return 0
    p = _pos(d, i)
    if d.L[i] <= d.ll(i, 10) and p >= 0.5: return 1
    if d.H[i] >= d.hh(i, 10) and p <= 0.5: return -1
    return 0

def vsa_utsp(d, i):
    """Upthrust (sell) / Spring (buy): new 20-candle high/low on above-average volume, closing in the far third."""
    if d.V[i] < 1.3 * d.av(i, 20): return 0
    p = _pos(d, i)
    if d.H[i] > d.hh(i, 20) and p <= 1 / 3: return -1
    if d.L[i] < d.ll(i, 20) and p >= 2 / 3: return 1
    return 0

def vsa_test(d, i):
    """Test: after heavy volume in the last 10 candles, a narrow low-volume dip below the last two lows that
    closes in the top half (buy); mirror for a test of supply above the last two highs (sell)."""
    heavy = max(d.V[i - 10:i]) > 2.0 * d.av(i - 10, 20)
    if not heavy: return 0
    sp = d.H[i] - d.L[i]
    if not (sp < 0.8 * _avs(d, i) and d.V[i] < d.V[i - 1] and d.V[i] < d.V[i - 2]): return 0
    p = _pos(d, i)
    if d.L[i] < min(d.L[i - 1], d.L[i - 2]) and p >= 0.5: return 1
    if d.H[i] > max(d.H[i - 1], d.H[i - 2]) and p <= 0.5: return -1
    return 0

def vsa_all(d, i):
    for f in (vsa_sv, vsa_utsp, vsa_test, vsa_ndns):
        s = f(d, i)
        if s: return s
    return 0

VSA = [("vsa_ndns", vsa_ndns), ("vsa_sv", vsa_sv), ("vsa_utsp", vsa_utsp), ("vsa_test", vsa_test), ("vsa_all", vsa_all)]
