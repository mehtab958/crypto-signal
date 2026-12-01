// =============================================================================
//  TeamDesk - the trading company's FINAL all-in-one cTrader cBot (demo first)
//
//  One file, nothing else to run. It contains:
//    * the strategies that survived the research desk's gauntlet (sealed holdout,
//      2x costs, stress windows) on 2016-2026 BTC history:
//        - btc-h4-breakout-regime        (v1)  BTCUSD H4
//        - btc-donchian-breakout         (v2)  BTCUSD H4
//        - btc-liquidity-drain-breakdown (v2)  BTCUSD H4
//    * four gold ideas that have NOT been tested yet (no gold history was
//      available). They are OFF unless you switch on "Enable UNTESTED gold".
//    * the kill switch, in code: max daily loss, max drawdown from peak (stays
//      halted until a human resets it), max position size, max exposure,
//      max open positions, max trades per day, demo-only. Checked before
//      EVERY order. No message, file or setting inside a strategy can raise them.
//
//  Rules, indicators, entries and exits are the same as the Python backtests in
//  trading-bots/desk (signal on a closed bar, market order at the next bar's
//  open, ATR stop, R-multiple target, stop to breakeven at +1R, time exit).
//
//  Files it writes (Documents\TradingCompany\desk\, or the folder you set):
//    status.json, desk_log.csv, desk_state.txt, bars\ (price history export)
//    KILL            create it to close everything and stop the bot
//    RESET_DRAWDOWN  create it to resume after a drawdown halt
// =============================================================================
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using cAlgo.API;
using cAlgo.API.Internals;
using File = System.IO.File;

namespace cAlgo.Robots
{
    [Robot(AccessRights = AccessRights.None, TimeZone = TimeZones.UTC)]   // None = can run on cTrader Cloud (phone)
    public class TeamDesk : Robot
    {
        // ---------------------------------------------------------------- strategies
        [Parameter("btc-h4-breakout-regime", DefaultValue = true, Group = "Strategies (survivors)")]
        public bool UseBtcRegime { get; set; }

        [Parameter("btc-donchian-breakout", DefaultValue = true, Group = "Strategies (survivors)")]
        public bool UseBtcDonchian { get; set; }

        [Parameter("btc-liquidity-drain-breakdown", DefaultValue = true, Group = "Strategies (survivors)")]
        public bool UseBtcDrain { get; set; }

        [Parameter("Enable UNTESTED gold strategies", DefaultValue = false, Group = "Strategies (untested)")]
        public bool UseUntestedGold { get; set; }

        [Parameter("Risk per trade BTC (%)", DefaultValue = 0.25, MinValue = 0.05, MaxValue = 0.5, Group = "Strategies (survivors)")]
        public double BtcRiskPercent { get; set; }

        [Parameter("Risk per trade gold (%)", DefaultValue = 0.5, MinValue = 0.05, MaxValue = 1.0, Group = "Strategies (untested)")]
        public double GoldRiskPercent { get; set; }

        // ---------------------------------------------------------------- connection
        [Parameter("Symbol map (name=broker name)", DefaultValue = "XAUUSD=XAUUSD,BTCUSD=BTCUSD", Group = "Connection")]
        public string SymbolMap { get; set; }

        [Parameter("Write files (PC only; Cloud can't)", DefaultValue = false, Group = "Connection")]
        public bool UseFiles { get; set; }

        [Parameter("Data folder (blank = Documents\\TradingCompany\\desk)", DefaultValue = "", Group = "Connection")]
        public string DataFolder { get; set; }

        [Parameter("Label", DefaultValue = "TeamDesk", Group = "Connection")]
        public string BotLabel { get; set; }

        // ---------------------------------------------------------------- kill switch
        [Parameter("Allow LIVE account", DefaultValue = false, Group = "Kill switch")]
        public bool AllowLiveAccount { get; set; }

        [Parameter("Max daily loss (%)", DefaultValue = 2.0, MinValue = 0.5, MaxValue = 10.0, Group = "Kill switch")]
        public double MaxDailyLossPercent { get; set; }

        [Parameter("Max drawdown from peak (%)", DefaultValue = 8.0, MinValue = 1.0, MaxValue = 30.0, Group = "Kill switch")]
        public double MaxDrawdownPercent { get; set; }

        [Parameter("Max position notional (x equity)", DefaultValue = 2.0, MinValue = 0.1, MaxValue = 20.0, Group = "Kill switch")]
        public double MaxPositionNotionalX { get; set; }

        [Parameter("Max total notional (x equity)", DefaultValue = 3.0, MinValue = 0.1, MaxValue = 30.0, Group = "Kill switch")]
        public double MaxTotalNotionalX { get; set; }

        [Parameter("Max open positions", DefaultValue = 2, MinValue = 1, MaxValue = 10, Group = "Kill switch")]
        public int MaxOpenPositions { get; set; }

        [Parameter("Max trades per day", DefaultValue = 6, MinValue = 1, MaxValue = 50, Group = "Kill switch")]
        public int MaxTradesPerDay { get; set; }

        [Parameter("Max lots per trade", DefaultValue = 1.0, MinValue = 0.01, Group = "Kill switch")]
        public double MaxLotsPerTrade { get; set; }

        [Parameter("Max spread (% of stop)", DefaultValue = 20, MinValue = 1, MaxValue = 100, Group = "Kill switch")]
        public double MaxSpreadPercentOfStop { get; set; }

        [Parameter("Max price drift (% of stop)", DefaultValue = 25, MinValue = 1, MaxValue = 100, Group = "Kill switch")]
        public double MaxDriftPercentOfStop { get; set; }

        // ---------------------------------------------------------------- management / data
        [Parameter("Move SL to breakeven at R (0 = off)", DefaultValue = 1.0, MinValue = 0, Group = "Management")]
        public double BreakevenAtR { get; set; }

        [Parameter("Write live dashboard (dashboard.html)", DefaultValue = true, Group = "Data export")]
        public bool ShowDashboard { get; set; }

        [Parameter("Export price history for research", DefaultValue = true, Group = "Data export")]
        public bool ExportBars { get; set; }

        [Parameter("Export bar count", DefaultValue = 20000, MinValue = 100, MaxValue = 100000, Group = "Data export")]
        public int ExportBarCount { get; set; }

        // Hard ceilings: even the parameters above can't go past these.
        private const double HardMaxRiskBtc = 0.5, HardMaxRiskGold = 1.0;

        // ---------------------------------------------------------------- strategy definitions
        public class Strat
        {
            public string Name, Market;            // Market = logical symbol (XAUUSD / BTCUSD)
            public TimeFrame Tf; public int TfMinutes; public string TfName;
            public bool Tested;
            public Func<Ind, int, bool> Long, Short, ExitLong, ExitShort;
            public double StopMult; public double Rr;   // Rr <= 0 = no target
            public int MaxHoldBars;
            public int HourFrom, HourTo;           // allowed UTC hours of the signal bar's CLOSE
            public bool WeekdaysOnly;
            public double MinStop, MaxStop;        // allowed stop distance in price
            public bool Enabled;
            public DateTime LastProcessed;
        }

        private List<Strat> _strats;

