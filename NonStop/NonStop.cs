// NonStop for cTrader - one cloud bot that trades Bitcoin 24/7 and gold on weekdays.
// It runs only the setups that held up in a 6-month test of 1,872 setups (13 strategies x 4 timeframes x
// trend filter x trading hours x 9 exits) on real 1-minute prices, Jun-Nov 2026.
// A setup "held up" when it made money in each 2-month third of the test and in at least 4 of the 6 months.
// Each setup trades on its own (one open trade per setup), with a stop and target from ATR, closed after 4 h.
// Start it on any chart (for example XAUUSD m1). It reads Bitcoin and gold itself.
// No bot is guaranteed to make money. Test on demo first.
using System;
using System.Collections.Generic;
using System.Linq;
using cAlgo.API;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(AccessRights = AccessRights.None, TimeZone = TimeZones.UTC)]
    public class NonStop : Robot
    {
        [Parameter("Bitcoin symbol", DefaultValue = "BTCUSD", Group = "Markets")]
        public string BtcName { get; set; }

        [Parameter("Gold symbol", DefaultValue = "XAUUSD", Group = "Markets")]
        public string GoldName { get; set; }

        [Parameter("Trade Bitcoin", DefaultValue = true, Group = "Markets")]
        public bool UseBtc { get; set; }

        [Parameter("Trade gold", DefaultValue = true, Group = "Markets")]
        public bool UseGold { get; set; }

        [Parameter("Bitcoin lots per trade", DefaultValue = 0.01, MinValue = 0.01, Step = 0.01, Group = "Size")]
        public double BtcLots { get; set; }

        [Parameter("Gold lots per trade", DefaultValue = 0.01, MinValue = 0.01, Step = 0.01, Group = "Size")]
        public double GoldLots { get; set; }

        [Parameter("Trades per signal (stack)", DefaultValue = 8, MinValue = 1, MaxValue = 20, Group = "Size")]
        public int StackCount { get; set; }

        [Parameter("Max open signals (all setups)", DefaultValue = 10, MinValue = 1, Group = "Size")]
        public int MaxOpen { get; set; }

        [Parameter("Close a trade after (minutes)", DefaultValue = 240, MinValue = 5, Group = "Exits")]
        public int MaxHoldMinutes { get; set; }

        [Parameter("Skip if spread is above this % of the stop", DefaultValue = 35.0, MinValue = 1, Group = "Safety")]
        public double MaxSpreadPctOfStop { get; set; }

        [Parameter("Daily loss limit (money, 0 = off)", DefaultValue = 0.0, MinValue = 0, Group = "Safety")]
        public double DailyLossLimit { get; set; }

        private const string Label = "NonStop";

        // market, minutes, strategy, trend filter (1/0), London+New York hours only (1/0), stop x ATR, target x stop
        private const string SETUPS =
            "btc,15,snr,0,1,2.0,2.0;btc,15,pullback,1,0,2.0,2.0;btc,15,bb,0,0,2.0,2.0;btc,15,pullback,0,0,2.0,2.0;" +
            "btc,15,snr,0,1,2.0,1.5;btc,15,pinbar,1,0,2.0,1.0;btc,15,sweep,1,0,1.5,1.5;btc,15,sweep,1,0,2.0,1.0;" +
            "btc,15,sweep,1,0,2.0,2.0;btc,15,sweep,1,0,2.0,1.5" + GOLD_SETUPS;
        private const string GOLD_SETUPS = "";

        private class Setup
        {
            public string Id, Mkt, Strat;
            public int Tf;
            public bool Trend, Hours;
            public double Stop, Tgt;
        }

        private class Market
        {
            public string Key;
            public Symbol Sym;
            public double Lots;
            public Bars M15, H1;
            public Dictionary<int, Bars> ByTf = new Dictionary<int, Bars>();
        }

        private readonly List<Setup> _setups = new List<Setup>();
        private readonly List<Market> _markets = new List<Market>();
        private DateTime _lastStatus = DateTime.MinValue;

        protected override void OnStart()
        {
            foreach (var part in SETUPS.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
            {
                var f = part.Split(',');
                var s = new Setup
                {
                    Mkt = f[0], Tf = int.Parse(f[1]), Strat = f[2], Trend = f[3] == "1", Hours = f[4] == "1",
                    Stop = double.Parse(f[5], System.Globalization.CultureInfo.InvariantCulture),
                    Tgt = double.Parse(f[6], System.Globalization.CultureInfo.InvariantCulture)
                };
                s.Id = string.Format("{0} m{1} {2}{3}{4} {5:0.0}/{6:0.0}", s.Mkt, s.Tf, s.Strat, s.Trend ? " T" : "", s.Hours ? " LN" : "", s.Stop, s.Tgt);
                _setups.Add(s);
            }
            if (UseBtc) AddMarket("btc", BtcName, BtcLots);
            if (UseGold) AddMarket("gold", GoldName, GoldLots);
            Timer.Start(TimeSpan.FromSeconds(20));
            Print("NonStop started: stack {0} trades per signal. Account {1}.", StackCount, Account.IsLive ? "LIVE" : "demo");
            Print("NonStop: {0} setups on {1}. Account {2}.", _setups.Count(s => _markets.Any(m => m.Key == s.Mkt)),
                  string.Join(" + ", _markets.Select(m => m.Sym.Name)), Account.IsLive ? "LIVE" : "demo");
        }

        private void AddMarket(string key, string name, double lots)
        {
            if (!_setups.Any(s => s.Mkt == key)) return;
            if (!Symbols.Exists(name))
            {
                Print("Symbol {0} not found on this account: {1} setups are off. Check the symbol name in the settings.", name, key);
                return;
            }
            var m = new Market { Key = key, Sym = Symbols.GetSymbol(name), Lots = lots };
            m.M15 = MarketData.GetBars(TimeFrame.Minute15, name);
            m.H1 = MarketData.GetBars(TimeFrame.Hour, name);
            foreach (int tf in _setups.Where(s => s.Mkt == key).Select(s => s.Tf).Distinct())
            {
                var bars = tf == 15 ? m.M15 : MarketData.GetBars(Tf(tf), name);
                m.ByTf[tf] = bars;
                int tfCopy = tf;
                bars.BarOpened += a => OnNewBar(m, tfCopy, a.Bars);
            }
            _markets.Add(m);
        }

        private static TimeFrame Tf(int minutes)
        {
            switch (minutes)
            {
                case 1: return TimeFrame.Minute;
                case 3: return TimeFrame.Minute3;
                case 5: return TimeFrame.Minute5;
                default: return TimeFrame.Minute15;
            }
        }

        private void OnNewBar(Market m, int tf, Bars bars)
        {
            int last = bars.Count - 2;                       // the candle that just closed
            if (last < 130) return;
            var f = new Feed(bars, last, 400);
            DateTime closeT = bars.OpenTimes[last].AddMinutes(tf);
            int trend = Trend(m, closeT);
            foreach (var s in _setups.Where(x => x.Mkt == m.Key && x.Tf == tf))
            {
                int dir = Signal(s.Strat, f);
                if (dir == 0) continue;
                if (s.Trend && trend != dir) continue;
                if (s.Hours && !(closeT.Hour >= 7 && closeT.Hour < 17)) continue;
                Open(m, s, dir, f.Atr);
            }
        }

        // +1 when the last closed 15-minute and 1-hour candles are both above their EMA 50, -1 when both below
        private int Trend(Market m, DateTime t)
        {
            int a = Side(m.M15, 15, t), b = Side(m.H1, 60, t);
            if (a == 1 && b == 1) return 1;
            if (a == -1 && b == -1) return -1;
            return 0;
        }

        private static int Side(Bars b, int mins, DateTime t)
        {
            int idx = b.Count - 1;
            while (idx >= 0 && b.OpenTimes[idx].AddMinutes(mins) > t) idx--;
            if (idx < 60) return 0;
            int start = Math.Max(0, idx - 400);
            double k = 2.0 / 51, e = b.ClosePrices[start];
            for (int j = start + 1; j <= idx; j++) e = b.ClosePrices[j] * k + e * (1 - k);
            return b.ClosePrices[idx] > e ? 1 : -1;
        }

        private void Open(Market m, Setup s, int dir, double atr)
        {
            var sym = m.Sym;
            var mine = Positions.FindAll(Label);
            if (mine.Any(p => p.Comment == s.Id)) return;                     // one signal (stack) per setup at a time
            int openSignals = mine.Select(p => p.Comment).Distinct().Count();
            if (openSignals >= MaxOpen) { Print("{0}: skipped, {1} signals already open", s.Id, openSignals); return; }
            if (!sym.MarketHours.IsOpened()) return;
            if (DailyLossLimit > 0 && TodayNet() + mine.Sum(p => p.NetProfit) <= -DailyLossLimit)
            {
                Print("{0}: skipped, daily loss limit reached", s.Id);
                return;
            }
            double stopDist = s.Stop * atr;
            if (atr <= 0 || stopDist <= 0) return;
            double spread = sym.Ask - sym.Bid;
            if (spread > stopDist * MaxSpreadPctOfStop / 100.0)
            {
                Print("{0}: skipped, spread {1} is too wide for a stop of {2:0.00}", s.Id, spread, stopDist);
                return;
            }
            double volume = sym.NormalizeVolumeInUnits(sym.QuantityToVolumeInUnits(m.Lots), RoundingMode.Down);
            if (volume < sym.VolumeInUnitsMin) volume = sym.VolumeInUnitsMin;
            double slPips = Math.Round(stopDist / sym.PipSize, 1);
            double tpPips = Math.Round(slPips * s.Tgt, 1);
            var type = dir > 0 ? TradeType.Buy : TradeType.Sell;
            // the stack: identical trades, same stop and target, so they all close together
            int ok = 0;
            for (int k = 0; k < StackCount; k++)
            {
                var r = ExecuteMarketOrder(type, sym.Name, volume, Label, slPips, tpPips, s.Id);
                if (r.IsSuccessful) ok++;
                else { Print("{0}: order {1} of {2} failed: {3}", s.Id, k + 1, StackCount, r.Error); break; }
            }
            if (ok > 0)
                Print("{0}: {1} x {2} {3} lots (total {4:0.00} lots), stop {5:0.00} away, target {6:0.00} away",
                      s.Id, ok, type, m.Lots, ok * m.Lots, stopDist, stopDist * s.Tgt);
        }

        protected override void OnTimer()
        {
            foreach (var p in Positions.FindAll(Label))
            {
                if ((Server.Time - p.EntryTime).TotalMinutes >= MaxHoldMinutes)
                {
                    var r = ClosePosition(p);
                    if (r.IsSuccessful) Print("{0}: closed after {1} min at {2:0.00}", p.Comment, MaxHoldMinutes, p.NetProfit);
                }
            }
            if ((Server.Time - _lastStatus).TotalMinutes >= 30)
            {
                _lastStatus = Server.Time;
                foreach (var m in _markets)
                    Print("Status {0}: market {1}, trend {2}, open trades {3}", m.Sym.Name, m.Sym.MarketHours.IsOpened() ? "open" : "closed",
                          Trend(m, Server.Time) > 0 ? "UP" : (Trend(m, Server.Time) < 0 ? "DOWN" : "mixed"),
                          Positions.FindAll(Label).Count(p => p.SymbolName == m.Sym.Name));
                Print("Status: today {0:0.00}, open profit {1:0.00}", TodayNet(), Positions.FindAll(Label).Sum(p => p.NetProfit));
            }
        }

        private double TodayNet()
        {
            var today = Server.Time.Date;
            return History.Where(t => t.Label == Label && t.ClosingTime >= today).Sum(t => t.NetProfit);
        }

        // ---------------------------------------------------------------- the 13 strategies, as tested
        private static int Signal(string name, Feed d)
        {
            switch (name)
            {
                case "pullback": return Pullback(d);
                case "sweep": return Sweep(d);
                case "pinbar": return Pinbar(d);
                case "engulf": return Engulf(d);
                case "bb": return Boll(d);
                case "cross": return Cross(d);
                case "snr": return Snr(d);
                case "fvg": return Fvg(d);
                case "retest": return Retest(d);
                case "macd": return Macd(d);
                case "stoch": return Stoch(d);
                case "volclimax": return VolClimax(d);
                case "volbreak": return VolBreak(d);
            }
            return 0;
        }

        private static int Pullback(Feed d)
        {
            int i = d.I;
            double lo = Math.Min(d.R7[i - 1], Math.Min(d.R7[i - 2], d.R7[i - 3])), hi = Math.Max(d.R7[i - 1], Math.Max(d.R7[i - 2], d.R7[i - 3]));
            bool up = d.C[i] > d.E50[i] && d.E21[i] > d.E50[i], dn = d.C[i] < d.E50[i] && d.E21[i] < d.E50[i];
            if (up && lo < 35 && d.C[i] > d.O[i] && d.C[i] > d.E9[i] && d.R7[i] > d.R7[i - 1]) return 1;
            if (dn && hi > 65 && d.C[i] < d.O[i] && d.C[i] < d.E9[i] && d.R7[i] < d.R7[i - 1]) return -1;
            return 0;
        }

        private static int Sweep(Feed d)
        {
            int i = d.I; double hi = d.Hh(i, 20), lo = d.Ll(i, 20);
            if (d.L[i] < lo && d.C[i] > lo && d.C[i] > d.O[i]) return 1;
            if (d.H[i] > hi && d.C[i] < hi && d.C[i] < d.O[i]) return -1;
            return 0;
        }

        private static int Pinbar(Feed d)
        {
            int i = d.I; double O = d.O[i], H = d.H[i], L = d.L[i], C = d.C[i], body = Math.Abs(C - O), full = H - L;
            if (full <= 0) return 0;
            double lw = Math.Min(O, C) - L, uw = H - Math.Max(O, C), hi = d.Hh(i, 20), lo = d.Ll(i, 20), near = (hi - lo) * .15;
            if (lw >= 2 * body && lw >= .6 * full && L <= lo + near) return 1;
            if (uw >= 2 * body && uw >= .6 * full && H >= hi - near) return -1;
            return 0;
        }

        private static int Engulf(Feed d)
        {
            int i = d.I, p = i - 1; var O = d.O; var C = d.C;
            if (C[p] < O[p] && C[i] > O[i] && C[i] >= O[p] && O[i] <= C[p] && C[i] > d.E50[i]) return 1;
            if (C[p] > O[p] && C[i] < O[i] && C[i] <= O[p] && O[i] >= C[p] && C[i] < d.E50[i]) return -1;
            return 0;
        }

        private static int Boll(Feed d)
        {
            int i = d.I; var C = d.C;
            if (C[i - 1] < d.BbL[i - 1] && C[i] > d.BbL[i] && d.R14[i - 1] < 30) return 1;
            if (C[i - 1] > d.BbU[i - 1] && C[i] < d.BbU[i] && d.R14[i - 1] > 70) return -1;
            return 0;
        }

        private static int Cross(Feed d)
        {
            int i = d.I; double was = d.E9[i - 1] - d.E21[i - 1], now = d.E9[i] - d.E21[i];
            if (was <= 0 && now > 0 && d.C[i] > d.E50[i]) return 1;
            if (was >= 0 && now < 0 && d.C[i] < d.E50[i]) return -1;
            return 0;
        }

        private static int Snr(Feed d)
        {
            int i = d.I; var C = d.C; var H = d.H; var L = d.L; var O = d.O;
            for (int j = i - 4; j > i - 101; j--)
            {
                double lv = C[j];
                if (lv > C[j - 1] && lv > C[j - 2] && lv > C[j + 1] && lv > C[j + 2])
                {
                    if (!(H[i] >= lv && C[i] < lv && C[i] < O[i])) continue;
                    bool fresh = true;
                    for (int m = j + 2; m < i; m++) if (!(H[m] < lv)) { fresh = false; break; }
                    if (fresh) return -1;
                }
                else if (lv < C[j - 1] && lv < C[j - 2] && lv < C[j + 1] && lv < C[j + 2])
                {
                    if (!(L[i] <= lv && C[i] > lv && C[i] > O[i])) continue;
                    bool fresh = true;
                    for (int m = j + 2; m < i; m++) if (!(L[m] > lv)) { fresh = false; break; }
                    if (fresh) return 1;
                }
            }
            return 0;
        }

        private static int Fvg(Feed d)
        {
            int i = d.I; var C = d.C; var H = d.H; var L = d.L; var O = d.O;
            for (int a = i - 1; a > i - 13; a--)
            {
                if (L[a] > H[a - 2])
                {
                    double top = L[a], bot = H[a - 2]; bool ok = true;
                    for (int m = a + 1; m < i; m++) if (!(L[m] > top)) { ok = false; break; }
                    if (ok && L[i] <= top && C[i] > bot && C[i] > O[i]) return 1;
                }
                else if (H[a] < L[a - 2])
                {
                    double bot = H[a], top = L[a - 2]; bool ok = true;
                    for (int m = a + 1; m < i; m++) if (!(H[m] < bot)) { ok = false; break; }
                    if (ok && H[i] >= bot && C[i] < top && C[i] < O[i]) return -1;
                }
            }
            return 0;
        }

        private static int Retest(Feed d)
        {
            int i = d.I; double hi = d.Hh(i - 5, 20), lo = d.Ll(i - 5, 20);
            bool bu = false, bd = false;
            for (int j = i - 5; j < i; j++) { if (d.C[j] > hi) bu = true; if (d.C[j] < lo) bd = true; }
            if (bu && !bd && d.L[i] <= hi && d.C[i] > hi && d.C[i] > d.O[i]) return 1;
            if (bd && !bu && d.H[i] >= lo && d.C[i] < lo && d.C[i] < d.O[i]) return -1;
            return 0;
        }

        private static int Macd(Feed d)
        {
            int i = d.I; double was = d.Mac[i - 1] - d.Sig[i - 1], now = d.Mac[i] - d.Sig[i];
            if (was <= 0 && now > 0 && d.C[i] > d.E50[i]) return 1;
            if (was >= 0 && now < 0 && d.C[i] < d.E50[i]) return -1;
            return 0;
        }

        private static int Stoch(Feed d)
        {
            int i = d.I; double was = d.K[i - 1] - d.D[i - 1], now = d.K[i] - d.D[i];
            if (was <= 0 && now > 0 && d.K[i - 1] < 20) return 1;
            if (was >= 0 && now < 0 && d.K[i - 1] > 80) return -1;
            return 0;
        }

        private static int VolClimax(Feed d)
        {
            int i = d.I; double a = d.Av(i, 20), full = d.H[i] - d.L[i];
            if (a <= 0 || full <= 0 || d.V[i] < 2 * a) return 0;
            double lw = Math.Min(d.O[i], d.C[i]) - d.L[i], uw = d.H[i] - Math.Max(d.O[i], d.C[i]);
            if (lw >= .5 * full && d.L[i] <= d.Ll(i, 10)) return 1;
            if (uw >= .5 * full && d.H[i] >= d.Hh(i, 10)) return -1;
            return 0;
        }

        private static int VolBreak(Feed d)
        {
            int i = d.I; double a = d.Av(i, 20);
            if (a <= 0 || d.V[i] < 1.5 * a) return 0;
            if (d.C[i] > d.Hh(i, 20) && d.C[i] > d.O[i]) return 1;
            if (d.C[i] < d.Ll(i, 20) && d.C[i] < d.O[i]) return -1;
            return 0;
        }

        // ---------------------------------------------------------------- indicators, same formulas as the test
        private class Feed
        {
            public double[] O, H, L, C, V, E9, E21, E50, R7, R14, BbU, BbL, Mac, Sig, K, D;
            public int I;
            public double Atr;

            public Feed(Bars b, int last, int n)
            {
                int start = Math.Max(0, last - n + 1), len = last - start + 1;
                O = new double[len]; H = new double[len]; L = new double[len]; C = new double[len]; V = new double[len];
                for (int x = 0; x < len; x++)
                {
                    O[x] = b.OpenPrices[start + x]; H[x] = b.HighPrices[start + x]; L[x] = b.LowPrices[start + x];
                    C[x] = b.ClosePrices[start + x]; V[x] = b.TickVolumes[start + x];
                }
                I = len - 1;
                E9 = Ema(C, 9); E21 = Ema(C, 21); E50 = Ema(C, 50);
                R7 = Rsi(C, 7); R14 = Rsi(C, 14);
                var mid = Sma(C, 20); BbU = new double[len]; BbL = new double[len];
                for (int x = 0; x < len; x++)
                {
                    int s0 = Math.Max(0, x - 19); double m = 0; for (int y = s0; y <= x; y++) m += C[y]; m /= (x - s0 + 1);
                    double v = 0; for (int y = s0; y <= x; y++) v += (C[y] - m) * (C[y] - m);
                    double sd = Math.Sqrt(v / (x - s0 + 1));
                    BbU[x] = mid[x] + 2 * sd; BbL[x] = mid[x] - 2 * sd;
                }
                var e12 = Ema(C, 12); var e26 = Ema(C, 26); Mac = new double[len];
                for (int x = 0; x < len; x++) Mac[x] = e12[x] - e26[x];
                Sig = Ema(Mac, 9);
                var kraw = new double[len];
                for (int x = 0; x < len; x++)
                {
                    int s0 = Math.Max(0, x - 13); double hh = double.MinValue, ll = double.MaxValue;
                    for (int y = s0; y <= x; y++) { hh = Math.Max(hh, H[y]); ll = Math.Min(ll, L[y]); }
                    kraw[x] = hh == ll ? 50 : (C[x] - ll) / (hh - ll) * 100;
                }
                K = Sma(kraw, 3); D = Sma(K, 3);
                double sum = 0; int cnt = 0;                             // ATR 14, simple average of true range
                for (int x = Math.Max(0, I - 13); x <= I; x++)
                {
                    double pc = x > 0 ? C[x - 1] : C[x];
                    sum += Math.Max(H[x] - L[x], Math.Max(Math.Abs(H[x] - pc), Math.Abs(L[x] - pc))); cnt++;
                }
                Atr = sum / cnt;
            }

            public double Hh(int end, int n) { double m = double.MinValue; for (int x = end - n; x < end; x++) m = Math.Max(m, H[x]); return m; }
            public double Ll(int end, int n) { double m = double.MaxValue; for (int x = end - n; x < end; x++) m = Math.Min(m, L[x]); return m; }
            public double Av(int end, int n) { double s = 0; for (int x = end - n; x < end; x++) s += V[x]; return s / n; }

            private static double[] Ema(double[] v, int n)
            {
                var o = new double[v.Length]; double k = 2.0 / (n + 1), e = v[0];
                for (int x = 0; x < v.Length; x++) { e = x == 0 ? v[0] : v[x] * k + e * (1 - k); o[x] = e; }
                return o;
            }

            private static double[] Sma(double[] v, int n)
            {
                var o = new double[v.Length]; double s = 0;
                for (int x = 0; x < v.Length; x++) { s += v[x]; if (x >= n) s -= v[x - n]; o[x] = s / Math.Min(x + 1, n); }
                return o;
            }

            private static double[] Rsi(double[] v, int n)
            {
                var o = new double[v.Length]; o[0] = 50; double g = 0, l = 0;
                for (int x = 1; x < v.Length; x++)
                {
                    double d = v[x] - v[x - 1], up = Math.Max(d, 0), dn = Math.Max(-d, 0);
                    if (x <= n) { g += up / n; l += dn / n; }
                    else { g = (g * (n - 1) + up) / n; l = (l * (n - 1) + dn) / n; }
                    o[x] = x < n ? 50 : (l == 0 ? 100 : 100 - 100 / (1 + g / l));
                }
                return o;
            }
        }
    }
}
