#!/usr/bin/env python3
"""Download one quarter of the last 186 days of real XAUUSD 1-minute candles (Dukascopy)."""
import sys, time, json, gzip
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
from dk import duka_day
part = int(sys.argv[1])
today = int(time.time()) // 86400 * 86400
days = [today - k * 86400 for k in range(186, 0, -1)]
days = [t for t in days if datetime.fromtimestamp(t, timezone.utc).weekday() < 5 or datetime.fromtimestamp(t, timezone.utc).weekday() == 6]
mine = days[part::4]
with ThreadPoolExecutor(6) as ex: res = list(ex.map(lambda t: duka_day("XAUUSD", t), mine))
for rnd in range(3):
    miss = [k for k, x in enumerate(res) if x is None]
    if not miss: break
    time.sleep(10)
    for k in miss: res[k] = duka_day("XAUUSD", mine[k], tries=3); time.sleep(0.5)
print("part %d: %d days, %d with data, %d failed" % (part, len(mine), sum(1 for x in res if x), sum(1 for x in res if x is None)))
json.dump([b for x in res if x for b in x], gzip.open("gold_part_%d.json.gz" % part, "wt"))
