// =====================================================================================
//  TrendPyramid  -  cTrader cBot (made for XAUUSD gold, hedging or netting account)
// -------------------------------------------------------------------------------------
//  1. FIND THE TREND: the 15-minute and 1-hour closes are on the same side of their EMA 50.
//  2. FIRST TRADE with a small lot (default 0.02) in the trend direction.
//     Stop = ATR(15m) x "First stop".
//  3. PULLBACK: price comes back at least "Pullback size" x ATR(15m) from the best price
//     since the last entry.
//  4. TREND RESUMES: a 15-minute candle closes beyond the previous candle's high (buys) /
//     low (sells) -> ADD a bigger trade (first lot + step x number of adds) in the same direction,
//     and move the stop of ALL trades to just beyond the pullback's low (buys) / high (sells).
//  5. Repeat on every new pullback until "Max adds" or the trend ends.
//  6. TREND ENDS: the shared stop is hit, or a 15-minute candle closes on the wrong side of
//     its EMA 50 -> everything closes. Then it waits for the next trend.
//  FVG + VSA: an add also needs the pullback to dip into a fair value gap of the trend AND a VSA
//  volume signal in the pullback (no supply / stopping volume for buys, no demand / upthrust for sells).
//  Safety: max loss per trend (% of balance), max spread.
//  6-month gold test (Jun-Dec 2026), these defaults (first stop 1.5 ATR, pullback 1.0 ATR, 6 adds,
//  +0.01 per add, FVG + VSA, EMA exit): +$8,685 with a 0.02 first lot, profit in all 3 periods,
//  worst dip $2,965, about 1 trend in 10 wins; coin-flip direction with the same rules +$6,689.
//  FVG only (VSA off): +$15,711, worst dip $3,019.
// =====================================================================================
using System;
using System.Linq;
using cAlgo.API;
using cAlgo.API.Indicators;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class TrendPyramid : Robot
    {
        [Parameter("First lot", Group = "Lots", DefaultValue = 0.02, MinValue = 0.01, Step = 0.01)]
        public double FirstLot { get; set; }

        [Parameter("Add this to the lot on each add", Group = "Lots", DefaultValue = 0.01, MinValue = 0, Step = 0.01)]
        public double LotStep { get; set; }

        [Parameter("Max adds per trend", Group = "Lots", DefaultValue = 6, MinValue = 0, MaxValue = 20)]
        public int MaxAdds { get; set; }

        [Parameter("EMA period (15m and 1h trend)", Group = "Trend", DefaultValue = 50, MinValue = 5)]
        public int EmaPeriod { get; set; }

        [Parameter("First stop (x ATR 15m)", Group = "Trend", DefaultValue = 1.5, MinValue = 0.2, Step = 0.1)]
        public double FirstStopAtr { get; set; }

        [Parameter("Pullback size (x ATR 15m)", Group = "Trend", DefaultValue = 1.0, MinValue = 0.2, Step = 0.1)]
        public double PullbackAtr { get; set; }

        [Parameter("Close all when 15m closes past EMA (trend over)", Group = "Trend", DefaultValue = true)]
        public bool ExitOnEma { get; set; }

        [Parameter("Adds need a pullback into a fair value gap (FVG)", Group = "FVG + VSA", DefaultValue = true)]
        public bool UseFvg { get; set; }

        [Parameter("Adds need VSA volume confirmation", Group = "FVG + VSA", DefaultValue = true)]
        public bool UseVsa { get; set; }

        [Parameter("Max loss per trend (% of balance, 0 = off)", Group = "Safety", DefaultValue = 10.0, MinValue = 0)]
        public double MaxLossPct { get; set; }

        [Parameter("Max spread (price)", Group = "Safety", DefaultValue = 0.80, MinValue = 0.01, Step = 0.05)]
        public double MaxSpread { get; set; }

        [Parameter("Label", Group = "Safety", DefaultValue = "TrendPyramid")]
        public string BotLabel { get; set; }

        private Bars m15, h1;
        private ExponentialMovingAverage ema15, ema60;
        private AverageTrueRange atr15;
        private int dir;                 // +1 buys, -1 sells, 0 none
        private double best, pbx, stop;
        private bool pulled;
        private int adds;
        private readonly System.Collections.Generic.List<double[]> zones = new System.Collections.Generic.List<double[]>();  // {bottom, top}
        private bool tapped, vok;
        private string status = "waiting for a trend";
        private string last = "-";

        protected override void OnStart()
        {
            m15 = MarketData.GetBars(TimeFrame.Minute15);
            h1 = MarketData.GetBars(TimeFrame.Hour);
            ema15 = Indicators.ExponentialMovingAverage(m15.ClosePrices, EmaPeriod);
            ema60 = Indicators.ExponentialMovingAverage(h1.ClosePrices, EmaPeriod);
            atr15 = Indicators.AverageTrueRange(m15, 14, MovingAverageType.Simple);
            m15.BarOpened += OnM15;
            // pick up trades left from an earlier run
            var mine = Mine();
            if (mine.Length > 0)
            {
                dir = mine[0].TradeType == TradeType.Buy ? 1 : -1;
                adds = mine.Length - 1;
                best = dir > 0 ? Symbol.Bid : Symbol.Ask;
                stop = mine.Where(p => p.StopLoss.HasValue).Select(p => p.StopLoss.Value).DefaultIfEmpty(0).First();
                status = "continuing the open trend";
            }
            Print("TrendPyramid started on {0}: first lot {1}, +{2} per add, max {3} adds", SymbolName, FirstLot, LotStep, MaxAdds);
        }

        private Position[] Mine() { return Positions.FindAll(BotLabel, SymbolName); }

        private int Side(Bars b, ExponentialMovingAverage e)
        {
            if (b.Count < EmaPeriod + 5) return 0;
            double c = b.ClosePrices.Last(1), v = e.Result.Last(1);
            return c > v ? 1 : (c < v ? -1 : 0);
        }

        // VSA on the last closed 15m candle, for a pullback inside a d-trend:
        // buys: no supply (down candle, narrow, volume below the 2 before) or stopping volume (down candle, high volume, closes in the upper half)
        // sells: no demand or upthrust (mirror)
        private bool VsaOk(int d)
        {
            if (m15.Count < 30) return false;
            double o = m15.OpenPrices.Last(1), h = m15.HighPrices.Last(1), l = m15.LowPrices.Last(1), c = m15.ClosePrices.Last(1);
            double v = m15.TickVolumes.Last(1), v1 = m15.TickVolumes.Last(2), v2 = m15.TickVolumes.Last(3);
            double r = h - l, ar = 0, av = 0;
            for (int k = 2; k <= 21; k++) { ar += m15.HighPrices.Last(k) - m15.LowPrices.Last(k); av += m15.TickVolumes.Last(k); }
            ar /= 20; av /= 20;
            if (r <= 0 || ar <= 0 || av <= 0) return false;
            if (d > 0)
                return (c < o && r < ar && v < v1 && v < v2) || (c < o && v > 1.5 * av && c >= l + 0.5 * r);
            return (c > o && r < ar && v < v1 && v < v2) || (c > o && v > 1.5 * av && c <= h - 0.5 * r);
        }

        private double Units(double lots)
        {
            double u = Symbol.NormalizeVolumeInUnits(Symbol.QuantityToVolumeInUnits(lots), RoundingMode.Down);
            return Math.Max(u, Symbol.VolumeInUnitsMin);
        }

        private bool Open(int d, double lots, double stopPrice, string why)
        {
            if (Symbol.Spread > MaxSpread) { last = string.Format("{0:HH:mm} skipped {1}: spread {2:0.00} above {3:0.00}", Server.Time, why, Symbol.Spread, MaxSpread); return false; }
            double entry = d > 0 ? Symbol.Ask : Symbol.Bid;
            double slPips = Math.Abs(entry - stopPrice) / Symbol.PipSize;
            if (slPips < 1) slPips = 1;
            var r = ExecuteMarketOrder(d > 0 ? TradeType.Buy : TradeType.Sell, SymbolName, Units(lots), BotLabel, slPips, null, why);
            last = string.Format("{0:HH:mm} {1}: {2} {3:0.00} lots at {4:0.00}, stop {5:0.00} ({6})", Server.Time, why, d > 0 ? "BUY" : "SELL", lots, entry, stopPrice,
                                 r.IsSuccessful ? "ok" : "REFUSED: " + r.Error);
            Print(last);
            return r.IsSuccessful;
        }

        private void CloseAll(string why)
        {
            foreach (var p in Mine()) ClosePosition(p);
            last = string.Format("{0:HH:mm} closed all: {1}", Server.Time, why);
            Print(last);
            dir = 0; adds = 0; pulled = false;
        }

        // decisions on every closed 15-minute candle
        private void OnM15(BarOpenedEventArgs args)
        {
            var mine = Mine();
            if (mine.Length == 0 && dir != 0) { dir = 0; adds = 0; pulled = false; last = string.Format("{0:HH:mm} trend closed by the stop", Server.Time); }
            double atr = atr15.Result.Last(1);
            if (double.IsNaN(atr) || atr <= 0) return;
            double hi = m15.HighPrices.Last(1), lo = m15.LowPrices.Last(1), cl = m15.ClosePrices.Last(1);

            if (dir == 0)
            {
                int a = Side(m15, ema15), b = Side(h1, ema60);
                if (a == 0 || a != b) { status = "waiting for the 15m and 1h trends to agree"; return; }
                double entry = a > 0 ? Symbol.Ask : Symbol.Bid;
                double st = entry - a * FirstStopAtr * atr;
                if (Open(a, FirstLot, st, "trend start"))
                {
                    dir = a; adds = 0; pulled = false; best = entry; stop = st;
                    zones.Clear(); tapped = false; vok = false;
                    status = (a > 0 ? "UP" : "DOWN") + " trend: first trade open";
                }
                return;
            }

            if (ExitOnEma && ((dir > 0 && cl < ema15.Result.Last(1)) || (dir < 0 && cl > ema15.Result.Last(1))))
            {
                CloseAll("15m closed past the EMA, trend over");
                status = "waiting for a trend";
                return;
            }

            // fair value gaps in the trend direction, and whether a pullback dipped into one
            double h3 = m15.HighPrices.Last(3), l3 = m15.LowPrices.Last(3);
            if (dir > 0 && lo > h3) zones.Add(new[] { h3, lo });
            if (dir < 0 && hi < l3) zones.Add(new[] { hi, l3 });
            bool pbBar = dir > 0 ? best - lo >= PullbackAtr * atr : hi - best >= PullbackAtr * atr;
            for (int z = zones.Count - 1; z >= 0; z--)
            {
                double bot = zones[z][0], top = zones[z][1];
                if ((dir > 0 && cl < bot) || (dir < 0 && cl > top)) { zones.RemoveAt(z); continue; }   // gap broken
                if ((dir > 0 && lo <= top) || (dir < 0 && hi >= bot)) tapped = tapped || pulled || pbBar;
            }
            if (zones.Count > 20) zones.RemoveRange(0, zones.Count - 20);

            bool resume;
            if (dir > 0)
            {
                best = Math.Max(best, hi);
                if (best - lo >= PullbackAtr * atr) { if (!pulled) pbx = lo; pulled = true; pbx = Math.Min(pbx, lo); }
                resume = pulled && cl > m15.HighPrices.Last(2);
            }
            else
            {
                best = Math.Min(best, lo);
                if (hi - best >= PullbackAtr * atr) { if (!pulled) pbx = hi; pulled = true; pbx = Math.Max(pbx, hi); }
                resume = pulled && cl < m15.LowPrices.Last(2);
            }
            if (pulled && VsaOk(dir)) vok = true;
            status = string.Format("{0} trend: {1} trade(s), {2}{3}{4}", dir > 0 ? "UP" : "DOWN", mine.Length,
                                   pulled ? string.Format("pullback to {0:0.00}", pbx) : "waiting for a pullback",
                                   UseFvg && pulled ? (tapped ? ", FVG tapped" : ", waiting for an FVG tap") : "",
                                   UseVsa && pulled ? (vok ? ", VSA ok" : ", waiting for VSA") : "");

            if (resume && adds < MaxAdds && (!UseFvg || tapped) && (!UseVsa || vok))
            {
                double newStop = pbx - dir * 0.1 * atr;
                double lots = FirstLot + LotStep * (adds + 1);
                if (Open(dir, lots, newStop, string.Format("add {0} after pullback", adds + 1)))
                {
                    adds++;
                    stop = dir > 0 ? Math.Max(stop, newStop) : (stop == 0 ? newStop : Math.Min(stop, newStop));
                    foreach (var p in Mine())
                    {
                        bool tighter = !p.StopLoss.HasValue || (dir > 0 ? stop > p.StopLoss.Value : stop < p.StopLoss.Value);
                        if (tighter) ModifyPosition(p, stop, p.TakeProfit);
                    }
                    pulled = false; tapped = false; vok = false;
                    best = dir > 0 ? Symbol.Bid : Symbol.Ask;
                }
            }
        }

        protected override void OnTick()
        {
            var mine = Mine();
            if (mine.Length > 0 && MaxLossPct > 0)
            {
                double net = mine.Sum(p => p.NetProfit);
                if (net <= -Account.Balance * MaxLossPct / 100.0) { CloseAll(string.Format("max loss per trend {0}% reached", MaxLossPct)); status = "waiting for a trend"; }
            }
            double lots = mine.Sum(p => p.Quantity), pl = mine.Sum(p => p.NetProfit);
            Chart.DrawStaticText("tp", string.Format(
                "TrendPyramid  {0}\nStatus: {1}\nOpen: {2} trades, {3:0.00} lots, P/L {4:+0.00;-0.00;0.00}   adds {5}/{6}   stop {7}\nLast: {8}",
                SymbolName, status, mine.Length, lots, pl, adds, MaxAdds, stop != 0 && mine.Length > 0 ? stop.ToString("0.00") : "-", last),
                VerticalAlignment.Top, HorizontalAlignment.Left, Color.White);
        }

        protected override void OnStop() { Chart.RemoveObject("tp"); }
    }
}