        public static List<Strat> Definitions()
        {
            var s = new List<Strat>();
            // ---- BTCUSD H4, survivors ------------------------------------------------
            s.Add(new Strat
            {
                Name = "btc-h4-breakout-regime", Market = "BTCUSD", Tf = TimeFrame.Hour4, TfMinutes = 240, TfName = "H4", Tested = true,
                Long = (x, i) => x.C(i) > x.DonHigh(20, i - 1) && x.C(i) > x.Ema(100, i) && x.Adx(14, i) > 20 && x.VolRatio(50, i) > 1.0 && x.Weekday(i) != 5,
                Short = (x, i) => x.C(i) < x.DonLow(20, i - 1) && x.C(i) < x.Ema(100, i) && x.Adx(14, i) > 20 && x.VolRatio(50, i) > 1.0 && x.Weekday(i) != 5,
                ExitLong = (x, i) => x.C(i) < x.DonLow(10, i - 1),
                ExitShort = (x, i) => x.C(i) > x.DonHigh(10, i - 1),
                StopMult = 2.5, Rr = 3.0, MaxHoldBars = 30, HourFrom = 0, HourTo = 24, WeekdaysOnly = false, MinStop = 150, MaxStop = 6000,
            });
            s.Add(new Strat
            {
                Name = "btc-donchian-breakout", Market = "BTCUSD", Tf = TimeFrame.Hour4, TfMinutes = 240, TfName = "H4", Tested = true,
                Long = (x, i) => x.C(i) > x.DonHigh(20, i - 1) && x.C(i) > x.Ema(100, i) && x.Atr(14, i) > x.Atr(14, i - 5) && x.Weekday(i) != 5,
                Short = (x, i) => x.C(i) < x.DonLow(20, i - 1) && x.C(i) < x.Ema(100, i) && x.Atr(14, i) > x.Atr(14, i - 5) && x.Weekday(i) != 5,
                StopMult = 2.0, Rr = 2.5, MaxHoldBars = 30, HourFrom = 0, HourTo = 24, WeekdaysOnly = false, MinStop = 150, MaxStop = 6000,
            });
            s.Add(new Strat
            {
                Name = "btc-liquidity-drain-breakdown", Market = "BTCUSD", Tf = TimeFrame.Hour4, TfMinutes = 240, TfName = "H4", Tested = true,
                Long = (x, i) => x.C(i) > x.DonHigh(20, i - 1) && x.Ema(50, i) > x.Ema(200, i) && x.VolRatio(20, i) > 1.1 && x.Weekday(i) != 4,
                Short = (x, i) => x.C(i) < x.DonLow(20, i - 1) && x.C(i) < x.Ema(100, i) && x.Ema(50, i) < x.Ema(200, i) && x.VolRatio(20, i) > 1.1 && x.Weekday(i) != 4,
                StopMult = 2.0, Rr = 2.5, MaxHoldBars = 30, HourFrom = 0, HourTo = 24, WeekdaysOnly = false, MinStop = 150, MaxStop = 6000,
            });
            // ---- XAUUSD, UNTESTED (off unless "Enable UNTESTED gold strategies") -------
            s.Add(new Strat
            {
                Name = "xau-trend-pullback", Market = "XAUUSD", Tf = TimeFrame.Hour, TfMinutes = 60, TfName = "H1", Tested = false,
                Long = (x, i) => x.Ema(50, i) > x.Ema(200, i) && x.L(i) <= x.Ema(20, i) && x.C(i) > x.Ema(20, i) && x.Rsi(14, i) > 40 && x.Rsi(14, i) < 65,
                Short = (x, i) => x.Ema(50, i) < x.Ema(200, i) && x.H(i) >= x.Ema(20, i) && x.C(i) < x.Ema(20, i) && x.Rsi(14, i) < 60 && x.Rsi(14, i) > 35,
                StopMult = 1.5, Rr = 2.0, MaxHoldBars = 24, HourFrom = 7, HourTo = 20, WeekdaysOnly = true, MinStop = 3, MaxStop = 40,
            });
            s.Add(new Strat
            {
                Name = "xau-us-session-trend-pullback", Market = "XAUUSD", Tf = TimeFrame.Hour, TfMinutes = 60, TfName = "H1", Tested = false,
                Long = (x, i) => x.Ema(50, i) > x.Ema(200, i) && x.C(i) > x.Ema(200, i) && x.L(i) <= x.Ema(20, i) && x.C(i) > x.Ema(20, i)
                                 && x.Rsi(14, i) > 40 && x.Rsi(14, i) < 65 && x.Adx(14, i) > 20 && x.Hour(i) >= 12 && x.Hour(i) <= 17,
                Short = (x, i) => x.Ema(50, i) < x.Ema(200, i) && x.C(i) < x.Ema(200, i) && x.H(i) >= x.Ema(20, i) && x.C(i) < x.Ema(20, i)
                                 && x.Rsi(14, i) < 60 && x.Rsi(14, i) > 35 && x.Adx(14, i) > 20 && x.Hour(i) >= 12 && x.Hour(i) <= 17,
                ExitLong = (x, i) => x.C(i - 1) >= x.Ema(50, i - 1) && x.C(i) < x.Ema(50, i),
                ExitShort = (x, i) => x.C(i - 1) <= x.Ema(50, i - 1) && x.C(i) > x.Ema(50, i),
                StopMult = 2.0, Rr = 2.0, MaxHoldBars = 24, HourFrom = 12, HourTo = 19, WeekdaysOnly = true, MinStop = 3, MaxStop = 40,
            });
            s.Add(new Strat
            {
                Name = "xau-asia-drift-long", Market = "XAUUSD", Tf = TimeFrame.Hour, TfMinutes = 60, TfName = "H1", Tested = false,
                Long = (x, i) => x.Hour(i) == 0 && x.Weekday(i) <= 4 && x.VolRatio(50, i) < 1.5 && x.C(i) > x.DonLow(24, i),
                ExitLong = (x, i) => x.Hour(i) >= 7,
                StopMult = 1.5, Rr = 0, MaxHoldBars = 8, HourFrom = 0, HourTo = 24, WeekdaysOnly = true, MinStop = 3, MaxStop = 40,
            });
            s.Add(new Strat
            {
                Name = "xau-hawkish-trend", Market = "XAUUSD", Tf = TimeFrame.Hour4, TfMinutes = 240, TfName = "H4", Tested = false,
                Long = (x, i) => x.C(i) > x.DonHigh(30, i - 1) && x.Ema(50, i) > x.Ema(200, i) && x.Adx(14, i) > 20,
                Short = (x, i) => x.C(i) < x.DonLow(30, i - 1) && x.Ema(50, i) < x.Ema(200, i) && x.Adx(14, i) > 20,
                ExitLong = (x, i) => x.C(i - 1) >= x.Ema(50, i - 1) && x.C(i) < x.Ema(50, i),
                ExitShort = (x, i) => x.C(i - 1) <= x.Ema(50, i - 1) && x.C(i) > x.Ema(50, i),
                StopMult = 2.5, Rr = 0, MaxHoldBars = 60, HourFrom = 0, HourTo = 24, WeekdaysOnly = true, MinStop = 3, MaxStop = 40,
            });
            return s;
        }

        // ---------------------------------------------------------------- state
        private readonly Dictionary<string, string> _symbolMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private string _root, _barsDir, _statePath, _logPath, _statusPath, _killPath, _resetPath;
        private DateTime _day;
        private double _dayStartEquity, _peakEquity;
        private int _tradesToday;
        private string _halt = "";
        private bool _killed;
        private readonly HashSet<string> _historyLoaded = new HashSet<string>();
        private readonly Dictionary<string, DateTime> _lastExported = new Dictionary<string, DateTime>();
        // dashboard counters (since the bot started)
        private int _barsChecked, _setups, _opened;
        private double _startBalance;
        private readonly Dictionary<string, int> _refused = new Dictionary<string, int>();
        private readonly Dictionary<string, string> _lastAction = new Dictionary<string, string>();
        private readonly List<string[]> _recent = new List<string[]>();
        private DateTime _lastDashboard = DateTime.MinValue;

