// ============================================================================
//  GoldBasketScalper  -  cTrader cBot (cTrader Automate, C#)
//  Aggressive XAUUSD basket scalper
//
//  HOW IT WORKS
//  1. Trend filter : fast EMA vs slow EMA on the trend timeframe.
//  2. Entry        : RSI pullback on the signal timeframe, trend direction only
//                    (RSI crosses back out of oversold / overbought).
//  3. Stacking     : if price moves against the basket it opens more trades in
//                    the same direction, spaced by ATR, each one bigger.
//  4. Exit         : the WHOLE basket closes once its NET profit (incl. swap and
//                    commission) is green by the target, with optional trailing.
//  5. Keeps going  : after a winning basket it starts the next one right away
//                    while the trend still agrees - no waiting for a new signal.
//  6. Protection   : hard basket stop (% of balance), daily loss limit, spread
//                    filter, session hours, Friday flatten.
//
//  All hours are UTC (Pakistan time = UTC + 5).
//  No bot is guaranteed profitable. Backtest + demo before real money.
// ============================================================================
using System;
using cAlgo.API;
using cAlgo.API.Indicators;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    public enum DirectionMode
    {
        Both,
        BuyOnly,
        SellOnly
    }

    [Robot(AccessRights = AccessRights.None, TimeZone = TimeZones.UTC)]
    public class GoldBasketScalper : Robot
    {
        // ------------------------------------------------------------ Entry
        [Parameter("Signal Timeframe", Group = "Entry", DefaultValue = "Minute5")]
        public TimeFrame SignalTimeFrame { get; set; }

        [Parameter("Trend Timeframe", Group = "Entry", DefaultValue = "Minute15")]
        public TimeFrame TrendTimeFrame { get; set; }

        [Parameter("Fast EMA", Group = "Entry", DefaultValue = 50, MinValue = 2)]
        public int FastEmaPeriod { get; set; }

        [Parameter("Slow EMA", Group = "Entry", DefaultValue = 200, MinValue = 2)]
        public int SlowEmaPeriod { get; set; }

        [Parameter("RSI Period", Group = "Entry", DefaultValue = 7, MinValue = 2)]
        public int RsiPeriod { get; set; }

        [Parameter("RSI Buy Level (crosses up)", Group = "Entry", DefaultValue = 35)]
        public double RsiBuyLevel { get; set; }

        [Parameter("RSI Sell Level (crosses down)", Group = "Entry", DefaultValue = 65)]
        public double RsiSellLevel { get; set; }

        [Parameter("Direction", Group = "Entry", DefaultValue = DirectionMode.Both)]
        public DirectionMode Direction { get; set; }

        // ------------------------------------------------------------- Lots
        [Parameter("Auto Lot", Group = "Lots", DefaultValue = true)]
        public bool UseAutoLot { get; set; }

        [Parameter("Auto: Lots per 1000 Balance", Group = "Lots", DefaultValue = 0.01, MinValue = 0.0)]
        public double LotsPer1000 { get; set; }

        [Parameter("Fixed First Lot", Group = "Lots", DefaultValue = 0.01, MinValue = 0.0)]
        public double FixedLots { get; set; }

        [Parameter("Lot Multiplier per Added Trade", Group = "Lots", DefaultValue = 1.4, MinValue = 1.0)]
        public double LotMultiplier { get; set; }

        [Parameter("Max Trades per Basket", Group = "Lots", DefaultValue = 7, MinValue = 1)]
        public int MaxTrades { get; set; }

        [Parameter("Max Basket Lots (0 = no cap)", Group = "Lots", DefaultValue = 0.0, MinValue = 0.0)]
        public double MaxBasketLots { get; set; }

        // ---------------------------------------------------------- Spacing
        [Parameter("ATR Period", Group = "Add-on Spacing", DefaultValue = 14, MinValue = 1)]
        public int AtrPeriod { get; set; }

        [Parameter("Gap = ATR x", Group = "Add-on Spacing", DefaultValue = 1.0, MinValue = 0.0)]
        public double AtrMultiplier { get; set; }

        [Parameter("Min Gap (price, 2.0 = $2)", Group = "Add-on Spacing", DefaultValue = 2.0, MinValue = 0.01)]
        public double MinStepPrice { get; set; }

        [Parameter("Each Next Gap Wider x", Group = "Add-on Spacing", DefaultValue = 1.15, MinValue = 1.0)]
        public double StepGrowth { get; set; }

        [Parameter("Adds Need Fresh RSI Signal", Group = "Add-on Spacing", DefaultValue = false)]
        public bool AddNeedsSignal { get; set; }

        // ------------------------------------------------------------- Exit
        [Parameter("Target Move (price, 1.0 = $1)", Group = "Basket Exit", DefaultValue = 1.0, MinValue = 0.01)]
        public double TargetMove { get; set; }

        [Parameter("Trail Profit After Target", Group = "Basket Exit", DefaultValue = true)]
        public bool UseTrailing { get; set; }

        [Parameter("Trail Giveback %", Group = "Basket Exit", DefaultValue = 30.0, MinValue = 0.0, MaxValue = 90.0)]
        public double TrailGivebackPct { get; set; }

        // ------------------------------------------------- Continuous trading
        [Parameter("Re-enter Right After a Win", Group = "Keep Trading", DefaultValue = true)]
        public bool ReEnterAfterWin { get; set; }

        [Parameter("Max Re-entries in a Row (0 = unlimited)", Group = "Keep Trading", DefaultValue = 0, MinValue = 0)]
        public int MaxChainWins { get; set; }

        [Parameter("Cooldown After Close (sec)", Group = "Keep Trading", DefaultValue = 5, MinValue = 0)]
        public int CooldownSec { get; set; }

        // ------------------------------------------------------------- Risk
        [Parameter("HARD STOP: Basket Loss % of Balance", Group = "Risk", DefaultValue = 20.0, MinValue = 0.0)]
        public double MaxBasketLossPct { get; set; }

        [Parameter("Daily Loss Limit % (0 = off)", Group = "Risk", DefaultValue = 30.0, MinValue = 0.0)]
        public double DailyLossPct { get; set; }

        [Parameter("Daily Profit Lock % (0 = off)", Group = "Risk", DefaultValue = 0.0, MinValue = 0.0)]
        public double DailyTargetPct { get; set; }

        [Parameter("Pause Rest of Day After Hard Stop", Group = "Risk", DefaultValue = true)]
        public bool PauseAfterStop { get; set; }

        [Parameter("Max Spread (price, 0.6 = 60c)", Group = "Risk", DefaultValue = 0.6, MinValue = 0.0)]
        public double MaxSpreadPrice { get; set; }

        [Parameter("New Baskets From (UTC hour)", Group = "Risk", DefaultValue = 1, MinValue = 0, MaxValue = 23)]
        public int StartHour { get; set; }

        [Parameter("New Baskets Until (UTC hour)", Group = "Risk", DefaultValue = 21, MinValue = 0, MaxValue = 23)]
        public int EndHour { get; set; }

        [Parameter("Flatten Before Weekend", Group = "Risk", DefaultValue = true)]
        public bool FridayFilter { get; set; }

        [Parameter("Friday: No New Baskets From (UTC)", Group = "Risk", DefaultValue = 18, MinValue = 0, MaxValue = 23)]
        public int FridayStopHour { get; set; }

        [Parameter("Friday: Close All At (UTC)", Group = "Risk", DefaultValue = 20, MinValue = 0, MaxValue = 23)]
        public int FridayCloseHour { get; set; }

        // ---------------------------------------------------------- General
        [Parameter("Label", Group = "General", DefaultValue = "GoldBasket")]
        public string BotLabel { get; set; }

        [Parameter("Show Info Panel", Group = "General", DefaultValue = true)]
        public bool ShowPanel { get; set; }

        // ========================================================== State
        private Bars _signalBars;
        private Bars _trendBars;
        private ExponentialMovingAverage _fastEma;
        private ExponentialMovingAverage _slowEma;
        private RelativeStrengthIndex _rsi;
        private AverageTrueRange _atr;

        private DateTime _lastBarTime = DateTime.MinValue;
        private DateTime _lastBasketClose = DateTime.MinValue;
        private DateTime _lastOpenTime = DateTime.MinValue;
        private double _peakProfit;
        private bool _trailArmed;

        private DateTime _day = DateTime.MinValue;
        private double _dayStartBalance;
        private bool _dayLocked;
        private string _lockReason = "";

        private int _lastBasketDir;      // +1 buy, -1 sell
        private bool _reEnterPending;    // last basket closed in profit
        private int _chainCount;         // instant re-entries in a row

        private class BasketInfo
        {
            public int Count;
            public int Dir;          // +1 buys, -1 sells, 0 empty
            public double Units;     // total volume in units
            public double Lots;      // total volume in lots
            public double Profit;    // NET profit (cTrader NetProfit: incl. swap + commission)
            public double Extreme;   // worst entry: lowest buy / highest sell
        }

        // ========================================================== Start
        protected override void OnStart()
        {
            _signalBars = MarketData.GetBars(SignalTimeFrame);
            _trendBars = MarketData.GetBars(TrendTimeFrame);

            _fastEma = Indicators.ExponentialMovingAverage(_trendBars.ClosePrices, FastEmaPeriod);
            _slowEma = Indicators.ExponentialMovingAverage(_trendBars.ClosePrices, SlowEmaPeriod);
            _rsi = Indicators.RelativeStrengthIndex(_signalBars.ClosePrices, RsiPeriod);
            _atr = Indicators.AverageTrueRange(_signalBars, AtrPeriod, MovingAverageType.Exponential);

            string sym = SymbolName.ToUpperInvariant();
            if (!sym.Contains("XAU") && !sym.Contains("GOLD"))
                Print("Warning: tuned for XAUUSD / GOLD. Current symbol: {0}", SymbolName);

            CheckNewDay();
            Print("GoldBasketScalper started on {0}. Hours are UTC.", SymbolName);
        }

        // ========================================================== Tick
        protected override void OnTick()
        {
            CheckNewDay();
            DateTime now = Server.Time;

            // evaluate the entry signal once per new signal-timeframe bar
            bool newBar = false;
            DateTime barTime = _signalBars.OpenTimes.LastValue;
            if (barTime != _lastBarTime)
            {
                _lastBarTime = barTime;
                newBar = true;
            }
            int signal = newBar ? GetSignal() : 0;

            BasketInfo b = ReadBasket();
            if (newBar) LogStatus(signal, b);
            double balance = Account.Balance;
            double equity = Account.Equity;

            // 1) Daily equity loss limit
            if (DailyLossPct > 0 && _dayStartBalance > 0 &&
                equity <= _dayStartBalance * (1.0 - DailyLossPct / 100.0))
            {
                if (b.Count > 0) CloseBasket("daily loss limit", false);
                LockDay("daily loss limit hit");
                UpdatePanel(b, 0);
                return;
            }

            // ===================== BASKET OPEN =====================
            if (b.Count > 0)
            {
                double target = BasketTarget(b.Units);

                // 2) Hard basket stop
                if (MaxBasketLossPct > 0 && b.Profit <= -balance * MaxBasketLossPct / 100.0)
                {
                    CloseBasket("HARD STOP at " + b.Profit.ToString("F2"), false);
                    if (PauseAfterStop) LockDay("hard stop hit");
                    return;
                }

                // 3) Friday flatten
                if (FridayFilter && now.DayOfWeek == DayOfWeek.Friday && now.Hour >= FridayCloseHour)
                {
                    CloseBasket("Friday close", false);
                    return;
                }

                // 4) Basket take-profit, optional trailing
                if (b.Profit >= target)
                {
                    if (!UseTrailing)
                    {
                        CloseBasket("target hit " + b.Profit.ToString("F2"), true);
                        return;
                    }
                    _trailArmed = true;
                }
                if (_trailArmed)
                {
                    if (b.Profit > _peakProfit) _peakProfit = b.Profit;
                    double give = Math.Min(Math.Max(TrailGivebackPct, 0.0), 90.0);
                    double floorProfit = _peakProfit * (1.0 - give / 100.0);
                    if (b.Profit <= floorProfit)
                    {
                        CloseBasket("trailed profit " + b.Profit.ToString("F2"), true);
                        return;
                    }
                    UpdatePanel(b, target);
                    return; // never add while locking in profit
                }

                // 5) Stack another trade if price moved against the basket
                if (b.Count < MaxTrades && b.Profit < 0 && SpreadOk() &&
                    (now - _lastOpenTime).TotalSeconds >= 2)
                {
                    double px = b.Dir > 0 ? Symbol.Ask : Symbol.Bid;
                    double dist = b.Dir > 0 ? b.Extreme - px : px - b.Extreme;
                    double need = StepForLevel(b.Count);
                    bool sigOk = !AddNeedsSignal || signal == b.Dir;

                    if (dist >= need && sigOk)
                    {
                        double units = UnitsForLevel(b.Count);
                        bool capOk = MaxBasketLots <= 0 ||
                                     b.Units + units <= Symbol.QuantityToVolumeInUnits(MaxBasketLots) + 1e-9;
                        if (capOk)
                            OpenTrade(b.Dir, units, "#" + (b.Count + 1));
                    }
                }
                UpdatePanel(b, target);
                return;
            }

            // ===================== NO BASKET =====================
            _trailArmed = false;
            _peakProfit = 0;

            if (DailyTargetPct > 0 && _dayStartBalance > 0 &&
                balance >= _dayStartBalance * (1.0 + DailyTargetPct / 100.0))
                LockDay("daily profit lock reached");

            UpdatePanel(b, 0);
            if (_dayLocked) return;

            // Keep trading: after a winning basket go again in the same
            // direction straight away while the trend still agrees.
            bool isChain = false;
            if (signal == 0 && ReEnterAfterWin && _reEnterPending &&
                (MaxChainWins <= 0 || _chainCount < MaxChainWins) &&
                DirAllowed(_lastBasketDir) && GetTrend() == _lastBasketDir)
            {
                signal = _lastBasketDir;
                isChain = true;
            }

            if (signal == 0) return;
            if (!InSession(now)) return;
            if (FridayFilter && now.DayOfWeek == DayOfWeek.Friday && now.Hour >= FridayStopHour) return;
            if ((now - _lastBasketClose).TotalSeconds < CooldownSec) return;
            if (!SpreadOk()) return;

            if (OpenTrade(signal, UnitsForLevel(0), isChain ? "#1R" : "#1"))
            {
                _reEnterPending = false;
                _chainCount = isChain ? _chainCount + 1 : 0;
            }
        }

        // ========================================================== Signal
        // +1 uptrend, -1 downtrend, 0 unclear
        // Writes one line to the Log on every new signal bar: what the bot sees and why it is (not) trading.
        private void LogStatus(int signal, BasketInfo b)
        {
            int tr = GetTrend();
            string trTxt = tr > 0 ? "UP (buys only)" : (tr < 0 ? "DOWN (sells only)" : "NONE (EMAs mixed, no trades)");
            double rsi1 = _rsi.Result.Last(1), rsi2 = _rsi.Result.Last(2);
            double spread = Symbol.Ask - Symbol.Bid;
            DateTime now = Server.Time;
            string why;
            if (b.Count > 0) why = string.Format("basket open: {0} trades, net {1:F2}", b.Count, b.Profit);
            else if (_dayLocked) why = "paused for today: " + _lockReason;
            else if (!InSession(now)) why = string.Format("outside trading hours (new baskets {0}:00-{1}:00 UTC)", StartHour, EndHour);
            else if (FridayFilter && now.DayOfWeek == DayOfWeek.Friday && now.Hour >= FridayStopHour) why = "Friday evening: no new baskets";
            else if (!SpreadOk()) why = string.Format("SPREAD {0:F2} is above Max Spread {1:F2}", spread, MaxSpreadPrice);
            else if (signal != 0) why = "SIGNAL " + (signal > 0 ? "BUY" : "SELL") + " - opening";
            else if (tr == 0) why = "no trend, waiting";
            else why = tr > 0 ? string.Format("waiting for RSI to dip below {0} and come back up", RsiBuyLevel)
                              : string.Format("waiting for RSI to rise above {0} and come back down", RsiSellLevel);
            Print("Status | {0} | trend {1} | RSI {2:F1} -> {3:F1} | spread {4:F2} (max {5:F2}) | {6}",
                  SymbolName, trTxt, rsi2, rsi1, spread, MaxSpreadPrice, why);
        }

        private int GetTrend()
        {
            if (_trendBars.Count < SlowEmaPeriod + 2) return 0;
            double fast = _fastEma.Result.Last(1);
            double slow = _slowEma.Result.Last(1);
            double close = _trendBars.ClosePrices.Last(1);
            if (double.IsNaN(fast) || double.IsNaN(slow) || close <= 0) return 0;
            if (fast > slow && close > slow) return 1;
            if (fast < slow && close < slow) return -1;
            return 0;
        }

        private int GetSignal()
        {
            double rsi1 = _rsi.Result.Last(1);
            double rsi2 = _rsi.Result.Last(2);
            if (double.IsNaN(rsi1) || double.IsNaN(rsi2)) return 0;

            int trend = GetTrend();

            // Buy the dip in an uptrend
            if (trend == 1 && DirAllowed(1) && rsi2 < RsiBuyLevel && rsi1 >= RsiBuyLevel)
                return 1;

            // Sell the rally in a downtrend
            if (trend == -1 && DirAllowed(-1) && rsi2 > RsiSellLevel && rsi1 <= RsiSellLevel)
                return -1;

            return 0;
        }

        private bool DirAllowed(int dir)
        {
            if (dir > 0) return Direction != DirectionMode.SellOnly;
            if (dir < 0) return Direction != DirectionMode.BuyOnly;
            return false;
        }

        // ========================================================== Basket
        private Position[] BasketPositions()
        {
            return Positions.FindAll(BotLabel, SymbolName);
        }

        private BasketInfo ReadBasket()
        {
            var b = new BasketInfo();
            foreach (var p in BasketPositions())
            {
                int dir = p.TradeType == TradeType.Buy ? 1 : -1;
                b.Count++;
                b.Units += p.VolumeInUnits;
                b.Lots += p.Quantity;
                b.Profit += p.NetProfit;
                b.Dir = dir;

                if (b.Extreme == 0) b.Extreme = p.EntryPrice;
                else if (dir > 0 && p.EntryPrice < b.Extreme) b.Extreme = p.EntryPrice;
                else if (dir < 0 && p.EntryPrice > b.Extreme) b.Extreme = p.EntryPrice;
            }
            return b;
        }

        // Net money target = TargetMove price move applied to all open volume
        private double BasketTarget(double units)
        {
            double t = 0;
            if (Symbol.TickSize > 0 && Symbol.TickValue > 0)
                t = TargetMove / Symbol.TickSize * Symbol.TickValue * units;
            return Math.Max(t, 0.01); // always strictly green
        }

        private void CloseBasket(string reason, bool win)
        {
            int closingDir = ReadBasket().Dir;

            for (int attempt = 0; attempt < 3; attempt++)
            {
                foreach (var p in BasketPositions())
                {
                    var r = ClosePosition(p);
                    if (!r.IsSuccessful)
                        Print("Close failed #{0}: {1}", p.Id, r.Error);
                }
                if (BasketPositions().Length == 0) break;
            }

            _trailArmed = false;
            _peakProfit = 0;
            _lastBasketClose = Server.Time;
            _lastBasketDir = closingDir;
            _reEnterPending = win;
            if (!win) _chainCount = 0;
            Print("Basket closed: {0}", reason);
        }

        private bool OpenTrade(int dir, double units, string tag)
        {
            var type = dir > 0 ? TradeType.Buy : TradeType.Sell;
            var r = ExecuteMarketOrder(type, SymbolName, units, BotLabel, (double?)null, (double?)null, BotLabel + " " + tag);
            if (!r.IsSuccessful)
            {
                Print("Open failed ({0}, {1} units): {2}", tag, units, r.Error);
                return false;
            }
            _lastOpenTime = Server.Time;
            return true;
        }

        // ========================================================== Sizing
        private double NormalizeUnits(double units)
        {
            units = Symbol.NormalizeVolumeInUnits(units, RoundingMode.ToNearest);
            return Math.Max(Symbol.VolumeInUnitsMin, Math.Min(Symbol.VolumeInUnitsMax, units));
        }

        private double BaseUnits()
        {
            double lots = UseAutoLot ? Account.Balance / 1000.0 * LotsPer1000 : FixedLots;
            return NormalizeUnits(Symbol.QuantityToVolumeInUnits(lots));
        }

        // level 0 = first trade, 1 = second trade, ...
        private double UnitsForLevel(int level)
        {
            return NormalizeUnits(BaseUnits() * Math.Pow(LotMultiplier, level));
        }

        // distance needed before opening the trade at this level (level >= 1)
        private double StepForLevel(int level)
        {
            double atr = _atr.Result.Last(1);
            if (double.IsNaN(atr)) atr = 0;
            double baseGap = Math.Max(atr * AtrMultiplier, MinStepPrice);
            return baseGap * Math.Pow(StepGrowth, Math.Max(level - 1, 0));
        }

        // ========================================================== Filters
        private bool SpreadOk()
        {
            double spread = Symbol.Ask - Symbol.Bid;
            return Symbol.Ask > 0 && Symbol.Bid > 0 && spread <= MaxSpreadPrice;
        }

        private bool InSession(DateTime t)
        {
            if (StartHour == EndHour) return true;
            if (StartHour < EndHour) return t.Hour >= StartHour && t.Hour < EndHour;
            return t.Hour >= StartHour || t.Hour < EndHour; // overnight window
        }

        private void CheckNewDay()
        {
            DateTime d = Server.Time.Date;
            if (d != _day)
            {
                _day = d;
                _dayStartBalance = Account.Balance;
                _dayLocked = false;
                _lockReason = "";
            }
        }

        private void LockDay(string why)
        {
            if (!_dayLocked) Print("No new baskets for the rest of today: {0}", why);
            _dayLocked = true;
            _lockReason = why;
        }

        // ========================================================== Panel
        private void UpdatePanel(BasketInfo b, double target)
        {
            if (!ShowPanel) return;
            if (RunningMode == RunningMode.SilentBacktesting || RunningMode == RunningMode.Optimization) return;

            string dirTxt = b.Dir > 0 ? "BUY" : (b.Dir < 0 ? "SELL" : "-");
            double stopAt = Account.Balance * MaxBasketLossPct / 100.0;
            string s = "GoldBasketScalper\n"
                     + string.Format("Trades: {0}/{1}   Dir: {2}   Lots: {3:F2}\n", b.Count, MaxTrades, dirTxt, b.Lots)
                     + string.Format("Basket net P/L: {0:F2}   Target: {1:F2}{2}\n", b.Profit, target, _trailArmed ? "  (trailing)" : "")
                     + string.Format("Hard stop at: -{0:F2}   Spread: {1:F2}\n", stopAt, Symbol.Ask - Symbol.Bid)
                     + string.Format("Wins re-entered in a row: {0}\n", _chainCount);
            if (_dayLocked) s += "PAUSED today: " + _lockReason + "\n";

            try
            {
                Chart.DrawStaticText("gbs_panel", s, VerticalAlignment.Top, HorizontalAlignment.Left, Color.White);
            }
            catch (Exception)
            {
                ShowPanel = false;   // no chart to draw on (for example a cloud instance): keep trading without the panel
            }
        }
    }
}
