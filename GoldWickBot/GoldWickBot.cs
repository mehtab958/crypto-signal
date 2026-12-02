using System;
using cAlgo.API;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class GoldWickBot : Robot
    {
        // ==================== SETTINGS ====================
        [Parameter("Risk %", DefaultValue = 1.0)]
        public double RiskPercent { get; set; }

        [Parameter("Take Profit RR", DefaultValue = 2.0)]
        public double RR { get; set; }

        [Parameter("Max Spread (pips)", DefaultValue = 30)]
        public double MaxSpread { get; set; }

        // ==================== INTERNAL ====================
        private const string Label = "GoldWick";

        protected override void OnBar()
        {
            if (Bars.Count < 30) return;

            // Spread protection
            if (Symbol.Spread / Symbol.PipSize > MaxSpread) return;

            // Only trade London + New York (UTC)
            int hour = Server.Time.Hour;
            if (hour < 7 || hour > 20) return;

            int i = 1; // last closed candle

            // ===== BULLISH SHARP WICK =====
            if (IsBullishWick(i) && IsHighVolume(i))
            {
                CancelOldOrders(TradeType.Buy);

                double entry = Bars.HighPrices.Last(i) + Symbol.PipSize * 2;
                double sl = Bars.LowPrices.Last(i) - Symbol.PipSize * 5;
                double riskPips = (entry - sl) / Symbol.PipSize;

                if (riskPips < 15) return;

                double volume = GetVolume(riskPips);
                if (volume <= 0) return;

                double tp = entry + riskPips * RR * Symbol.PipSize;

                PlaceStopOrder(TradeType.Buy, SymbolName, volume, entry, Label, riskPips, riskPips * RR);   // SL/TP in pips from entry
                Print("BUY stop at {0}, SL {1}, TP {2}", entry, sl, tp);
            }

            // ===== BEARISH SHARP WICK =====
            if (IsBearishWick(i) && IsHighVolume(i))
            {
                CancelOldOrders(TradeType.Sell);

                double entry = Bars.LowPrices.Last(i) - Symbol.PipSize * 2;
                double sl = Bars.HighPrices.Last(i) + Symbol.PipSize * 5;
                double riskPips = (sl - entry) / Symbol.PipSize;

                if (riskPips < 15) return;

                double volume = GetVolume(riskPips);
                if (volume <= 0) return;

                double tp = entry - riskPips * RR * Symbol.PipSize;

                PlaceStopOrder(TradeType.Sell, SymbolName, volume, entry, Label, riskPips, riskPips * RR);  // SL/TP in pips from entry
                Print("SELL stop at {0}, SL {1}, TP {2}", entry, sl, tp);
            }
        }

        // ==================== WICK LOGIC ====================
        private bool IsBullishWick(int i)
        {
            double open = Bars.OpenPrices.Last(i);
            double high = Bars.HighPrices.Last(i);
            double low = Bars.LowPrices.Last(i);
            double close = Bars.ClosePrices.Last(i);

            double body = Math.Abs(close - open);
            double range = high - low;
            double lowerWick = Math.Min(open, close) - low;
            double upperWick = high - Math.Max(open, close);

            if (range == 0 || body == 0) return false;

            return lowerWick > body * 2.3 &&
                   lowerWick > upperWick * 2 &&
                   (lowerWick / range) > 0.60 &&
                   close > (low + range * 0.55);
        }

        private bool IsBearishWick(int i)
        {
            double open = Bars.OpenPrices.Last(i);
            double high = Bars.HighPrices.Last(i);
            double low = Bars.LowPrices.Last(i);
            double close = Bars.ClosePrices.Last(i);

            double body = Math.Abs(close - open);
            double range = high - low;
            double upperWick = high - Math.Max(open, close);
            double lowerWick = Math.Min(open, close) - low;

            if (range == 0 || body == 0) return false;

            return upperWick > body * 2.3 &&
                   upperWick > lowerWick * 2 &&
                   (upperWick / range) > 0.60 &&
                   close < (high - range * 0.55);
        }

        // ==================== VSA VOLUME ====================
        private bool IsHighVolume(int i)
        {
            double vol = Bars.TickVolumes.Last(i);
            double avg = 0;

            for (int j = 1; j <= 20; j++)
                avg += Bars.TickVolumes.Last(i + j);

            avg /= 20;
            return vol > avg * 1.6;
        }

        // ==================== RISK ====================
        private double GetVolume(double riskPips)
        {
            double riskMoney = Account.Balance * RiskPercent / 100;
            double volume = riskMoney / (riskPips * Symbol.PipValue);
            volume = Symbol.NormalizeVolumeInUnits(volume, RoundingMode.Down);

            if (volume < Symbol.VolumeInUnitsMin) return 0;
            return Math.Min(volume, Symbol.VolumeInUnitsMax);
        }

        private void CancelOldOrders(TradeType type)
        {
            foreach (var order in PendingOrders)
            {
                if (order.Label == Label && order.TradeType == type)
                    CancelPendingOrder(order);
            }
        }
    }
}