        // ---------------------------------------------------------------- lifecycle
        protected override void OnStart()
        {
            if (Account.IsLive && !AllowLiveAccount)
            {
                Print("REFUSING TO RUN: this is a LIVE account and 'Allow LIVE account' is off. Use a demo account.");
                Stop();
                return;
            }
            if (UseFiles)
            {
                _root = string.IsNullOrWhiteSpace(DataFolder)
                    ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "TradingCompany", "desk")
                    : DataFolder.Trim();
                _barsDir = Path.Combine(_root, "bars");
                Directory.CreateDirectory(_barsDir);
                _statePath = Path.Combine(_root, "desk_state.txt");
                _logPath = Path.Combine(_root, "desk_log.csv");
                _statusPath = Path.Combine(_root, "status.json");
                _killPath = Path.Combine(_root, "KILL");
                _resetPath = Path.Combine(_root, "RESET_DRAWDOWN");
                if (File.Exists(_killPath))
                {
                    Print("KILL file present in {0}. Delete it before starting the bot.", _root);
                    Stop();
                    return;
                }
            }
            else
            {
                _root = "(no files: Cloud mode, limits kept in memory; stop the bot in the app to kill it)";
            }
            foreach (var pair in SymbolMap.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = pair.Split('=');
                if (kv.Length == 2) _symbolMap[kv[0].Trim()] = kv[1].Trim();
            }
            _strats = Definitions();
            foreach (var st in _strats)
                st.Enabled = st.Name == "btc-h4-breakout-regime" ? UseBtcRegime
                           : st.Name == "btc-donchian-breakout" ? UseBtcDonchian
                           : st.Name == "btc-liquidity-drain-breakdown" ? UseBtcDrain
                           : UseUntestedGold;
            foreach (var st in _strats.Where(x => x.Enabled))
            {
                var bars = GetSeries(st);
                if (bars == null) { Print("{0}: broker has no symbol for {1}; fix 'Symbol map'. Strategy off.", st.Name, st.Market); st.Enabled = false; continue; }
                st.LastProcessed = bars.Count >= 2 ? bars.OpenTimes[bars.Count - 2] : DateTime.MinValue; // don't trade old bars on start
                if (!st.Tested) Print("WARNING: {0} is UNTESTED. It has not passed the research gauntlet.", st.Name);
            }
            LoadState();
            Positions.Closed += OnPositionClosed;
            Print("TeamDesk started on {0} account {1}. Strategies on: {2}. Files: {3}", Account.IsLive ? "LIVE" : "DEMO", Account.Number,
                string.Join(", ", _strats.Where(x => x.Enabled).Select(x => x.Name)), _root);
            Log("-", "-", "start", "ok", Account.IsLive ? "live" : "demo");
            Timer.Start(TimeSpan.FromSeconds(2));
            OnTimer();
        }

        protected override void OnStop()
        {
            WriteStatus();
            Log("-", "-", "stop", "ok", _killed ? "kill switch" : "stopped");
        }

        protected override void OnTimer()
        {
            try
            {
                if (UseFiles && File.Exists(_killPath)) { KillSwitch(); return; }
                RollDay();
                CheckDailyLoss();
                CheckDrawdown();
                ManageOpenTrades();
                foreach (var st in _strats.Where(x => x.Enabled)) ProcessStrategy(st);
                if (ExportBars && UseFiles) ExportAllBars();
                WriteStatus();
                if (ShowDashboard && UseFiles && (Server.Time - _lastDashboard).TotalSeconds >= 10) { WriteDashboard(); _lastDashboard = Server.Time; }
            }
            catch (Exception ex)
            {
                Print("TeamDesk error: {0}", ex.Message);
                Log("-", "-", "error", "error", ex.Message);
            }
        }

        private void OnPositionClosed(PositionClosedEventArgs args)
        {
            if (args.Position.Label != BotLabel) return;
            Log(StratOf(args.Position), args.Position.SymbolName, "closed", args.Reason.ToString(),
                string.Format(CultureInfo.InvariantCulture, "net {0:F2}", args.Position.NetProfit));
        }

        // ---------------------------------------------------------------- the strategies
        private Bars GetSeries(Strat st)
        {
            string broker;
            if (!_symbolMap.TryGetValue(st.Market, out broker)) return null;
            if (Symbols.GetSymbol(broker) == null) return null;
            return MarketData.GetBars(st.Tf, broker);
        }

        private void ProcessStrategy(Strat st)
        {
            var bars = GetSeries(st);
            if (bars == null || bars.Count < 3) return;
            var closedOpen = bars.OpenTimes[bars.Count - 2];      // last CLOSED bar
            if (closedOpen <= st.LastProcessed) return;
            st.LastProcessed = closedOpen;
            if (!_historyLoaded.Contains(st.Market + st.TfName))
            {
                while (bars.Count < 1500 && bars.LoadMoreHistory() > 0) { }
                _historyLoaded.Add(st.Market + st.TfName);
            }
            var x = new Ind(bars);
            int i = x.N - 1;
            _barsChecked++;
            _lastAction[st.Name] = "checked " + closedOpen.ToString("dd MMM HH:mm", CultureInfo.InvariantCulture);
            if (i < 450) { Print("{0}: only {1} bars of history, need 450", st.Name, i + 1); return; }
            var symbol = Symbols.GetSymbol(_symbolMap[st.Market]);

            // exits for this strategy's open trade
            foreach (var p in Positions.Where(p => p.Label == BotLabel && StratOf(p) == st.Name).ToList())
            {
                bool buy = p.TradeType == TradeType.Buy;
                var rule = buy ? st.ExitLong : st.ExitShort;
                if (rule != null && rule(x, i))
                {
                    ClosePosition(p);
                    Log(st.Name, p.SymbolName, "exit rule", "ok", "closed at bar close " + closedOpen.ToString("u"));
                }
            }
            if (Positions.Any(p => p.Label == BotLabel && StratOf(p) == st.Name)) return;

            // session: the signal bar's close time, like the backtest
            var barClose = closedOpen.AddMinutes(st.TfMinutes);
            int wd = ((int)barClose.DayOfWeek + 6) % 7;
            if (st.WeekdaysOnly && wd > 4) return;
            if (barClose.Hour < st.HourFrom || barClose.Hour >= st.HourTo) return;

            string side = null;
            if (st.Long != null && st.Long(x, i)) side = "buy";
            else if (st.Short != null && st.Short(x, i)) side = "sell";
            if (side == null) return;
            _setups++;
            _lastAction[st.Name] = side + " setup";

            double atr = x.Atr(14, i);
            double dist = atr * st.StopMult;
            if (double.IsNaN(dist) || dist < st.MinStop || dist > st.MaxStop)
            {
                Log(st.Name, symbol.Name, "skip", "skipped", string.Format(CultureInfo.InvariantCulture, "stop distance {0:F2} outside {1}-{2}", dist, st.MinStop, st.MaxStop));
                return;
            }
            double entry = x.C(i);
            int sign = side == "buy" ? 1 : -1;
            double sl = entry - sign * dist;
            double? tp = st.Rr > 0 ? entry + sign * dist * st.Rr : (double?)null;
            string err = Open(st, symbol, side, entry, sl, tp);
            if (err != null)
            {
                Print("{0}: {1} signal refused: {2}", st.Name, side, err);
                Log(st.Name, symbol.Name, "refused " + side, "refused", err);
                string key = err.Split('(')[0].Split(':')[0].Trim();
                _refused[key] = (_refused.ContainsKey(key) ? _refused[key] : 0) + 1;
                _lastAction[st.Name] = "blocked: " + key;
            }
        }

