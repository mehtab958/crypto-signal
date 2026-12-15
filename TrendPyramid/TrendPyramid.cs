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
//  Safety: max loss per trend (% of balance), max spread.
//  6-month gold test (Jun-Dec 2026), these defaults (first stop 2.5 ATR, pullback 1.5 ATR, 3 adds,
//  +0.01 per add, EMA exit): +$8,441 with a 0.02 first lot, profit in all 3 periods, worst dip $2,972,
//  about 1 trend in 10 wins. Random-direction entries with the same adds made a similar amount.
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

        [Parameter("Max adds per trend", Group = "Lots", DefaultValue = 3, MinValue = 0, MaxValue = 20)]
        public int MaxAdds { get; set; }

        [Parameter("EMA period (15m and 1h trend)", Group = "Trend", DefaultValue = 50, MinValue = 5)]
        public int EmaPeriod { get; set; }

        [Parameter("First stop (x ATR 15m)", Group = "Trend", DefaultValue = 2.5, MinValue = 0.2, Step = 0.1)]
        public double FirstStopAtr { get; set; }

        [Parameter("Pullback size (x ATR 15m)", Group = "Trend", DefaultValue = 1.5, MinValue = 0.2, Step = 0.1)]
        public double PullbackAtr { get; set; }

        [Parameter("Close all when 15m closes past EMA (trend over)", Group = "Trend", DefaultValue = true)]
        public bool ExitOnEma { get; set; }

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
            status = string.Format("{0} trend: {1} trade(s), {2}", dir > 0 ? "UP" : "DOWN", mine.Length,
                                   pulled ? string.Format("pullback to {0:0.00}, waiting for the trend to resume", pbx) : "waiting for a pullback");

            if (resume && adds < MaxAdds)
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
                    pulled = false;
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
