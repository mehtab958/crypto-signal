using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using cAlgo.API;
using cAlgo.API.Indicators;
using cAlgo.API.Internals;

// NewsCent: gold news straddle + one trade every hour, with risk-based lots (works on cent accounts).
// NEWS: 60 s before 08:30 and 10:00 New York time (weekdays) it places a buy stop above and a sell stop below the
// price. The first one hit wins and the other is cancelled. 6-month gold test: news times were profitable in 11-16
// of 36 settings, the same straddle at normal times in 0 of 36.
// HOURLY: at every new hour (07-17 UTC), one trade with the 15m + 1h EMA 50 trend, stop 1.5 x ATR(1h), TP 1.5 x stop.
// 6-month gold test: trend direction profitable in 9 of 18 settings (this one in all 3 periods), fading the last candle 0 of 18.
// Money management: risk % of balance per trade, daily profit target and daily loss limit, max open trades.
namespace cAlgo.Robots
{
    public enum NewsSource { FixedTimes, Calendar }
    public enum HourlyMode { Off, Trend15m1h, Trend1h, LastCandle, FadeLastCandle }

    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.None)]
    public class NewsCent : Robot
    {
        // ---------------- news straddle
        [Parameter("News trading on", Group = "News (New York time, weekdays)", DefaultValue = true)]
        public bool NewsOn { get; set; }

        [Parameter("News source", Group = "News (New York time, weekdays)", DefaultValue = NewsSource.FixedTimes)]
        public NewsSource Source { get; set; }

        [Parameter("Time 1 (NY)", Group = "News (New York time, weekdays)", DefaultValue = "08:30")]
        public string Time1 { get; set; }

        [Parameter("Time 1 distance ($)", Group = "News (New York time, weekdays)", DefaultValue = 3.0, MinValue = 0.1)]
        public double Dist1 { get; set; }

        [Parameter("Time 1 stop loss ($)", Group = "News (New York time, weekdays)", DefaultValue = 5.0, MinValue = 0.1)]
        public double Sl1 { get; set; }

        [Parameter("Time 1 take profit (x stop)", Group = "News (New York time, weekdays)", DefaultValue = 3.0, MinValue = 0.5)]
        public double Tp1 { get; set; }

        [Parameter("Time 2 (NY)", Group = "News (New York time, weekdays)", DefaultValue = "10:00")]
        public string Time2 { get; set; }

        [Parameter("Time 2 distance ($)", Group = "News (New York time, weekdays)", DefaultValue = 3.0, MinValue = 0.1)]
        public double Dist2 { get; set; }

        [Parameter("Time 2 stop loss ($)", Group = "News (New York time, weekdays)", DefaultValue = 2.0, MinValue = 0.1)]
        public double Sl2 { get; set; }

        [Parameter("Time 2 take profit (x stop)", Group = "News (New York time, weekdays)", DefaultValue = 3.0, MinValue = 0.5)]
        public double Tp2 { get; set; }

        [Parameter("Extra NY times (e.g. 14:00)", Group = "News (New York time, weekdays)", DefaultValue = "")]
        public string ExtraTimes { get; set; }

        [Parameter("Place orders before news (s)", Group = "News (New York time, weekdays)", DefaultValue = 60, MinValue = 5)]
        public int SecondsBefore { get; set; }

        [Parameter("Cancel if not hit after (min)", Group = "News (New York time, weekdays)", DefaultValue = 10, MinValue = 1)]
        public int ExpireMin { get; set; }

        [Parameter("Risk % per news trade", Group = "News (New York time, weekdays)", DefaultValue = 2.0, MinValue = 0.1, MaxValue = 10)]
        public double NewsRisk { get; set; }

        // ---------------- hourly
        [Parameter("Hourly direction", Group = "Every hour", DefaultValue = HourlyMode.Trend15m1h)]
        public HourlyMode Hourly { get; set; }

        [Parameter("Hourly stop (x ATR 1h)", Group = "Every hour", DefaultValue = 1.5, MinValue = 0.1)]
        public double HourlyStopAtr { get; set; }

        [Parameter("Hourly take profit (x stop)", Group = "Every hour", DefaultValue = 1.5, MinValue = 0.5)]
        public double HourlyTp { get; set; }

        [Parameter("Hourly only 07-17 UTC (London+NY)", Group = "Every hour", DefaultValue = true)]
        public bool HourlyLondonNy { get; set; }

        [Parameter("Risk % per hourly trade", Group = "Every hour", DefaultValue = 1.0, MinValue = 0.1, MaxValue = 10)]
        public double HourlyRisk { get; set; }

        [Parameter("Max hourly trades open", Group = "Every hour", DefaultValue = 3, MinValue = 1)]
        public int MaxHourlyOpen { get; set; }

        // ---------------- money management
        [Parameter("Daily profit target (account money, 0 = off)", Group = "Money management", DefaultValue = 500)]
        public double DailyTarget { get; set; }

        [Parameter("Daily loss limit %", Group = "Money management", DefaultValue = 6.0, MinValue = 0)]
        public double DailyLossPct { get; set; }

        [Parameter("Max hold (min)", Group = "Money management", DefaultValue = 120, MinValue = 1)]
        public int MaxHoldMin { get; set; }

        [Parameter("Hourly max hold (min)", Group = "Money management", DefaultValue = 240, MinValue = 1)]
        public int HourlyMaxHoldMin { get; set; }

        [Parameter("Max spread ($)", Group = "Money management", DefaultValue = 1.5, MinValue = 0.01)]
        public double MaxSpread { get; set; }

        private const string NewsLabel = "NewsCent-News";
        private const string HourLabel = "NewsCent-Hour";
        private Bars m15, h1;
        private ExponentialMovingAverage ema15, ema60;
        private AverageTrueRange atr60;
        private readonly HashSet<DateTime> placed = new HashSet<DateTime>();
        private readonly Dictionary<DateTime, int> calendar = new Dictionary<DateTime, int>(); // event UTC time -> settings (1 or 2)
        private DateTime calendarFetched = DateTime.MinValue;
        private bool calendarOk = false;
        private DateTime day = DateTime.MinValue;
        private double dayStartBalance;
        private string status = "starting";
        private string lastNews = "none yet";
        private string lastHour = "none yet";

        protected override void OnStart()
        {
            if (!SymbolName.ToUpper().Contains("XAU") && !SymbolName.ToUpper().Contains("GOLD"))
                Print("NewsCent: this chart is {0}. The news and hourly settings were tested on gold (XAUUSD).", SymbolName);
            m15 = MarketData.GetBars(TimeFrame.Minute15);
            h1 = MarketData.GetBars(TimeFrame.Hour);
            ema15 = Indicators.ExponentialMovingAverage(m15.ClosePrices, 50);
            ema60 = Indicators.ExponentialMovingAverage(h1.ClosePrices, 50);
            atr60 = Indicators.AverageTrueRange(h1, 14, MovingAverageType.Simple);
            h1.BarOpened += OnHourOpened;
            Positions.Opened += OnPositionOpened;
            NewDay();
            if (NewsOn && Source == NewsSource.Calendar) FetchCalendar();
            Timer.Start(1);
            Print("NewsCent started on {0} ({1}): news {2}, hourly {3}, risk {4}% news / {5}% hourly",
                SymbolName, Account.Asset.Name, NewsOn ? Source.ToString() : "off", Hourly, NewsRisk, HourlyRisk);
        }

        private void NewDay()
        {
            day = Server.Time.Date;
            dayStartBalance = Account.Balance;
            placed.RemoveWhere(t => t < Server.Time.AddDays(-2));
        }

        // ---------------- New York time (US daylight saving: 2nd Sunday of March to 1st Sunday of November)
        private static DateTime NthSunday(int year, int month, int n)
        {
            var d = new DateTime(year, month, 1);
            while (d.DayOfWeek != DayOfWeek.Sunday) d = d.AddDays(1);
            return d.AddDays(7 * (n - 1));
        }

        private static int NyOffsetHours(DateTime utc)
        {
            var start = NthSunday(utc.Year, 3, 2).AddHours(7);   // 02:00 EST = 07:00 UTC
            var end = NthSunday(utc.Year, 11, 1).AddHours(6);    // 02:00 EDT = 06:00 UTC
            return (utc >= start && utc < end) ? -4 : -5;
        }

        private static DateTime NyToUtc(DateTime nyDate, int hh, int mm)
        {
            var guess = nyDate.Date.AddHours(hh + 5).AddMinutes(mm);
            return nyDate.Date.AddHours(hh - NyOffsetHours(guess)).AddMinutes(mm);
        }

        private static bool ParseHm(string s, out int hh, out int mm)
        {
            hh = mm = 0;
            var p = (s ?? "").Trim().Split(':');
            return p.Length == 2 && int.TryParse(p[0], out hh) && int.TryParse(p[1], out mm) && hh >= 0 && hh < 24 && mm >= 0 && mm < 60;
        }

        // today's and tomorrow's news slots (UTC time -> settings 1 or 2)
        private List<KeyValuePair<DateTime, int>> Slots()
        {
            var list = new List<KeyValuePair<DateTime, int>>();
            if (Source == NewsSource.Calendar && calendarOk)
            {
                list.AddRange(calendar);
                return list;
            }
            var nyNow = Server.Time.AddHours(NyOffsetHours(Server.Time));
            for (int add = 0; add <= 1; add++)
            {
                var nyDay = nyNow.Date.AddDays(add);
                if (nyDay.DayOfWeek == DayOfWeek.Saturday || nyDay.DayOfWeek == DayOfWeek.Sunday) continue;
                int hh, mm;
                if (ParseHm(Time1, out hh, out mm)) list.Add(new KeyValuePair<DateTime, int>(NyToUtc(nyDay, hh, mm), 1));
                if (ParseHm(Time2, out hh, out mm)) list.Add(new KeyValuePair<DateTime, int>(NyToUtc(nyDay, hh, mm), 2));
                foreach (var x in (ExtraTimes ?? "").Split(',', ';'))
                    if (ParseHm(x, out hh, out mm)) list.Add(new KeyValuePair<DateTime, int>(NyToUtc(nyDay, hh, mm), 1));
            }
            return list;
        }

        // ---------------- calendar (ForexFactory weekly JSON, high-impact USD). Needs cTrader Desktop/Web: the cloud has no internet.
        private void FetchCalendar()
        {
            calendarFetched = Server.Time;
            try
            {
                var resp = Http.Get("https://nfs.faireconomy.media/ff_calendar_thisweek.json");
                if (!resp.IsSuccessful || string.IsNullOrEmpty(resp.Body)) throw new Exception("no response");
                calendar.Clear();
                foreach (Match m in Regex.Matches(resp.Body, "\\{[^{}]*\\}"))
                {
                    var o = m.Value;
                    var country = Field(o, "country"); var impact = Field(o, "impact"); var date = Field(o, "date");
                    if (country != "USD" || impact != "High" || date == "") continue;
                    DateTimeOffset dto;
                    if (!DateTimeOffset.TryParse(date, out dto)) continue;
                    var utc = dto.UtcDateTime;
                    var ny = utc.AddHours(NyOffsetHours(utc));
                    calendar[utc] = (ny.Hour == 10 && ny.Minute == 0) ? 2 : 1;
                }
                calendarOk = true;
                Print("NewsCent: calendar loaded, {0} high-impact USD news times this week", calendar.Count);
            }
            catch (Exception e)
            {
                calendarOk = false;
                Print("NewsCent: could not load the news calendar ({0}). Using the fixed times instead (cloud runs have no internet).", e.Message);
            }
        }

        private static string Field(string obj, string name)
        {
            var m = Regex.Match(obj, "\"" + name + "\"\\s*:\\s*\"([^\"]*)\"");
            return m.Success ? m.Groups[1].Value : "";
        }

        // ---------------- money
        private double TodayClosed()
        {
            return History.Where(h => (h.Label == NewsLabel || h.Label == HourLabel) && h.SymbolName == SymbolName && h.ClosingTime >= day)
                          .Sum(h => h.NetProfit);
        }

        private string Blocked()
        {
            if (DailyTarget > 0 && TodayClosed() >= DailyTarget) return string.Format("daily target {0} reached, resting until tomorrow", DailyTarget);
            if (DailyLossPct > 0 && Account.Equity <= dayStartBalance * (1 - DailyLossPct / 100.0)) return string.Format("daily loss limit {0}% reached, resting until tomorrow", DailyLossPct);
            if (Symbol.Spread > MaxSpread) return string.Format("spread {0:0.00} is above {1}", Symbol.Spread, MaxSpread);
            return null;
        }

        private double Units(double riskPct, double stopPrice, out string why)
        {
            why = null;
            double risk = Account.Balance * riskPct / 100.0;
            double slPips = stopPrice / Symbol.PipSize;
            double perUnit = slPips * Symbol.PipValue;
            if (perUnit <= 0) { why = "cannot read the pip value"; return 0; }
            double units = Symbol.NormalizeVolumeInUnits(risk / perUnit, RoundingMode.Down);
            if (units < Symbol.VolumeInUnitsMin)
            {
                double minRisk = Symbol.VolumeInUnitsMin * perUnit;
                if (minRisk > 2 * risk) { why = string.Format("the smallest lot would risk {0:0.00} ({1:0.0}% of balance)", minRisk, 100 * minRisk / Account.Balance); return 0; }
                units = Symbol.VolumeInUnitsMin;
            }
            return units;
        }

        // ---------------- news straddle
        private void PlaceStraddle(DateTime newsUtc, int set)
        {
            double dist = set == 2 ? Dist2 : Dist1, sl = set == 2 ? Sl2 : Sl1, tp = set == 2 ? Tp2 : Tp1;
            var block = Blocked();
            if (block != null) { lastNews = string.Format("{0:HH:mm} UTC news skipped: {1}", newsUtc, block); Print("NewsCent: " + lastNews); return; }
            string why;
            double units = Units(NewsRisk, sl, out why);
            if (units <= 0) { lastNews = string.Format("{0:HH:mm} UTC news skipped: {1}", newsUtc, why); Print("NewsCent: " + lastNews); return; }
            double slPips = sl / Symbol.PipSize, tpPips = sl * tp / Symbol.PipSize;
            var expiry = Server.Time.AddSeconds(SecondsBefore).AddMinutes(ExpireMin);
            var b = PlaceStopOrder(TradeType.Buy, SymbolName, units, Symbol.Ask + dist, NewsLabel, slPips, tpPips, expiry);
            var s = PlaceStopOrder(TradeType.Sell, SymbolName, units, Symbol.Bid - dist, NewsLabel, slPips, tpPips, expiry);
            lastNews = string.Format("{0:HH:mm} UTC news: buy stop {1:0.00} / sell stop {2:0.00}, {3} units, SL {4} TP {5:0.0}  ({6}/{7})",
                newsUtc, Symbol.Ask + dist, Symbol.Bid - dist, units, sl, sl * tp, b.IsSuccessful ? "ok" : b.Error.ToString(), s.IsSuccessful ? "ok" : s.Error.ToString());
            Print("NewsCent: " + lastNews);
        }

        private void OnPositionOpened(PositionOpenedEventArgs args)
        {
            if (args.Position.Label != NewsLabel || args.Position.SymbolName != SymbolName) return;
            foreach (var o in PendingOrders.Where(o => o.Label == NewsLabel && o.SymbolName == SymbolName).ToList())
                CancelPendingOrder(o);                                // one side hit: cancel the other
            lastNews = string.Format("{0:HH:mm} UTC news {1} triggered at {2:0.00}", Server.Time, args.Position.TradeType, args.Position.EntryPrice);
            Print("NewsCent: " + lastNews);
        }

        // ---------------- hourly
        private int TrendSide(Bars bars, ExponentialMovingAverage ema)
        {
            if (bars.Count < 60) return 0;
            double c = bars.ClosePrices.Last(1), e = ema.Result.Last(1);
            return c > e ? 1 : (c < e ? -1 : 0);
        }

        private void OnHourOpened(BarOpenedEventArgs args)
        {
            if (Hourly == HourlyMode.Off) return;
            var t = Server.Time;
            if (HourlyLondonNy && (t.Hour < 7 || t.Hour >= 17)) { lastHour = string.Format("{0:HH:mm} hour skipped: outside 07-17 UTC", t); return; }
            int dir = 0;
            int lastCandle = h1.ClosePrices.Last(1) > h1.OpenPrices.Last(1) ? 1 : (h1.ClosePrices.Last(1) < h1.OpenPrices.Last(1) ? -1 : 0);
            switch (Hourly)
            {
                case HourlyMode.Trend15m1h: { int a = TrendSide(m15, ema15), b = TrendSide(h1, ema60); dir = a == b ? a : 0; break; }
                case HourlyMode.Trend1h: dir = TrendSide(h1, ema60); break;
                case HourlyMode.LastCandle: dir = lastCandle; break;
                case HourlyMode.FadeLastCandle: dir = -lastCandle; break;
            }
            if (dir == 0) { lastHour = string.Format("{0:HH:mm} hour skipped: no clear direction", t); return; }
            int open = Positions.Count(p => p.Label == HourLabel && p.SymbolName == SymbolName);
            if (open >= MaxHourlyOpen) { lastHour = string.Format("{0:HH:mm} hour skipped: {1} hourly trades already open", t, open); return; }
            var block = Blocked();
            if (block != null) { lastHour = string.Format("{0:HH:mm} hour skipped: {1}", t, block); return; }
            double atr = atr60.Result.Last(1);
            if (double.IsNaN(atr) || atr <= 0) { lastHour = "hour skipped: ATR not ready"; return; }
            double stop = HourlyStopAtr * atr;
            string why;
            double units = Units(HourlyRisk, stop, out why);
            if (units <= 0) { lastHour = string.Format("{0:HH:mm} hour skipped: {1}", t, why); return; }
            var r = ExecuteMarketOrder(dir > 0 ? TradeType.Buy : TradeType.Sell, SymbolName, units, HourLabel, stop / Symbol.PipSize, stop * HourlyTp / Symbol.PipSize);
            lastHour = string.Format("{0:HH:mm} hour: {1} {2} units, SL {3:0.00} TP {4:0.00} ({5})", t, dir > 0 ? "BUY" : "SELL", units, stop, stop * HourlyTp,
                r.IsSuccessful ? "ok" : r.Error.ToString());
            Print("NewsCent: " + lastHour);
        }

        // ---------------- every second
        protected override void OnTimer()
        {
            if (Server.Time.Date != day) NewDay();
            if (NewsOn && Source == NewsSource.Calendar && Server.Time - calendarFetched > TimeSpan.FromHours(6)) FetchCalendar();
            var now = Server.Time;
            DateTime next = DateTime.MaxValue;
            if (NewsOn)
                foreach (var kv in Slots())
                {
                    var at = kv.Key.AddSeconds(-SecondsBefore);
                    if (now >= at && now < kv.Key.AddSeconds(30) && !placed.Contains(kv.Key)) { placed.Add(kv.Key); PlaceStraddle(kv.Key, kv.Value); }
                    if (kv.Key > now && kv.Key < next) next = kv.Key;
                }
            // cancel stale news orders (in case the broker ignores the expiry) and close trades held too long
            foreach (var o in PendingOrders.Where(o => o.Label == NewsLabel && o.SymbolName == SymbolName).ToList())
            {
                var created = placed.Where(p => p <= now.AddSeconds(SecondsBefore + 5)).DefaultIfEmpty(DateTime.MinValue).Max();
                if (created != DateTime.MinValue && now > created.AddMinutes(ExpireMin)) CancelPendingOrder(o);
            }
            foreach (var p in Positions.Where(p => p.SymbolName == SymbolName && (p.Label == NewsLabel || p.Label == HourLabel)).ToList())
            {
                int hold = p.Label == NewsLabel ? MaxHoldMin : HourlyMaxHoldMin;
                if ((now - p.EntryTime).TotalMinutes >= hold) ClosePosition(p);
            }
            var block = Blocked();
            status = block ?? "trading";
            string nextTxt = next == DateTime.MaxValue ? "-" : string.Format("{0:ddd HH:mm} UTC = {1:HH:mm} Pakistan", next, next.AddHours(5));
            Chart.DrawStaticText("nc", string.Format(
                "NewsCent  {0}  ({1})   status: {2}\nNext news: {3}   source: {4}\nLast news: {5}\nHourly ({6}): {7}\nToday closed: {8:0.00}   target {9}   loss limit {10}%",
                SymbolName, Account.Asset.Name, status, nextTxt,
                !NewsOn ? "off" : (Source == NewsSource.Calendar ? (calendarOk ? "calendar" : "fixed times (calendar unavailable)") : "fixed times"),
                lastNews, Hourly, lastHour, TodayClosed(), DailyTarget, DailyLossPct),
                VerticalAlignment.Top, HorizontalAlignment.Left, Color.White);
        }

        protected override void OnStop()
        {
            Chart.RemoveObject("nc");
        }
    }
}