        // ---------------------------------------------------------------- the guard (runs before EVERY order)
        private string Open(Strat st, Symbol symbol, string side, double entry, double sl, double? tp)
        {
            if (_halt != "") return "TRADING HALTED: " + _halt;
            double riskPct = st.Market == "BTCUSD" ? Math.Min(BtcRiskPercent, HardMaxRiskBtc) : Math.Min(GoldRiskPercent, HardMaxRiskGold);
            if (_tradesToday >= MaxTradesPerDay) return "max trades per day reached";
            var mine = Positions.Where(p => p.Label == BotLabel).ToList();
            if (mine.Count >= MaxOpenPositions) return "max open positions reached";
            if (mine.Any(p => p.SymbolName == symbol.Name)) return "already have a " + symbol.Name + " position";

            var tt = side == "buy" ? TradeType.Buy : TradeType.Sell;
            double price = tt == TradeType.Buy ? symbol.Ask : symbol.Bid;
            double sigDist = Math.Abs(entry - sl);
            if (Math.Abs(price - entry) > sigDist * MaxDriftPercentOfStop / 100.0)
                return string.Format(CultureInfo.InvariantCulture, "price moved too far from the signal ({0} vs {1})", price, entry);
            if (tt == TradeType.Buy ? sl >= price : sl <= price) return "stop on the wrong side of price";
            double slDist = Math.Abs(price - sl);
            if (symbol.Spread > slDist * MaxSpreadPercentOfStop / 100.0)
                return string.Format(CultureInfo.InvariantCulture, "spread too wide ({0})", symbol.Spread);

            double slPips = slDist / symbol.PipSize;
            double? tpPips = tp.HasValue ? Math.Abs(tp.Value - price) / symbol.PipSize : (double?)null;
            double riskMoney = Account.Balance * riskPct / 100.0;
            double units = riskMoney / (slPips * symbol.PipValue);
            double perUnit = NotionalPerUnit(symbol, price);
            units = Math.Min(units, symbol.QuantityToVolumeInUnits(MaxLotsPerTrade));
            if (perUnit > 0) units = Math.Min(units, Account.Equity * MaxPositionNotionalX / perUnit);
            units = Math.Min(units, symbol.VolumeInUnitsMax);
            units = symbol.NormalizeVolumeInUnits(units, RoundingMode.Down);
            if (units < symbol.VolumeInUnitsMin)
                return string.Format(CultureInfo.InvariantCulture, "risk too small for the minimum size ({0} lots)", symbol.VolumeInUnitsToQuantity(symbol.VolumeInUnitsMin));
            if (OpenNotional() + units * perUnit > Account.Equity * MaxTotalNotionalX)
                return string.Format(CultureInfo.InvariantCulture, "total exposure would exceed {0}x equity", MaxTotalNotionalX);

            string comment = string.Format(CultureInfo.InvariantCulture, "{0}|sl={1}", st.Name, sl);
            var r = ExecuteMarketOrder(tt, symbol.Name, units, BotLabel, slPips, tpPips, comment);
            if (!r.IsSuccessful) return "broker rejected: " + r.Error;
            _tradesToday++;
            _opened++;
            _lastAction[st.Name] = side == "buy" ? "bought" : "sold";
            SaveState();
            Log(st.Name, symbol.Name, "open " + side, "ok", string.Format(CultureInfo.InvariantCulture,
                "{0} lots, SL {1:F2}, TP {2}, risk {3:F2} {4}{5}", symbol.VolumeInUnitsToQuantity(units), sl,
                tp.HasValue ? tp.Value.ToString("F2", CultureInfo.InvariantCulture) : "none", riskMoney, Account.Asset.Name, st.Tested ? "" : " (UNTESTED)"));
            Print("{0}: opened {1} {2}, {3} lots", st.Name, side, symbol.Name, symbol.VolumeInUnitsToQuantity(units));
            return null;
        }

        private static string StratOf(Position p) { return StratOf(p.Comment); }

        private static string StratOf(string comment)
        {
            var c = comment ?? "";
            int k = c.IndexOf('|');
            return k > 0 ? c.Substring(0, k) : c;
        }

        private static double? OrigStop(Position p)
        {
            var c = p.Comment ?? "";
            int k = c.IndexOf("|sl=", StringComparison.Ordinal);
            double v;
            if (k > 0 && double.TryParse(c.Substring(k + 4), NumberStyles.Float, CultureInfo.InvariantCulture, out v)) return v;
            return null;
        }

        private void ManageOpenTrades()
        {
            foreach (var p in Positions.Where(x => x.Label == BotLabel).ToList())
            {
                var st = _strats.FirstOrDefault(s => s.Name == StratOf(p));
                if (st != null && (Server.Time - p.EntryTime).TotalMinutes >= st.MaxHoldBars * st.TfMinutes)
                {
                    ClosePosition(p);
                    Log(st.Name, p.SymbolName, "time exit", "ok", st.MaxHoldBars + " bars");
                    continue;
                }
                var orig = OrigStop(p);
                if (BreakevenAtR <= 0 || !orig.HasValue || !p.StopLoss.HasValue) continue;
                var sym = Symbols.GetSymbol(p.SymbolName);
                double risk = Math.Abs(p.EntryPrice - orig.Value);
                double price = p.TradeType == TradeType.Buy ? sym.Bid : sym.Ask;
                double gain = p.TradeType == TradeType.Buy ? price - p.EntryPrice : p.EntryPrice - price;
                bool alreadyBe = p.TradeType == TradeType.Buy ? p.StopLoss.Value >= p.EntryPrice : p.StopLoss.Value <= p.EntryPrice;
                if (risk > 0 && !alreadyBe && gain >= risk * BreakevenAtR)
                {
                    var r = p.ModifyStopLossPrice(p.EntryPrice);
                    Log(StratOf(p), p.SymbolName, "breakeven", r.IsSuccessful ? "ok" : "error", r.IsSuccessful ? "" : r.Error.ToString());
                }
            }
        }

        // ---------------------------------------------------------------- kill switch
        private void KillSwitch()
        {
            _killed = true;
            _halt = "KILL switch";
            FlattenAll("KILL switch");
            Print("KILL file found. All positions closed. Bot stopping.");
            WriteStatus();
            Stop();
        }

        private void RollDay()
        {
            var today = Server.Time.Date;
            if (today == _day) return;
            _day = today;
            _dayStartEquity = Account.Equity;
            _tradesToday = 0;
            if (_halt.StartsWith("Daily loss")) _halt = "";
            SaveState();
            Log("-", "-", "new day", "ok", string.Format(CultureInfo.InvariantCulture, "start equity {0:F2}", _dayStartEquity));
        }

        private double DailyLossPercent() { return _dayStartEquity > 0 ? (_dayStartEquity - Account.Equity) / _dayStartEquity * 100.0 : 0; }
        private double DrawdownPercent() { return _peakEquity > 0 ? (_peakEquity - Account.Equity) / _peakEquity * 100.0 : 0; }

