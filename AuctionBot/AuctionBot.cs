// =====================================================================================
//  AuctionBot  -  cTrader cBot (Auction Market Theory: acceptance and failed auctions)
// -------------------------------------------------------------------------------------
//  VALUE:      yesterday's (UTC) volume profile from 1-minute candles -> POC, value area high
//              (VAH) and low (VAL) with 70% of the volume. Drawn on the chart.
//  ACCEPTANCE: N closes in a row above VAH (signal timeframe) = price accepted above value.
//              First pullback that holds VAH -> BUY. TP = VAH + value-area width.
//              Mirror below VAL -> SELL.
//  FAILED AUCTION: price pokes above VAH but closes back inside before acceptance -> SELL
//              back to the POC. Mirror below VAL -> BUY.
//  Stop: beyond the signal candle (+0.2 ATR), at least 0.5 ATR away. One signal of each
//  kind per day. Lots from risk % of balance (works on cent accounts) or fixed lots.
//  6-month test (Jun-Dec 2026): Bitcoin, 15m, acceptance after 3 closes: +16.9R (random direction
//  -10.3R), one of three periods slightly negative. Failed auctions lost on gold and Bitcoin (off by
//  default). On gold no setting beat random entries. Best used on BTCUSD.
// =====================================================================================
using System;
using System.Collections.Generic;
using System.Linq;
using cAlgo.API;
using cAlgo.API.Indicators;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class AuctionBot : Robot
    {
        [Parameter("Signal timeframe", Group = "Auction", DefaultValue = "Minute15")]
        public TimeFrame SignalTf { get; set; }

        [Parameter("Acceptance = closes outside value in a row", Group = "Auction", DefaultValue = 3, MinValue = 1, MaxValue = 20)]
        public int AcceptBars { get; set; }

        [Parameter("Retest tolerance (x ATR)", Group = "Auction", DefaultValue = 0.15, MinValue = 0, Step = 0.05)]
        public double RetestTol { get; set; }

        [Parameter("Value area %", Group = "Auction", DefaultValue = 70, MinValue = 50, MaxValue = 95)]
        public double ValuePct { get; set; }

        [Parameter("Profile rows", Group = "Auction", DefaultValue = 40, MinValue = 10, MaxValue = 200)]
        public int Rows { get; set; }

        [Parameter("Trade after acceptance (trend)", Group = "Signals", DefaultValue = true)]
        public bool TradeAcceptance { get; set; }

        [Parameter("Trade failed auctions (back to POC)", Group = "Signals", DefaultValue = false)]
        public bool TradeRejection { get; set; }

        [Parameter("One signal of each kind per day", Group = "Signals", DefaultValue = true)]
        public bool OnePerDay { get; set; }

        [Parameter("Stop beyond the candle (x ATR)", Group = "Risk", DefaultValue = 0.2, MinValue = 0, Step = 0.05)]
        public double SlBuffer { get; set; }

        [Parameter("Min stop (x ATR)", Group = "Risk", DefaultValue = 0.5, MinValue = 0.1, Step = 0.05)]
        public double MinStopAtr { get; set; }

        [Parameter("Risk % per trade (0 = fixed lots)", Group = "Risk", DefaultValue = 1.0, MinValue = 0, MaxValue = 10)]
        public double RiskPct { get; set; }

        [Parameter("Fixed lots", Group = "Risk", DefaultValue = 0.01, MinValue = 0.01, Step = 0.01)]
        public double FixedLots { get; set; }

        [Parameter("Max hold (hours)", Group = "Risk", DefaultValue = 12, MinValue = 1)]
        public int MaxHoldHours { get; set; }

        [Parameter("Max spread (x ATR)", Group = "Risk", DefaultValue = 0.3, MinValue = 0.01, Step = 0.05)]
        public double MaxSpreadAtr { get; set; }

        [Parameter("Label", Group = "Risk", DefaultValue = "AuctionBot")]
        public string BotLabel { get; set; }

        private Bars m1, sig;
        private AverageTrueRange atr;
        private DateTime valueDay = DateTime.MinValue;
        private double vah = double.NaN, val = double.NaN, poc = double.NaN;
        private int above, below;
        private bool accUp, accDn;
        private DateTime accTime;
        private readonly HashSet<string> done = new HashSet<string>();
        private string state = "starting";
        private string last = "-";

        protected override void OnStart()
        {
            m1 = MarketData.GetBars(TimeFrame.Minute);
            sig = MarketData.GetBars(SignalTf);
            atr = Indicators.AverageTrueRange(sig, 14, MovingAverageType.Simple);
            sig.BarOpened += OnSignalBar;
            NewDay(Server.Time.Date);
            Timer.Start(10);
            Print("AuctionBot started on {0}, signals on {1}, acceptance {2} closes, risk {3}%", SymbolName, SignalTf, AcceptBars, RiskPct);
        }

        // ---------------- yesterday's volume profile
        private void NewDay(DateTime day)
        {
            valueDay = day;
            above = below = 0; accUp = accDn = false; done.Clear();
            vah = val = poc = double.NaN;
            var from = day.AddDays(-1);
            int guard = 0;
            while (m1.Count > 0 && m1.OpenTimes[0] > from && guard++ < 20)
                if (m1.LoadMoreHistory() <= 0) break;
            var hs = new List<double>(); var ls = new List<double>(); var vs = new List<double>();
            for (int i = 0; i < m1.Count; i++)
            {
                var t = m1.OpenTimes[i];
                if (t < from || t >= day) continue;
                hs.Add(m1.HighPrices[i]); ls.Add(m1.LowPrices[i]); vs.Add(m1.TickVolumes[i] > 0 ? m1.TickVolumes[i] : 1);
            }
            if (hs.Count < 300) { state = string.Format("no value area today: only {0} one-minute candles yesterday", hs.Count); DrawLevels(); return; }
            double hi = hs.Max(), lo = ls.Min();
            if (hi <= lo) return;
            double st = (hi - lo) / Rows;
            var prof = new double[Rows];
            for (int i = 0; i < hs.Count; i++)
            {
                int r0 = Math.Max(0, Math.Min(Rows - 1, (int)Math.Floor((ls[i] - lo) / st)));
                int r1 = Math.Max(0, Math.Min(Rows - 1, (int)Math.Floor((hs[i] - lo) / st)));
                double share = vs[i] / (r1 - r0 + 1);
                for (int r = r0; r <= r1; r++) prof[r] += share;
            }
            double total = prof.Sum();
            int pr = Array.IndexOf(prof, prof.Max()), up = pr, dn = pr;
            double acc = prof[pr];
            while (acc < total * ValuePct / 100.0 && (up < Rows - 1 || dn > 0))
            {
                double vu = up < Rows - 1 ? prof[up + 1] : -1, vd = dn > 0 ? prof[dn - 1] : -1;
                if (vu >= vd) { up++; acc += vu; } else { dn--; acc += vd; }
            }
            vah = lo + (up + 1) * st; val = lo + dn * st; poc = lo + (pr + 0.5) * st;
            state = "inside value (balance)";
            Print("AuctionBot: value for {0:yyyy-MM-dd}: VAH {1:0.00} VAL {2:0.00} POC {3:0.00}", day, vah, val, poc);
            DrawLevels();
        }

        private void DrawLevels()
        {
            if (double.IsNaN(vah)) { Chart.RemoveObject("ab_vah"); Chart.RemoveObject("ab_val"); Chart.RemoveObject("ab_poc"); return; }
            Chart.DrawHorizontalLine("ab_vah", vah, Color.DeepSkyBlue, 2, LineStyle.Solid);
            Chart.DrawHorizontalLine("ab_val", val, Color.DeepSkyBlue, 2, LineStyle.Solid);
            Chart.DrawHorizontalLine("ab_poc", poc, Color.Orange, 2, LineStyle.Solid);
        }

        // ---------------- signals on each closed signal-timeframe candle
        private void OnSignalBar(BarOpenedEventArgs args)
        {
            if (Server.Time.Date != valueDay) NewDay(Server.Time.Date);
            if (double.IsNaN(vah)) return;
            double a = atr.Result.Last(1);
            if (double.IsNaN(a) || a <= 0) return;
            double hi = sig.HighPrices.Last(1), lo = sig.LowPrices.Last(1), cl = sig.ClosePrices.Last(1);
            int pa = above, pb = below;
            above = cl > vah ? above + 1 : 0;
            below = cl < val ? below + 1 : 0;
            var barTime = sig.OpenTimes.Last(1);
            if (!accUp && above >= AcceptBars) { accUp = true; accDn = false; accTime = barTime; last = string.Format("{0:HH:mm} ACCEPTED above value", Server.Time); Print("AuctionBot: " + last); }
            if (!accDn && below >= AcceptBars) { accDn = true; accUp = false; accTime = barTime; last = string.Format("{0:HH:mm} ACCEPTED below value", Server.Time); Print("AuctionBot: " + last); }

            double w = vah - val;
            if (TradeAcceptance && accUp && barTime > accTime && lo <= vah + RetestTol * a && cl > vah) Try("ACC", 1, lo - SlBuffer * a, vah + w, a, "accepted above VAH, retest held");
            if (TradeAcceptance && accDn && barTime > accTime && hi >= val - RetestTol * a && cl < val) Try("ACC", -1, hi + SlBuffer * a, val - w, a, "accepted below VAL, retest held");
            if (TradeRejection && !accUp && hi > vah && cl < vah && pa < AcceptBars) Try("REJ", -1, hi + SlBuffer * a, poc, a, "failed auction above VAH, target POC");
            if (TradeRejection && !accDn && lo < val && cl > val && pb < AcceptBars) Try("REJ", 1, lo - SlBuffer * a, poc, a, "failed auction below VAL, target POC");

            state = accUp ? "ACCEPTED above value: buying pullbacks to VAH" : accDn ? "ACCEPTED below value: selling pullbacks to VAL" :
                    cl > vah ? string.Format("buying auction above VAH ({0}/{1} closes)", above, AcceptBars) :
                    cl < val ? string.Format("selling auction below VAL ({0}/{1} closes)", below, AcceptBars) : "inside value (balance)";
        }

        private void Try(string kind, int d, double slPrice, double tpPrice, double a, string why)
        {
            string key = kind + d;
            if (OnePerDay && done.Contains(key)) return;
            double entry = d > 0 ? Symbol.Ask : Symbol.Bid;
            double tpDist = (tpPrice - entry) * d;
            if (tpDist <= 0) { last = string.Format("{0:HH:mm} {1} skipped: price already past the target", Server.Time, why); return; }
            double slDist = Math.Max((entry - slPrice) * d, MinStopAtr * a);
            if (Symbol.Spread > MaxSpreadAtr * a) { last = string.Format("{0:HH:mm} {1} skipped: spread {2} too wide", Server.Time, why, Symbol.Spread); return; }
            double units;
            if (RiskPct > 0)
            {
                double perUnit = slDist / Symbol.PipSize * Symbol.PipValue;
                units = Symbol.NormalizeVolumeInUnits(Account.Balance * RiskPct / 100.0 / perUnit, RoundingMode.Down);
                if (units < Symbol.VolumeInUnitsMin)
                {
                    double minRisk = Symbol.VolumeInUnitsMin * perUnit;
                    if (minRisk > 2 * Account.Balance * RiskPct / 100.0) { last = string.Format("{0:HH:mm} {1} skipped: smallest lot risks {2:0.00}", Server.Time, why, minRisk); return; }
                    units = Symbol.VolumeInUnitsMin;
                }
            }
            else units = Math.Max(Symbol.VolumeInUnitsMin, Symbol.NormalizeVolumeInUnits(Symbol.QuantityToVolumeInUnits(FixedLots), RoundingMode.Down));
            done.Add(key);
            var r = ExecuteMarketOrder(d > 0 ? TradeType.Buy : TradeType.Sell, SymbolName, units, BotLabel, slDist / Symbol.PipSize, tpDist / Symbol.PipSize, kind);
            last = string.Format("{0:HH:mm} {1} {2}: {3} lots, SL {4:0.00} away, TP {5:0.00} away ({6})", Server.Time, d > 0 ? "BUY" : "SELL", why,
                Symbol.VolumeInUnitsToQuantity(units), slDist, tpDist, r.IsSuccessful ? "ok" : "REFUSED: " + r.Error);
            Print("AuctionBot: " + last);
        }

        protected override void OnTimer()
        {
            foreach (var p in Positions.FindAll(BotLabel, SymbolName))
                if ((Server.Time - p.EntryTime).TotalHours >= MaxHoldHours) ClosePosition(p);
            if (Server.Time.Date != valueDay) NewDay(Server.Time.Date);
            Chart.DrawStaticText("ab", string.Format("AuctionBot  {0}  ({1})\nVAH {2}   POC {3}   VAL {4}\nState: {5}\nLast: {6}",
                SymbolName, SignalTf, double.IsNaN(vah) ? "-" : vah.ToString("0.00"), double.IsNaN(poc) ? "-" : poc.ToString("0.00"),
                double.IsNaN(val) ? "-" : val.ToString("0.00"), state, last), VerticalAlignment.Top, HorizontalAlignment.Left, Color.White);
        }

        protected override void OnStop()
        {
            Chart.RemoveObject("ab"); Chart.RemoveObject("ab_vah"); Chart.RemoveObject("ab_val"); Chart.RemoveObject("ab_poc");
        }
    }
}
