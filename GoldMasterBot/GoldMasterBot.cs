using System;
using cAlgo.API;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class GoldMasterBot : Robot
    {
        // ==================== MASTER SETTINGS ====================
        [Parameter("Risk % per trade", DefaultValue = 2.5, MinValue = 1.0, MaxValue = 6.0)]
        public double RiskPercent { get; set; }

        [Parameter("Take Profit RR", DefaultValue = 1.6)]
        public double RR { get; set; }

        [Parameter("Break Even at (RR)", DefaultValue = 0.8)]
        public double BreakEvenAt { get; set; }

        [Parameter("Trailing Start (RR)", DefaultValue = 1.1)]
        public double TrailStart { get; set; }

        [Parameter("Trailing Distance (pips)", DefaultValue = 25)]
        public double TrailPips { get; set; }

        [Parameter("Max Trades per Day", DefaultValue = 20)]
        public int MaxTradesPerDay { get; set; }

        [Parameter("Max Spread (pips)", DefaultValue = 40)]
        public double MaxSpread { get; set; }

        // ==================== INTERNAL ====================
        private const string Label = "GoldMaster";
        private int tradesToday = 0;
        private DateTime lastDay;

        protected override void OnStart()
        {
            lastDay = Server.Time.Date;
            Print("Gold Master Bot Started | Risk: {0}%", RiskPercent);
        }

        protected override void OnBar()
        {
            // Reset daily trades
            if (Server.Time.Date != lastDay)
            {
                tradesToday = 0;
                lastDay = Server.Time.Date;
            }

            if (tradesToday >= MaxTradesPerDay) return;
            if (Bars.Count < 40) return;
            if (Symbol.Spread / Symbol.PipSize > MaxSpread) return;

            // Trade from 06:00 to 21:00 UTC
            int hour = Server.Time.Hour;
            if (hour < 6 || hour > 21) return;

            int i = Bars.Count - 2;   // last closed candle (Bars.X[i] counts from the oldest bar)

            if (IsBullishWick(i) && IsHighVolume(i))
                PlaceOrder(TradeType.Buy, i);

            if (IsBearishWick(i) && IsHighVolume(i))
                PlaceOrder(TradeType.Sell, i);
        }

        protected override void OnTick()
        {
            ManageOpenPositions();
        }

        // ==================== ORDER PLACEMENT ====================
        private void PlaceOrder(TradeType type, int i)
        {
            // Cancel old pending orders of same direction
            foreach (var order in PendingOrders)
            {
                if (order.Label == Label && order.TradeType == type)
                    CancelPendingOrder(order);
            }

            double entry, sl, riskPips, tp;

            if (type == TradeType.Buy)
            {
                entry = Bars.HighPrices[i] + Symbol.PipSize;
                sl = Bars.LowPrices[i] - Symbol.PipSize * 3;
                riskPips = (entry - sl) / Symbol.PipSize;
                tp = entry + riskPips * RR * Symbol.PipSize;
            }
            else
            {
                entry = Bars.LowPrices[i] - Symbol.PipSize;
                sl = Bars.HighPrices[i] + Symbol.PipSize * 3;
                riskPips = (sl - entry) / Symbol.PipSize;
                tp = entry - riskPips * RR * Symbol.PipSize;
            }

            if (riskPips < 8) return;

            double volume = CalculateVolume(riskPips);
            if (volume <= 0) return;

            var result = PlaceStopOrder(type, SymbolName, volume, entry, Label, riskPips, riskPips * RR);   // SL/TP in pips

            if (result.IsSuccessful)
            {
                tradesToday++;
                Print(type + " Order Placed | Trades today: " + tradesToday);
            }
        }

        // ==================== POSITION MANAGEMENT ====================
        private void ManageOpenPositions()
        {
            foreach (var position in Positions)
            {
                if (position.Label != Label) continue;

                if (!position.StopLoss.HasValue || !position.TakeProfit.HasValue) continue;
                bool isBuy = position.TradeType == TradeType.Buy;
                double entry = position.EntryPrice;
                double current = isBuy ? Symbol.Bid : Symbol.Ask;
                // original risk = TP distance / RR (the TP is never moved), so it stays fixed after the stop moves
                double risk = Math.Abs(position.TakeProfit.Value - entry) / RR;
                double profit = isBuy ? current - entry : entry - current;

                // Break Even (only if the stop is still worse than break-even, so it never undoes the trailing stop)
                double beSl = isBuy ? entry + Symbol.PipSize * 2 : entry - Symbol.PipSize * 2;
                bool stopWorseThanBe = isBuy ? position.StopLoss.Value < beSl : position.StopLoss.Value > beSl;
                if (profit >= risk * BreakEvenAt && stopWorseThanBe)
                    position.ModifyStopLossPrice(beSl);

                // Trailing Stop
                if (profit >= risk * TrailStart)
                {
                    double trailDistance = TrailPips * Symbol.PipSize;

                    if (position.TradeType == TradeType.Buy)
                    {
                        double newSl = current - trailDistance;
                        if (newSl > position.StopLoss.Value)
                            position.ModifyStopLossPrice(newSl);
                    }
                    else
                    {
                        double newSl = current + trailDistance;
                        if (newSl < position.StopLoss.Value)
                            position.ModifyStopLossPrice(newSl);
                    }
                }
            }
        }

        // ==================== WICK LOGIC (M5 tuned) ====================
        private bool IsBullishWick(int i)
        {
            double open = Bars.OpenPrices[i];
            double high = Bars.HighPrices[i];
            double low = Bars.LowPrices[i];
            double close = Bars.ClosePrices[i];

            double body = Math.Abs(close - open);
            double range = high - low;
            double lowerWick = Math.Min(open, close) - low;
            double upperWick = high - Math.Max(open, close);

            if (range == 0 || body == 0) return false;

            return lowerWick > body * 1.55 &&
                   lowerWick > upperWick * 1.25 &&
                   (lowerWick / range) > 0.44 &&
                   close > low + range * 0.45;
        }

        private bool IsBearishWick(int i)
        {
            double open = Bars.OpenPrices[i];
            double high = Bars.HighPrices[i];
            double low = Bars.LowPrices[i];
            double close = Bars.ClosePrices[i];

            double body = Math.Abs(close - open);
            double range = high - low;
            double upperWick = high - Math.Max(open, close);
            double lowerWick = Math.Min(open, close) - low;

            if (range == 0 || body == 0) return false;

            return upperWick > body * 1.55 &&
                   upperWick > lowerWick * 1.25 &&
                   (upperWick / range) > 0.44 &&
                   close < high - range * 0.45;
        }

        // ==================== VOLUME ====================
        private bool IsHighVolume(int i)
        {
            double vol = Bars.TickVolumes[i];
            double avg = 0;

            for (int j = 1; j <= 12; j++)
                avg += Bars.TickVolumes[i - j];   // the 12 candles before it

            avg /= 12;
            return vol > avg * 1.22;
        }

        // ==================== COMPOUNDING ====================
        private double CalculateVolume(double riskPips)
        {
            double riskMoney = Account.Balance * RiskPercent / 100.0;
            double volume = riskMoney / (riskPips * Symbol.PipValue);
            volume = Symbol.NormalizeVolumeInUnits(volume, RoundingMode.Down);

            if (volume < Symbol.VolumeInUnitsMin) return 0;
            return Math.Min(volume, Symbol.VolumeInUnitsMax);
        }
    }
}