        private void CheckDailyLoss()
        {
            if (_halt != "") return;
            if (DailyLossPercent() >= MaxDailyLossPercent)
            {
                _halt = string.Format(CultureInfo.InvariantCulture, "Daily loss limit {0}% hit", MaxDailyLossPercent);
                FlattenAll(_halt);
                SaveState();
                Print("TRADING HALTED: {0}. Flattened, paused until the next UTC day.", _halt);
            }
        }

        private void CheckDrawdown()
        {
            if (UseFiles && File.Exists(_resetPath))
            {
                try { File.Delete(_resetPath); } catch { }
                _peakEquity = Account.Equity;
                if (_halt.StartsWith("Max drawdown")) _halt = "";
                SaveState();
                Log("-", "-", "drawdown reset", "ok", string.Format(CultureInfo.InvariantCulture, "new peak {0:F2}", _peakEquity));
                Print("Drawdown halt reset by RESET_DRAWDOWN. New peak equity {0:F2}.", _peakEquity);
            }
            if (Account.Equity > _peakEquity) { _peakEquity = Account.Equity; SaveState(); }
            if (_halt.StartsWith("Max drawdown") || _halt.StartsWith("KILL")) return;
            if (DrawdownPercent() >= MaxDrawdownPercent)
            {
                _halt = string.Format(CultureInfo.InvariantCulture, "Max drawdown {0}% from peak hit", MaxDrawdownPercent);
                FlattenAll(_halt);
                SaveState();
                Print(UseFiles ? "TRADING HALTED: {0}. Create a file named RESET_DRAWDOWN in {1} to resume." : "TRADING HALTED: {0}. Restart the bot to resume.", _halt, _root);
            }
        }

        private void FlattenAll(string why)
        {
            foreach (var p in Positions.Where(p => p.Label == BotLabel).ToList()) ClosePosition(p);
            Log("-", "-", "flatten", "ok", why);
        }

        private static double NotionalPerUnit(Symbol symbol, double price)
        {
            return price * symbol.PipValue / symbol.PipSize;
        }

        private double OpenNotional()
        {
            double total = 0;
            foreach (var p in Positions.Where(x => x.Label == BotLabel))
            {
                var sym = Symbols.GetSymbol(p.SymbolName);
                if (sym != null) total += p.VolumeInUnits * NotionalPerUnit(sym, p.EntryPrice);
            }
            return total;
        }

        // ---------------------------------------------------------------- export, status, log, state
        private void ExportAllBars()
        {
            foreach (var kvp in _symbolMap)
            {
                if (Symbols.GetSymbol(kvp.Value) == null) continue;
                foreach (var tfName in new[] { "H1", "H4" })
                {
                    var tf = tfName == "H1" ? TimeFrame.Hour : TimeFrame.Hour4;
                    var key = kvp.Key + "_" + tfName;
                    var bars = MarketData.GetBars(tf, kvp.Value);
                    if (!_historyLoaded.Contains("export" + key))
                    {
                        while (bars.Count < ExportBarCount + 1 && bars.LoadMoreHistory() > 0) { }
                        _historyLoaded.Add("export" + key);
                    }
                    if (bars.Count < 3) continue;
                    var lastClosed = bars.OpenTimes[bars.Count - 2];
                    DateTime prev;
                    if (_lastExported.TryGetValue(key, out prev) && prev == lastClosed) continue;
                    var sb = new StringBuilder("time,open,high,low,close,volume\n");
                    int start = Math.Max(0, bars.Count - 1 - ExportBarCount);
                    for (int i = start; i < bars.Count - 1; i++)
                        sb.AppendFormat(CultureInfo.InvariantCulture, "{0:yyyy-MM-ddTHH:mm:ssZ},{1},{2},{3},{4},{5}\n",
                            bars.OpenTimes[i], bars.OpenPrices[i], bars.HighPrices[i], bars.LowPrices[i], bars.ClosePrices[i], bars.TickVolumes[i]);
                    WriteAtomic(Path.Combine(_barsDir, key + ".csv"), sb.ToString());
                    _lastExported[key] = lastClosed;
                }
            }
        }

        private void WriteStatus()
        {
            if (_statusPath == null) return;
            var ci = CultureInfo.InvariantCulture;
            var sb = new StringBuilder("{\n");
            sb.AppendFormat(ci, "  \"time_utc\": \"{0:yyyy-MM-ddTHH:mm:ssZ}\",\n  \"account\": \"{1}\",\n  \"is_live\": {2},\n", Server.Time, Account.Number, Account.IsLive ? "true" : "false");
            sb.AppendFormat(ci, "  \"currency\": \"{0}\",\n  \"balance\": {1:F2},\n  \"equity\": {2:F2},\n", Account.Asset.Name, Account.Balance, Account.Equity);
            sb.AppendFormat(ci, "  \"day_start_equity\": {0:F2},\n  \"daily_pnl_percent\": {1:F2},\n", _dayStartEquity, -DailyLossPercent());
            sb.AppendFormat(ci, "  \"peak_equity\": {0:F2},\n  \"drawdown_percent\": {1:F2},\n", _peakEquity, DrawdownPercent());
            sb.AppendFormat(ci, "  \"trades_today\": {0},\n  \"halted\": {1},\n  \"halt_reason\": \"{2}\",\n", _tradesToday, _halt != "" ? "true" : "false", _halt.Replace("\"", "'"));
            sb.Append("  \"strategies\": [" + string.Join(", ", (_strats ?? new List<Strat>()).Where(x => x.Enabled).Select(x => "\"" + x.Name + (x.Tested ? "" : " (untested)") + "\"")) + "],\n");
            sb.Append("  \"positions\": [");
            var mine = Positions.Where(p => p.Label == BotLabel).ToList();
            for (int i = 0; i < mine.Count; i++)
            {
                var p = mine[i];
                var sym = Symbols.GetSymbol(p.SymbolName);
                sb.AppendFormat(ci, "{0}\n    {{\"id\": \"{1}\", \"symbol\": \"{2}\", \"side\": \"{3}\", \"lots\": {4}, \"entry\": {5}, \"sl\": {6}, \"tp\": {7}, \"net_profit\": {8:F2}, \"notional\": {9:F2}}}",
                    i == 0 ? "" : ",", StratOf(p), p.SymbolName, p.TradeType == TradeType.Buy ? "buy" : "sell", p.Quantity, p.EntryPrice,
                    p.StopLoss.HasValue ? p.StopLoss.Value.ToString(ci) : "null", p.TakeProfit.HasValue ? p.TakeProfit.Value.ToString(ci) : "null", p.NetProfit,
                    sym != null ? p.VolumeInUnits * NotionalPerUnit(sym, p.EntryPrice) : 0);
            }
            sb.Append(mine.Count > 0 ? "\n  ]\n}\n" : "]\n}\n");
            try { WriteAtomic(_statusPath, sb.ToString()); } catch { }
        }

        private void Log(string strat, string symbol, string action, string result, string detail)
        {
            _recent.Add(new[] { Server.Time.ToString("HH:mm", CultureInfo.InvariantCulture), strat, symbol, action, result, detail ?? "" });
            if (_recent.Count > 60) _recent.RemoveAt(0);
            if (_logPath == null) return;
            try
            {
                if (!File.Exists(_logPath)) File.WriteAllText(_logPath, "time_utc,id,symbol,action,result,detail\n");
                File.AppendAllText(_logPath, string.Format(CultureInfo.InvariantCulture, "{0:yyyy-MM-ddTHH:mm:ssZ},{1},{2},{3},{4},\"{5}\"\n",
                    Server.Time, strat, symbol, action, result, (detail ?? "").Replace("\"", "'")));
            }
            catch { }
        }

