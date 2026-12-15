// =====================================================================================
//  GoldLayerScalper  -  cTrader cBot for XAUUSD (needs a HEDGING account)
// -------------------------------------------------------------------------------------
//  HOW IT WORKS
//  * EVERY 1-minute candle it adds a layer in the direction of the candle that just closed
//    (bearish -> sell layer, bullish -> buy layer, reversal sizing when it flips).
//  * Inside a candle it adds more layers (up to 4 per candle, 10 s apart) when price has moved
//    0.3 x ATR(M1) since the last layer in the direction the candle is going.
//  * At the open of every 1-minute candle (while flat) it also arms two virtual layers:
//      BUY layer  = Ask + gap   (blue line)
//      SELL layer = Bid - gap   (red line)
//    gap = ATR(M1) x multiplier (never smaller than "Min gap").
//  * Both layers TRAIL price: the buy layer follows price down, the sell layer follows
//    price up, always staying one trailing distance away.
//  * Candle falls -> sell layer triggers -> a SELL opens and the next sell layer is set one
//    gap lower, so sells keep layering in while it keeps falling.
//  * Candle turns bullish -> the trailing buy layer triggers. Because sells are open, the
//    buy is sized BIGGER (net sell lots x reversal multiplier) so the overall position
//    flips long and the total profit grows as price climbs. Further buys layer in every gap.
//    (Mirror image for sells after a rally.)
//  * The whole group closes as soon as its total NET profit (after commission & swap)
//    turns green (target 0), or reaches the profit target if you set one.
//  * Compounding: the base lot grows with equity (e.g. +0.01 per $1,000) and the $ target
//    scales with it.
//
//  SAFETY LIMITS (keep these on - lot-increasing hedge grids can lose fast in a whipsaw)
//  * Max layers per cycle, max gross lots, basket stop (% of equity), break-even time exit,
//    emergency stop-loss per layer, spread & session filters, daily loss limit, and a
//    max-drawdown kill switch that stops the bot.
//
//  All times are UTC (Pakistan time = UTC + 5).
// =====================================================================================
using System;
using System.Linq;
using cAlgo.API;
using cAlgo.API.Indicators;
using cAlgo.API.Internals;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class GoldLayerScalper : Robot
    {
        // ------------------------------------------------------------------ General
        [Parameter("Label (unique per bot)", Group = "General", DefaultValue = "GoldLayer")]
        public string BotLabel { get; set; }

        // ------------------------------------------------------------------ Lots & compounding
        [Parameter("Base lot", Group = "Lots & compounding", DefaultValue = 0.01, MinValue = 0.01, Step = 0.01)]
        public double BaseLot { get; set; }

        [Parameter("Compound: equity per base lot ($, 0 = fixed lot)", Group = "Lots & compounding", DefaultValue = 1000, MinValue = 0)]
        public double EquityPerBaseLot { get; set; }

        [Parameter("Same-direction layer lot multiplier", Group = "Lots & compounding", DefaultValue = 1.0, MinValue = 1.0, MaxValue = 3.0, Step = 0.1)]
        public double LayerLotMultiplier { get; set; }

        [Parameter("Reversal lot (x net opposite lots)", Group = "Lots & compounding", DefaultValue = 2.0, MinValue = 1.0, MaxValue = 4.0, Step = 0.1)]
        public double ReversalMultiplier { get; set; }

        [Parameter("Max layers per cycle", Group = "Lots & compounding", DefaultValue = 20, MinValue = 1, MaxValue = 100)]
        public int MaxLayers { get; set; }

        [Parameter("Max gross lots (x base lot)", Group = "Lots & compounding", DefaultValue = 30, MinValue = 1)]
        public double MaxGrossMultiple { get; set; }

        // ------------------------------------------------------------------ Layering
        [Parameter("ATR period (M1)", Group = "Layering", DefaultValue = 14, MinValue = 2)]
        public int AtrPeriod { get; set; }

        [Parameter("Gap (x ATR M1)", Group = "Layering", DefaultValue = 0.5, MinValue = 0.05, Step = 0.05)]
        public double GapAtrMultiple { get; set; }

        [Parameter("Min gap (price, e.g. 0.50 = 50 cents)", Group = "Layering", DefaultValue = 0.50, MinValue = 0.01, Step = 0.05)]
        public double MinGap { get; set; }

        [Parameter("Trailing distance (x gap)", Group = "Layering", DefaultValue = 1.0, MinValue = 0.2, Step = 0.1)]
        public double TrailGapMultiple { get; set; }

        [Parameter("Layer on every 1-minute candle", Group = "Layering", DefaultValue = true)]
        public bool LayerEveryCandle { get; set; }

        [Parameter("Extra layers inside a candle", Group = "Layering", DefaultValue = true)]
        public bool IntraCandle { get; set; }

        [Parameter("Max layers per 1-minute candle", Group = "Layering", DefaultValue = 4, MinValue = 1, MaxValue = 20)]
        public int MaxPerCandle { get; set; }

        [Parameter("Seconds between layers in a candle", Group = "Layering", DefaultValue = 10, MinValue = 1)]
        public int IntraGapSec { get; set; }

        [Parameter("Extra layer after a move of (x ATR M1)", Group = "Layering", DefaultValue = 0.3, MinValue = 0.05, Step = 0.05)]
        public double IntraMoveAtr { get; set; }

        [Parameter("Draw layer lines", Group = "Layering", DefaultValue = true)]
        public bool DrawLevels { get; set; }

        // ------------------------------------------------------------------ Exits
        [Parameter("Profit target (net, 0 = close as soon as the total is green)", Group = "Exits", DefaultValue = 0.0, MinValue = 0)]
        public double TargetProfit { get; set; }

        [Parameter("Scale target with lot growth", Group = "Exits", DefaultValue = true)]
        public bool ScaleTargetWithLots { get; set; }

        [Parameter("Basket stop (% of equity, 0 = off)", Group = "Exits", DefaultValue = 5.0, MinValue = 0)]
        public double BasketStopPercent { get; set; }

        [Parameter("Close at break-even after N minutes (0 = off)", Group = "Exits", DefaultValue = 30, MinValue = 0)]
        public int BreakevenAfterMinutes { get; set; }

        [Parameter("Emergency SL per layer (price, 0 = off)", Group = "Exits", DefaultValue = 15.0, MinValue = 0)]
        public double EmergencyStopDistance { get; set; }

        // ------------------------------------------------------------------ Filters
        [Parameter("Max spread (price, e.g. 0.60)", Group = "Filters", DefaultValue = 0.60, MinValue = 0.01, Step = 0.05)]
        public double MaxSpread { get; set; }

        [Parameter("Use session filter", Group = "Filters", DefaultValue = true)]
        public bool UseSession { get; set; }

        [Parameter("Session start hour (UTC)", Group = "Filters", DefaultValue = 7, MinValue = 0, MaxValue = 23)]
        public int SessionStartUtc { get; set; }

        [Parameter("Session end hour (UTC)", Group = "Filters", DefaultValue = 20, MinValue = 0, MaxValue = 23)]
        public int SessionEndUtc { get; set; }

        [Parameter("No new cycles Friday after (UTC hour)", Group = "Filters", DefaultValue = 19, MinValue = 0, MaxValue = 23)]
        public int FridayCutoffUtc { get; set; }

        // ------------------------------------------------------------------ Account protection
        [Parameter("Daily loss limit (% , 0 = off)", Group = "Account protection", DefaultValue = 0.0, MinValue = 0)]
        public double DailyLossPercent { get; set; }

        [Parameter("Daily profit target (% , 0 = off)", Group = "Account protection", DefaultValue = 0.0, MinValue = 0)]
        public double DailyTargetPercent { get; set; }

        [Parameter("Stop bot at drawdown from peak (% , 0 = off)", Group = "Account protection", DefaultValue = 25.0, MinValue = 0)]
        public double MaxDrawdownPercent { get; set; }

        // ------------------------------------------------------------------ State
        private Bars _m1;
        private AverageTrueRange _atr;

        private bool _cycleActive;
        private bool _closing;
        private bool _haltedToday;
        private bool _capWarned;

        private double _nextBuy, _nextSell, _gap;
        private double _cycleBase, _cycleTarget, _cycleStartEquity;
        private double _peakEquity, _closedToday;

        private DateTime _cycleStart, _closeRequested, _lastDraw, _today;
        private string _status = "Starting";
        private string _lastError = "none";
        private string _loggedStatus = "";
        private bool _netting;
        private int _layersThisCandle;
        private double _lastLayerPrice;
        private DateTime _lastLayerTime;

        // print the status to the log when it changes (the log is visible on cTrader mobile / cloud)
        private void LogStatus()
        {
            if (_status == _loggedStatus) return;
            _loggedStatus = _status;
            Print("Status: {0} | spread {1:0.00} (max {2:0.00})", _status, Symbol.Spread, MaxSpread);
        }

        private const string BuyLine = "gls_buy";
        private const string SellLine = "gls_sell";
        private const string Panel = "gls_panel";

        // =================================================================== lifecycle
        protected override void OnStart()
        {
            if (Account.AccountType != AccountType.Hedged)
            {
                _netting = true;
                _status = "NOT TRADING: this account is " + Account.AccountType + ". This bot needs a HEDGING account.";
                Print(_status);
                Chart.DrawStaticText(Panel, "Gold Layer Scalper\n" + _status, VerticalAlignment.Top, HorizontalAlignment.Left, Color.OrangeRed);
                return;
            }

            var s = SymbolName.ToUpperInvariant();
            if (!s.Contains("XAU") && !s.Contains("GOLD"))
                Print("Warning: tuned for XAUUSD / GOLD, running on {0}", SymbolName);

            _m1 = MarketData.GetBars(TimeFrame.Minute);
            _atr = Indicators.AverageTrueRange(_m1, AtrPeriod, MovingAverageType.Exponential);
            _m1.BarOpened += OnM1BarOpened;

            _peakEquity = Account.Equity;
            _today = Server.Time.Date;
            RefreshClosedToday();

            // adopt layers left over from a previous run
            if (MyPositions().Length > 0)
            {
                StartCycle();
                Print("Adopted {0} open layer(s) from a previous run.", MyPositions().Length);
            }
        }

        protected override void OnStop()
        {
            RemoveLevelLines();
            if (RunningMode == RunningMode.RealTime || RunningMode == RunningMode.VisualBacktesting)
                Chart.RemoveObject(Panel);
        }

        // New 1-minute candle: if flat, (re)arm a fresh cycle at this candle's open
        private void OnM1BarOpened(BarOpenedEventArgs args)
        {
            if (_netting) { Print(_status); return; }
            CheckNewDay();
            RefreshClosedToday();
            _layersThisCandle = 0;

            if (_closing || _haltedToday)
                return;

            if (MyPositions().Length == 0)
            {
                if (CanStartCycle(out _status))
                    StartCycle();
                else
                {
                    _cycleActive = false;
                    RemoveLevelLines();
                    LogStatus();
                    return;
                }
            }

            // every new 1-minute candle: add a layer in the direction of the candle that just closed
            if (LayerEveryCandle && _cycleActive)
            {
                double o = _m1.OpenPrices.Last(1), c = _m1.ClosePrices.Last(1);
                if (c != o)
                {
                    var side = c > o ? TradeType.Buy : TradeType.Sell;
                    if (TryLayer(side, MyPositions()))
                    {
                        if (side == TradeType.Buy) _nextBuy = Symbol.Ask + _gap;
                        else _nextSell = Symbol.Bid - _gap;
                    }
                }
            }
            LogStatus();
        }

        protected override void OnTick()
        {
            if (_netting) return;
            CheckNewDay();
            var positions = MyPositions();
            double equity = Account.Equity;
            if (equity > _peakEquity) _peakEquity = equity;

            // --- waiting for a close-all to finish
            if (_closing)
            {
                if (positions.Length == 0)
                {
                    _closing = false;
                    _cycleActive = false;
                    RefreshClosedToday();
                    RemoveLevelLines();
                    _status = "Cycle closed - re-arming on next candle";
                }
                else if ((Server.Time - _closeRequested).TotalSeconds > 3)
                {
                    CloseAll(null); // retry anything still open
                }
                Draw(positions);
                return;
            }

            // --- kill switch: max drawdown from equity peak
            if (MaxDrawdownPercent > 0 && equity <= _peakEquity * (1.0 - MaxDrawdownPercent / 100.0))
            {
                Print("MAX DRAWDOWN hit: equity {0:F2} is {1}% below peak {2:F2}. Closing all and stopping.",
                      equity, MaxDrawdownPercent, _peakEquity);
                foreach (var p in positions) ClosePosition(p);
                Stop();
                return;
            }

            double openNet = positions.Sum(p => p.NetProfit);

            // --- daily loss limit: flatten and stay out until the next UTC day
            if (!_haltedToday && DailyLossHit(openNet))
                _haltedToday = true;

            if (_haltedToday)
            {
                _status = "Daily loss limit hit - paused until tomorrow (UTC)";
                if (positions.Length > 0) CloseAll("daily loss limit");
                _cycleActive = false;
                RemoveLevelLines();
                Draw(positions);
                return;
            }

            // --- adopt stray layers (e.g. after a restart)
            if (!_cycleActive && positions.Length > 0)
                StartCycle();

            if (!_cycleActive)
            {
                Draw(positions);
                return;
            }

            // --- basket exits
            if (positions.Length > 0)
            {
                if (_cycleTarget <= 0 ? openNet > 0 : openNet >= _cycleTarget)
                {
                    CloseAll(string.Format("TARGET +{0:F2} with {1} layers", openNet, positions.Length));
                    return;
                }
                if (BasketStopPercent > 0 && openNet <= -_cycleStartEquity * BasketStopPercent / 100.0)
                {
                    CloseAll(string.Format("BASKET STOP {0:F2}", openNet));
                    return;
                }
                if (BreakevenAfterMinutes > 0 && openNet >= 0 &&
                    (Server.Time - _cycleStart).TotalMinutes >= BreakevenAfterMinutes)
                {
                    CloseAll(string.Format("break-even time exit {0:F2}", openNet));
                    return;
                }
            }

            // --- trail the layers
            double ask = Symbol.Ask, bid = Symbol.Bid;
            double trail = _gap * TrailGapMultiple;
            if (_nextBuy > ask + trail) _nextBuy = ask + trail;   // buy layer follows price down
            if (_nextSell < bid - trail) _nextSell = bid - trail; // sell layer follows price up

            // --- triggers
            if (ask >= _nextBuy)
            {
                if (TryLayer(TradeType.Buy, positions))
                    _nextBuy = Symbol.Ask + _gap; // next buy layer one gap higher
            }
            else if (bid <= _nextSell)
            {
                if (TryLayer(TradeType.Sell, positions))
                    _nextSell = Symbol.Bid - _gap; // next sell layer one gap lower
            }
            else if (IntraCandle && _layersThisCandle > 0 && _layersThisCandle < MaxPerCandle &&
                     (Server.Time - _lastLayerTime).TotalSeconds >= IntraGapSec)
            {
                // the candle is moving clearly one way since the last layer: add another layer that way
                double o0 = _m1.OpenPrices.LastValue, a1 = _atr.Result.Last(1);
                int cdir = bid > o0 ? 1 : (bid < o0 ? -1 : 0);
                double px = cdir > 0 ? ask : bid;
                double moved = cdir > 0 ? px - _lastLayerPrice : _lastLayerPrice - px;
                if (cdir != 0 && !double.IsNaN(a1) && a1 > 0 && moved >= IntraMoveAtr * a1)
                {
                    var side = cdir > 0 ? TradeType.Buy : TradeType.Sell;
                    if (TryLayer(side, positions))
                    {
                        if (side == TradeType.Buy) _nextBuy = Symbol.Ask + _gap; else _nextSell = Symbol.Bid - _gap;
                    }
                }
            }

            Draw(MyPositions());
        }

        // =================================================================== cycle
        private void StartCycle()
        {
            double atr = _atr.Result.Last(1);
            if (double.IsNaN(atr) || atr <= 0) atr = MinGap / GapAtrMultiple;

            _gap = Math.Max(atr * GapAtrMultiple, MinGap);
            _cycleBase = CurrentBaseLot();
            _cycleTarget = TargetProfit * (ScaleTargetWithLots ? _cycleBase / BaseLot : 1.0);
            _cycleStartEquity = Account.Equity;
            _cycleStart = Server.Time;
            _nextBuy = Symbol.Ask + _gap;
            _nextSell = Symbol.Bid - _gap;
            _capWarned = false;
            _cycleActive = true;
            _status = string.Format("Armed - waiting for price to move {0:0.00} to {1:0.00} (buy) or {2:0.00} (sell)", _gap, _nextBuy, _nextSell);
        }

        // Returns true when the layer level should move on (opened, or blocked by a cap).
        // Returns false for a temporary block (spread) so the same level is retried.
        private bool TryLayer(TradeType side, Position[] positions)
        {
            if (Symbol.Spread > MaxSpread)
            {
                _status = string.Format("Spread {0:0.00} above max {1:0.00} - layer waiting", Symbol.Spread, MaxSpread);
                return false;
            }
            if (positions.Length >= MaxLayers)
            {
                WarnCap("Max layers reached - waiting for target / basket stop");
                return true;
            }

            double buyLots = positions.Where(p => p.TradeType == TradeType.Buy).Sum(p => p.Quantity);
            double sellLots = positions.Where(p => p.TradeType == TradeType.Sell).Sum(p => p.Quantity);
            double same = side == TradeType.Buy ? buyLots : sellLots;
            double opp = side == TradeType.Buy ? sellLots : buyLots;
            int sameCount = positions.Count(p => p.TradeType == side);

            // Reversal: other side is bigger -> size up to flip the net position our way.
            // Continuation: layer in with base lot (x multiplier per existing same-side layer).
            double lots = opp > same
                ? Math.Max((opp - same) * ReversalMultiplier, _cycleBase)
                : _cycleBase * Math.Pow(LayerLotMultiplier, sameCount);

            double units = Symbol.NormalizeVolumeInUnits(Symbol.QuantityToVolumeInUnits(lots), RoundingMode.Down);
            units = Math.Max(units, Symbol.VolumeInUnitsMin);
            units = Math.Min(units, Symbol.VolumeInUnitsMax);
            double newLots = Symbol.VolumeInUnitsToQuantity(units);

            if (buyLots + sellLots + newLots > _cycleBase * MaxGrossMultiple + 1e-9)
            {
                WarnCap("Max gross lots reached - waiting for target / basket stop");
                return true;
            }

            double? slPips = EmergencyStopDistance > 0 ? EmergencyStopDistance / Symbol.PipSize : (double?)null;
            if (positions.Length == 0) _cycleStart = Server.Time;

            var result = ExecuteMarketOrder(side, SymbolName, units, BotLabel, slPips, null,
                                            "L" + (positions.Length + 1));
            if (result.IsSuccessful)
            {
                _lastError = "none";
                _layersThisCandle++;
                _lastLayerPrice = side == TradeType.Buy ? Symbol.Ask : Symbol.Bid;
                _lastLayerTime = Server.Time;
                _status = string.Format("In cycle - {0} layer(s)", positions.Length + 1);
                Print("Layer {0}: {1} {2} lots @ {3}", positions.Length + 1, side, newLots, result.Position.EntryPrice);
            }
            else
            {
                _lastError = string.Format("{0:HH:mm} {1} {2} lots REFUSED: {3}", Server.Time, side, newLots, result.Error);
                Print(_lastError);
            }
            return true;
        }

        private void WarnCap(string msg)
        {
            _status = msg;
            if (!_capWarned) Print(msg);
            _capWarned = true;
        }

        private void CloseAll(string reason)
        {
            if (reason != null) Print("Closing all layers: {0}", reason);
            _closing = true;
            _closeRequested = Server.Time;
            _status = "Closing...";
            foreach (var p in MyPositions())
                ClosePositionAsync(p);
        }

        // =================================================================== helpers
        private Position[] MyPositions()
        {
            return Positions.FindAll(BotLabel, SymbolName);
        }

        private double CurrentBaseLot()
        {
            if (EquityPerBaseLot <= 0) return BaseLot;
            return BaseLot * Math.Max(1.0, Math.Floor(Account.Equity / EquityPerBaseLot));
        }

        private void CheckNewDay()
        {
            if (Server.Time.Date == _today) return;
            _today = Server.Time.Date;
            _haltedToday = false;
            _closedToday = 0;
        }

        private void RefreshClosedToday()
        {
            var start = Server.Time.Date;
            _closedToday = History
                .Where(h => h.Label == BotLabel && h.SymbolName == SymbolName && h.ClosingTime >= start)
                .Sum(h => h.NetProfit);
        }

        private bool DailyLossHit(double openNet)
        {
            if (DailyLossPercent <= 0) return false;
            double dayStartBalance = Account.Balance - _closedToday;
            if (dayStartBalance <= 0) return false;
            return _closedToday + openNet <= -dayStartBalance * DailyLossPercent / 100.0;
        }

        private bool CanStartCycle(out string reason)
        {
            if (_haltedToday)
            {
                reason = "Daily loss limit hit - paused until tomorrow (UTC)";
                return false;
            }
            double dayStartBalance = Account.Balance - _closedToday;
            if (DailyTargetPercent > 0 && dayStartBalance > 0 &&
                _closedToday >= dayStartBalance * DailyTargetPercent / 100.0)
            {
                reason = "Daily target reached";
                return false;
            }
            if (!InSession())
            {
                reason = string.Format("NOT TRADING: outside the session ({0:00}:00-{1:00}:00 UTC = {2:00}:00-{3:00}:00 Pakistan, weekdays)",
                    SessionStartUtc, SessionEndUtc, (SessionStartUtc + 5) % 24, (SessionEndUtc + 5) % 24);
                return false;
            }
            if (Symbol.Spread > MaxSpread)
            {
                reason = string.Format("NOT TRADING: spread {0:0.00} is above Max spread {1:0.00} (raise 'Max spread' in the settings)", Symbol.Spread, MaxSpread);
                return false;
            }
            double atr = _atr.Result.Last(1);
            if (double.IsNaN(atr) || atr <= 0)
            {
                reason = "Waiting for ATR";
                return false;
            }
            reason = "Armed - waiting for a layer to trigger";
            return true;
        }

        private bool InSession()
        {
            var t = Server.Time;
            if (t.DayOfWeek == DayOfWeek.Saturday || t.DayOfWeek == DayOfWeek.Sunday) return false;
            if (t.DayOfWeek == DayOfWeek.Friday && t.Hour >= FridayCutoffUtc) return false;
            if (!UseSession || SessionStartUtc == SessionEndUtc) return true;
            if (SessionStartUtc < SessionEndUtc)
                return t.Hour >= SessionStartUtc && t.Hour < SessionEndUtc;
            return t.Hour >= SessionStartUtc || t.Hour < SessionEndUtc; // overnight window
        }

        // =================================================================== chart
        private void RemoveLevelLines()
        {
            if (RunningMode != RunningMode.RealTime && RunningMode != RunningMode.VisualBacktesting) return;
            Chart.RemoveObject(BuyLine);
            Chart.RemoveObject(SellLine);
        }

        private void Draw(Position[] positions)
        {
            if (RunningMode != RunningMode.RealTime && RunningMode != RunningMode.VisualBacktesting) return;
            if ((Server.Time - _lastDraw).TotalMilliseconds < 500) return;
            _lastDraw = Server.Time;

            if (DrawLevels && _cycleActive && !_closing)
            {
                Chart.DrawHorizontalLine(BuyLine, _nextBuy, Color.DodgerBlue, 1, LineStyle.Dots);
                Chart.DrawHorizontalLine(SellLine, _nextSell, Color.OrangeRed, 1, LineStyle.Dots);
            }
            else
            {
                RemoveLevelLines();
            }

            double buyLots = positions.Where(p => p.TradeType == TradeType.Buy).Sum(p => p.Quantity);
            double sellLots = positions.Where(p => p.TradeType == TradeType.Sell).Sum(p => p.Quantity);
            double net = positions.Sum(p => p.NetProfit);
            double ddPct = _peakEquity > 0 ? (_peakEquity - Account.Equity) / _peakEquity * 100.0 : 0;
            double stopAmt = BasketStopPercent > 0 ? _cycleStartEquity * BasketStopPercent / 100.0 : 0;

            string text =
                "Gold Layer Scalper  |  " + SymbolName + "\n" +
                "Status: " + _status + "\n" +
                string.Format("Layers: {0}   Buy {1:0.00} / Sell {2:0.00} lots   Net {3:+0.00;-0.00;0.00}\n",
                              positions.Length, buyLots, sellLots, buyLots - sellLots) +
                string.Format("Cycle P/L: {0:+0.00;-0.00;0.00}   Target: {1:0.00}   Basket stop: -{2:0.00}\n",
                              net, _cycleTarget, stopAmt) +
                string.Format("Gap: {0:0.00}   Next BUY {1}   Next SELL {2}\n",
                              _gap, _cycleActive ? _nextBuy.ToString("0.00") : "-",
                              _cycleActive ? _nextSell.ToString("0.00") : "-") +
                string.Format("Base lot: {0:0.00}   Closed today: {1:+0.00;-0.00;0.00}   Equity: {2:0.00}   DD: {3:0.0}%\n",
                              _cycleBase > 0 ? _cycleBase : CurrentBaseLot(), _closedToday, Account.Equity, ddPct) +
                string.Format("Spread now: {0:0.00} (max {1:0.00})   Last order error: {2}", Symbol.Spread, MaxSpread, _lastError);

            Chart.DrawStaticText(Panel, text, VerticalAlignment.Top, HorizontalAlignment.Left, Color.DarkGray);
        }
    }
}