        private void LoadState()
        {
            _day = DateTime.MinValue;
            try
            {
                if (UseFiles && File.Exists(_statePath))
                {
                    var kv = File.ReadAllLines(_statePath).Select(l => l.Split(new[] { '=' }, 2)).Where(a => a.Length == 2)
                        .ToDictionary(a => a[0].Trim(), a => a[1].Trim());
                    double pk, sb0;
                    if (kv.ContainsKey("start_balance") && double.TryParse(kv["start_balance"], NumberStyles.Float, CultureInfo.InvariantCulture, out sb0)) _startBalance = sb0;
                    if (kv.ContainsKey("peak") && double.TryParse(kv["peak"], NumberStyles.Float, CultureInfo.InvariantCulture, out pk)) _peakEquity = pk;
                    // A drawdown halt survives restarts and new days; only RESET_DRAWDOWN clears it.
                    if (kv.ContainsKey("halt") && kv["halt"].StartsWith("Max drawdown")) _halt = kv["halt"];
                    DateTime d;
                    if (kv.ContainsKey("day") && DateTime.TryParseExact(kv["day"], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d)
                        && d == Server.Time.Date)
                    {
                        // Same UTC day: keep the baseline so a restart can't reset the daily loss limit.
                        _day = d;
                        _dayStartEquity = double.Parse(kv["start_equity"], CultureInfo.InvariantCulture);
                        _tradesToday = int.Parse(kv["trades"], CultureInfo.InvariantCulture);
                        if (_halt == "" && kv.ContainsKey("halt")) _halt = kv["halt"];
                    }
                }
            }
            catch (Exception ex) { Print("Could not read state ({0}); starting fresh.", ex.Message); _day = DateTime.MinValue; }
            if (_peakEquity <= 0) _peakEquity = Account.Equity;
            if (_startBalance <= 0) _startBalance = Account.Balance;
            RollDay();
        }

        private void SaveState()
        {
            if (!UseFiles) return;
            try
            {
                File.WriteAllText(_statePath, string.Format(CultureInfo.InvariantCulture,
                    "day={0:yyyy-MM-dd}\nstart_equity={1}\ntrades={2}\nhalt={3}\npeak={4}\nstart_balance={5}\n", _day, _dayStartEquity, _tradesToday, _halt, _peakEquity, _startBalance));
            }
            catch { }
        }

        // ---------------------------------------------------------------- live dashboard
        private static string H(string x) { return System.Net.WebUtility.HtmlEncode(x ?? ""); }

        public class DashData
        {
            public DateTime Now; public bool IsLive; public string AccountNo, Currency, Halt;
            public double Equity, StartBalance, DailyLoss, Drawdown, MaxDaily, MaxDd, Exposure, MaxTotalX;
            public int TradesToday, MaxTrades, MaxOpen, BarsChecked, Setups, Opened;
            public List<Strat> Strats; public Dictionary<string, string> LastAction; public Dictionary<string, int> Refused;
            public List<string[]> Recent; public List<Tuple<string, double>> Closed; public List<string> Open;
        }

        private void WriteDashboard()
        {
            var d = new DashData
            {
                Now = Server.Time, IsLive = Account.IsLive, AccountNo = Account.Number.ToString(CultureInfo.InvariantCulture), Currency = Account.Asset.Name,
                Halt = _halt, Equity = Account.Equity, StartBalance = _startBalance, DailyLoss = DailyLossPercent(), Drawdown = DrawdownPercent(),
                MaxDaily = MaxDailyLossPercent, MaxDd = MaxDrawdownPercent, Exposure = Account.Equity > 0 ? OpenNotional() / Account.Equity : 0,
                MaxTotalX = MaxTotalNotionalX, TradesToday = _tradesToday, MaxTrades = MaxTradesPerDay, MaxOpen = MaxOpenPositions,
                BarsChecked = _barsChecked, Setups = _setups, Opened = _opened, Strats = _strats, LastAction = _lastAction, Refused = _refused,
                Recent = _recent,
                Closed = History.Where(t => t.Label == BotLabel).Select(t => Tuple.Create(StratOf(t.Comment), t.NetProfit)).ToList(),
                Open = Positions.Where(p => p.Label == BotLabel).Select(p => StratOf(p)).ToList(),
            };
            try { WriteAtomic(Path.Combine(_root, "dashboard.html"), BuildDashboard(d)); } catch { }
        }

        public static string BuildDashboard(DashData d)
        {
            var ci = CultureInfo.InvariantCulture;
            var hist = d.Closed;
            int wins = hist.Count(t => t.Item2 > 0), losses = hist.Count - wins;
            double mult = d.StartBalance > 0 ? d.Equity / d.StartBalance : 1;
            var open = d.Open;
            var sb = new StringBuilder();
            sb.Append("<!DOCTYPE html><html><head><meta charset='utf-8'><meta http-equiv='refresh' content='15'><title>TeamDesk</title><style>");
            sb.Append("body{font-family:Segoe UI,Arial,sans-serif;background:#f4f6f8;color:#1b2430;margin:0;padding:16px}.card{background:#fff;border-radius:12px;padding:14px;box-shadow:0 1px 3px #0002;margin-bottom:14px}");
            sb.Append(".top{display:flex;justify-content:space-between;align-items:center}.big{font-size:34px;font-weight:700}.g{color:#16a34a}.r{color:#dc2626}.m{color:#6b7280;font-size:12px}");
            sb.Append(".grid{display:grid;grid-template-columns:1fr 1fr;gap:14px}table{width:100%;border-collapse:collapse;font-size:13px}td{padding:4px 6px;border-bottom:1px solid #eef}");
            sb.Append(".tag{display:inline-block;padding:1px 6px;border-radius:5px;font-size:11px;color:#fff}.bar{height:10px;border-radius:5px;background:#e5e7eb}.fill{height:10px;border-radius:5px}");
            sb.Append(".halt{background:#dc2626;color:#fff;padding:10px;border-radius:8px;text-align:center;font-weight:700}code{font-family:Consolas,monospace}</style></head><body>");

            // header
            sb.Append("<div class='card top'><div><div style='font-size:24px;font-weight:700'>TeamDesk <span class='g'>Trading Desk</span></div>");
            sb.AppendFormat(ci, "<div class='m'>{0:yyyy-MM-dd HH:mm} UTC &middot; {1} account {2} &middot; BTCUSD / XAUUSD &middot; refreshes every 15 s</div></div>",
                d.Now, d.IsLive ? "LIVE" : "DEMO", d.AccountNo);
            sb.AppendFormat(ci, "<div style='text-align:right'><div class='m'>EQUITY</div><div class='big'>{0:N2} {1}</div><div class='m'><span class='{2}'>{3:F3}x</span> from {4:N2} &middot; {5} trades &middot; <span class='g'>{6}W</span>/<span class='r'>{7}L</span></div></div></div>",
                d.Equity, d.Currency, mult >= 1 ? "g" : "r", mult, d.StartBalance, hist.Count, wins, losses);
            if (d.Halt != "") sb.AppendFormat("<div class='card halt'>TRADING HALTED &middot; {0}</div>", H(d.Halt));

            // agent ring
            sb.Append("<div class='card'><div class='m'>DESK RING &middot; research agents, strategies and the risk guard &middot; ");
            sb.Append(d.Halt == "" ? "<span class='g'>&#9679; trading allowed</span>" : "<span class='r'>&#9679; halted</span>");
            sb.Append("</div><svg viewBox='0 0 900 440' width='100%'>");
            var nodes = new List<Tuple<string, string, string>>();   // name, color, caption
            foreach (var a in new[] { "Price", "Fundamentals", "Macro", "Skeptic", "Critic" })
                nodes.Add(Tuple.Create(a, "#8b5cf6", "research (in Claude)"));
            foreach (var st in d.Strats)
            {
                string la;
                d.LastAction.TryGetValue(st.Name, out la);
                string col = !st.Enabled ? "#cbd5e1" : open.Contains(st.Name) ? "#16a34a" : "#0ea5e9";
                nodes.Add(Tuple.Create(st.Name, col, !st.Enabled ? (st.Tested ? "off" : "untested, off") : (la ?? "waiting for bar")));
            }
            nodes.Add(Tuple.Create("Risk guard", d.Halt == "" ? "#f59e0b" : "#dc2626", d.Halt == "" ? "all orders checked" : "HALTED"));
            var rnd = new Random(7);
            for (int k = 0; k < 260; k++)
            {
                double a1 = rnd.NextDouble() * 2 * Math.PI, a2 = a1 + Math.PI + (rnd.NextDouble() - 0.5) * 1.6;
                sb.AppendFormat(ci, "<path d='M{0:F0},{1:F0} Q450,220 {2:F0},{3:F0}' stroke='#9ca3af' stroke-opacity='0.18' fill='none'/>",
                    450 + 250 * Math.Cos(a1), 220 + 130 * Math.Sin(a1), 450 + 250 * Math.Cos(a2), 220 + 130 * Math.Sin(a2));
            }
            for (int k = 0; k < nodes.Count; k++)
            {
                // research agents + risk guard on the right arc, strategies on the left arc
                int right = 6, idx = k < 5 ? k : k == nodes.Count - 1 ? 5 : k - 5;
                bool onRight = k < 5 || k == nodes.Count - 1;
                int cnt = onRight ? right : nodes.Count - right;
                double deg = -70 + 140.0 * idx / Math.Max(cnt - 1, 1);
                double ang = (onRight ? deg : 180 - deg) * Math.PI / 180;
                double nx = 450 + 340 * Math.Cos(ang), ny = 220 + 190 * Math.Sin(ang);
                sb.AppendFormat(ci, "<line x1='{0:F0}' y1='{1:F0}' x2='450' y2='220' stroke='{2}' stroke-opacity='0.5'/>", nx, ny, nodes[k].Item2);
                sb.AppendFormat(ci, "<rect x='{0:F0}' y='{1:F0}' width='196' height='32' rx='8' fill='#fff' stroke='{2}' stroke-width='2'/>", nx - 98, ny - 16, nodes[k].Item2);
                sb.AppendFormat(ci, "<text x='{0:F0}' y='{1:F0}' font-size='11' text-anchor='middle' font-weight='600'>{2}</text>", nx, ny - 2, H(nodes[k].Item1));
                sb.AppendFormat(ci, "<text x='{0:F0}' y='{1:F0}' font-size='9' text-anchor='middle' fill='#6b7280'>{2}</text>", nx, ny + 10, H(nodes[k].Item3.Length > 34 ? nodes[k].Item3.Substring(0, 33) + "…" : nodes[k].Item3));
            }
            sb.Append("<circle cx='450' cy='220' r='50' fill='#111827'/><text x='450' y='216' fill='#fff' font-size='13' text-anchor='middle' font-weight='700'>TeamDesk</text>");
            sb.AppendFormat(ci, "<text x='450' y='236' fill='#9ca3af' font-size='10' text-anchor='middle'>{0} open</text></svg>", open.Count);
            sb.AppendFormat(ci, "<div class='m'>bars checked {0} &rarr; setups {1} &rarr; opened {2} &middot; blocked {3}</div></div>", d.BarsChecked, d.Setups, d.Opened, d.Refused.Values.Sum());

            sb.Append("<div class='grid'>");
            // night log
            sb.Append("<div class='card'><b><code>$ tail -f desk_log</code></b><table>");
            foreach (var r in Enumerable.Reverse(d.Recent).Take(30))
            {
                string c = r[3].StartsWith("open") ? "#16a34a" : r[3] == "closed" ? "#2563eb" : r[4] == "refused" || r[4] == "skipped" ? "#9ca3af" : r[3] == "flatten" ? "#dc2626" : "#6b7280";
                sb.AppendFormat("<tr><td class='m'>{0}</td><td><span class='tag' style='background:{1}'>{2}</span></td><td><b>{3}</b><div class='m'>{4}</div></td></tr>",
                    H(r[0]), c, H(r[3]), H(r[1]), H(r[5]));
            }
            if (d.Recent.Count == 0) sb.Append("<tr><td class='m'>nothing yet: strategies act when a bar closes</td></tr>");
            sb.Append("</table></div>");

            // right column: kill switch, strategies, blocked reasons
            sb.Append("<div>");
            sb.Append("<div class='card'><b>Kill switch</b>");
            Action<string, double, double> gauge = (label, v, lim) =>
            {
                double f = Math.Max(0, Math.Min(1, v / lim));
                sb.AppendFormat(ci, "<div style='margin-top:8px'>{0}: {1:F2}% of {2}% <div class='bar'><div class='fill' style='width:{3:F0}%;background:{4}'></div></div></div>",
                    label, Math.Max(v, 0), lim, f * 100, f < 0.5 ? "#16a34a" : f < 0.85 ? "#f59e0b" : "#dc2626");
            };
            gauge("Daily loss", d.DailyLoss, d.MaxDaily);
            gauge("Drawdown from peak", d.Drawdown, d.MaxDd);
            sb.AppendFormat(ci, "<div class='m' style='margin-top:8px'>Trades today {0}/{1} &middot; open {2}/{3} &middot; exposure {4:F2}x of {5}x equity</div></div>",
                d.TradesToday, d.MaxTrades, open.Count, d.MaxOpen, d.Exposure, d.MaxTotalX);

            sb.Append("<div class='card'><b>Strategies</b><table>");
            foreach (var st in d.Strats)
            {
                var ts = hist.Where(t => t.Item1 == st.Name).ToList();
                double pnl = ts.Sum(t => t.Item2);
                int w = ts.Count(t => t.Item2 > 0);
                sb.AppendFormat(ci, "<tr><td><b>{0}</b><div class='m'>{1} &middot; {2} trades &middot; {3}% win</div></td><td style='text-align:right' class='{4}'>{5:+0.00;-0.00;0.00}</td></tr>",
                    H(st.Name), !st.Enabled ? "off" : st.Tested ? "survivor" : "UNTESTED", ts.Count, ts.Count > 0 ? w * 100 / ts.Count : 0, pnl >= 0 ? "g" : "r", pnl);
            }
            sb.Append("</table></div>");

            sb.Append("<div class='card'><b>Blocked by the risk guard</b>");
            if (d.Refused.Count == 0) sb.Append("<div class='m'>nothing blocked yet</div>");
            int mx = d.Refused.Count > 0 ? d.Refused.Values.Max() : 1;
            foreach (var kv in d.Refused.OrderByDescending(k => k.Value))
                sb.AppendFormat(ci, "<div style='margin-top:6px'>{0} <span class='m'>({1})</span><div class='bar'><div class='fill' style='width:{2:F0}%;background:#e11d48'></div></div></div>", H(kv.Key), kv.Value, 100.0 * kv.Value / mx);
            sb.Append("</div></div></div>");
            sb.Append("<div class='m' style='text-align:center'>Demo / paper trading. Limits live in code, not in a prompt. Not financial advice.</div></body></html>");
            return sb.ToString();
        }

        private static void WriteAtomic(string path, string text)
        {
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, text);
            if (File.Exists(path)) File.Delete(path);
            File.Move(tmp, path);
        }
    }

    // =========================================================================
    //  Indicators, computed on CLOSED bars exactly like trading-bots/sketcher
    //  (EMA seeded with an SMA, Wilder RSI/ATR/ADX, Donchian including the bar).
    // =========================================================================
    public class Ind
    {
        public readonly int N;
        private readonly double[] _o, _h, _l, _c;
        private readonly DateTime[] _t;
        private readonly Dictionary<string, double[]> _cache = new Dictionary<string, double[]>();

        public Ind(Bars bars) : this(
            Enumerable.Range(0, bars.Count - 1).Select(i => bars.OpenTimes[i]).ToArray(),
            Enumerable.Range(0, bars.Count - 1).Select(i => bars.OpenPrices[i]).ToArray(),
            Enumerable.Range(0, bars.Count - 1).Select(i => bars.HighPrices[i]).ToArray(),
            Enumerable.Range(0, bars.Count - 1).Select(i => bars.LowPrices[i]).ToArray(),
            Enumerable.Range(0, bars.Count - 1).Select(i => bars.ClosePrices[i]).ToArray()) { }   // drop the forming bar

        public Ind(DateTime[] t, double[] o, double[] h, double[] l, double[] c)
        {
            _t = t; _o = o; _h = h; _l = l; _c = c; N = c.Length;
        }

        private static double At(double[] a, int i) { return i >= 0 && i < a.Length ? a[i] : double.NaN; }
        public double C(int i) { return At(_c, i); }
        public double H(int i) { return At(_h, i); }
        public double L(int i) { return At(_l, i); }
        public int Hour(int i) { return _t[i].Hour; }
        public int Weekday(int i) { return ((int)_t[i].DayOfWeek + 6) % 7; }  // 0 = Monday

        private double[] Get(string key, Func<double[]> make)
        {
            double[] v;
            if (!_cache.TryGetValue(key, out v)) { v = make(); _cache[key] = v; }
            return v;
        }

        private static double[] Nans(int n) { var a = new double[n]; for (int i = 0; i < n; i++) a[i] = double.NaN; return a; }

        public static double[] EmaOf(double[] x, int n)
        {
            var o = Nans(x.Length);
            if (x.Length < n) return o;
            double k = 2.0 / (n + 1), s = 0;
            for (int i = 0; i < n; i++) s += x[i];
            o[n - 1] = s / n;
            for (int i = n; i < x.Length; i++) o[i] = x[i] * k + o[i - 1] * (1 - k);
            return o;
        }

        public static double[] SmaValid(double[] x, int n)
        {
            var o = Nans(x.Length);
            int start = 0;
            while (start < x.Length && double.IsNaN(x[start])) start++;
            double s = 0;
            for (int i = start; i < x.Length; i++)
            {
                s += x[i];
                if (i - start >= n) s -= x[i - n];
                if (i - start >= n - 1) o[i] = s / n;
            }
            return o;
        }

        public double Ema(int n, int i) { return At(Get("ema" + n, () => EmaOf(_c, n)), i); }

        public double Rsi(int n, int i)
        {
            return At(Get("rsi" + n, () =>
            {
                var o = Nans(N);
                if (N <= n) return o;
                double ag = 0, al = 0;
                for (int k = 1; k <= n; k++) { double d = _c[k] - _c[k - 1]; ag += Math.Max(d, 0); al += Math.Max(-d, 0); }
                ag /= n; al /= n;
                o[n] = al == 0 ? 100 : 100 - 100 / (1 + ag / al);
                for (int k = n + 1; k < N; k++)
                {
                    double d = _c[k] - _c[k - 1];
                    ag = (ag * (n - 1) + Math.Max(d, 0)) / n;
                    al = (al * (n - 1) + Math.Max(-d, 0)) / n;
                    o[k] = al == 0 ? 100 : 100 - 100 / (1 + ag / al);
                }
                return o;
            }), i);
        }

        private double Tr(int k)
        {
            if (k == 0) return _h[0] - _l[0];
            return Math.Max(_h[k] - _l[k], Math.Max(Math.Abs(_h[k] - _c[k - 1]), Math.Abs(_l[k] - _c[k - 1])));
        }

        private double[] AtrArr(int n)
        {
            return Get("atr" + n, () =>
            {
                var o = Nans(N);
                if (N < n) return o;
                double s = 0;
                for (int k = 0; k < n; k++) s += Tr(k);
                o[n - 1] = s / n;
                for (int k = n; k < N; k++) o[k] = (o[k - 1] * (n - 1) + Tr(k)) / n;
                return o;
            });
        }

        public double Atr(int n, int i) { return At(AtrArr(n), i); }

        public double VolRatio(int n, int i)
        {
            return At(Get("vr" + n, () =>
            {
                var a = AtrArr(14);
                var avg = SmaValid(a, n);
                var o = Nans(N);
                for (int k = 0; k < N; k++) if (!double.IsNaN(avg[k]) && avg[k] != 0) o[k] = a[k] / avg[k];
                return o;
            }), i);
        }

        public double Adx(int n, int i)
        {
            return At(Get("adx" + n, () =>
            {
                var o = Nans(N);
                if (N < 2 * n + 1) return o;
                var tr = new double[N]; var pdm = new double[N]; var mdm = new double[N];
                for (int k = 1; k < N; k++)
                {
                    double up = _h[k] - _h[k - 1], dn = _l[k - 1] - _l[k];
                    pdm[k] = up > dn && up > 0 ? up : 0;
                    mdm[k] = dn > up && dn > 0 ? dn : 0;
                    tr[k] = Tr(k);
                }
                double atrS = 0, pS = 0, mS = 0;
                for (int k = 1; k <= n; k++) { atrS += tr[k]; pS += pdm[k]; mS += mdm[k]; }
                var dx = new List<double>();
                for (int k = n; k < N; k++)
                {
                    if (k > n) { atrS = atrS - atrS / n + tr[k]; pS = pS - pS / n + pdm[k]; mS = mS - mS / n + mdm[k]; }
                    double pdi = atrS != 0 ? 100 * pS / atrS : 0, mdi = atrS != 0 ? 100 * mS / atrS : 0;
                    dx.Add(pdi + mdi != 0 ? 100 * Math.Abs(pdi - mdi) / (pdi + mdi) : 0);
                    if (dx.Count == n) o[k] = dx.Average();
                    else if (dx.Count > n) o[k] = (o[k - 1] * (n - 1) + dx[dx.Count - 1]) / n;
                }
                return o;
            }), i);
        }

        public double DonHigh(int n, int i)
        {
            if (i - n + 1 < 0 || i >= N) return double.NaN;
            double m = double.MinValue;
            for (int k = i - n + 1; k <= i; k++) m = Math.Max(m, _h[k]);
            return m;
        }

        public double DonLow(int n, int i)
        {
            if (i - n + 1 < 0 || i >= N) return double.NaN;
            double m = double.MaxValue;
            for (int k = i - n + 1; k <= i; k++) m = Math.Min(m, _l[k]);
            return m;
        }
    }
}
