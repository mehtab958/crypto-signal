//+------------------------------------------------------------------+
//| AsiaSweep.mq5 - DEMO ONLY unless you switch on "Allow real"      |
//| fxtrader317-style gold setup:                                    |
//|  1. Every day take the 1-minute candles of the first 15 minutes  |
//|     of the Asia session (default 00:00-00:15 UTC = 5:30-5:45 AM  |
//|     India, 5:00-5:15 AM Pakistan).                               |
//|  2. Build their volume profile -> POC, value area high (VAH) and |
//|     value area low (VAL) with 70% of the volume.                 |
//|  3. A 1-minute candle that sweeps above VAH and closes back      |
//|     below it -> SELL. Below VAL and closes back above -> BUY.    |
//|  4. Fixed TP / SL in pips (1 pip = 0.10 on gold).                |
//| 6-month test on real gold: roughly break-even after costs        |
//| (best -$12 per 0.01 lot), better in the last two months.         |
//+------------------------------------------------------------------+
#property copyright "AsiaSweep"
#property version   "1.00"
#property description "Asia-open 15-minute volume profile: trade sweeps of the value area high/low on gold."
#property description "Demo only unless 'Allow real account' is switched on."

#include <Trade\Trade.mqh>

input group "Asia range (UTC)"
input int    InpStartHour   = 0;      // Range start hour, UTC (0 = 5:30 AM India / 5:00 AM Pakistan)
input int    InpStartMinute = 0;      // Range start minute, UTC (30 = 5:30 AM Pakistan)
input int    InpRangeMin    = 15;     // Range length (minutes)
input double InpValueArea   = 70;     // Value area (% of the range's volume)
input double InpBin         = 0.10;   // Volume profile price step
input bool   InpUseTicks    = true;   // Build the profile from real ticks (off = from 1-minute candles)

input group "Trades"
input double InpTpPips      = 70;     // Take profit (pips)
input double InpSlPips      = 30;     // Stop loss (pips)
input double InpPip         = 0.10;   // Pip size (gold: 0.10)
input double InpLots        = 0.01;   // Lots per trade
input int    InpEndHour     = 16;     // No new trades after this UTC hour, and close what is still open
input bool   InpOnePerSide  = true;   // At most one buy and one sell per day
input int    InpMaxPerDay   = 2;      // Max trades per day
input double InpMaxSpread   = 0.50;   // Skip a signal if the spread is wider than this (price)

input group "Safety"
input bool   InpAllowReal   = false;  // Allow a REAL account (off = demo only)
input long   InpMagic       = 535353; // Magic number

CTrade   trade;
int      g_day = -1;
bool     g_ready = false;
double   g_vah = 0, g_val = 0, g_poc = 0;
bool     g_buyUsed = false, g_sellUsed = false;
int      g_trades = 0;
datetime g_lastBar = 0;
string   g_last = "waiting for today's range";
int      g_won = 0, g_lost = 0;
double   g_net = 0;

int Offset() { return (int)MathRound((double)(TimeCurrent() - TimeGMT()) / 1800.0) * 1800; }   // server - UTC

int OnInit()
  {
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowReal)
     {
      Print("AsiaSweep: this is a REAL account and 'Allow real account' is off. Not trading.");
      Alert("AsiaSweep: REAL account and 'Allow real account' is off. Switch it on in the inputs to trade real money.");
      return INIT_FAILED;
     }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   EventSetTimer(1);
   Print("AsiaSweep started on ", _Symbol, ": range ", StringFormat("%02d:%02d", InpStartHour, InpStartMinute), " UTC + ", InpRangeMin,
         " min, TP ", InpTpPips, " pips, SL ", InpSlPips, " pips, until ", InpEndHour, ":00 UTC");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   ObjectsDeleteAll(0, "AS_");
   Comment("");
  }

// ---- volume profile of the 15-minute Asia candle
// Ticks: every price change inside the candle is counted at its price (like the volume profile tool).
// Fallback: 1-minute candles, each candle's tick volume spread evenly over its high-low.
string g_method = "";
bool BuildProfile(datetime fromSrv, datetime toSrv, bool allowFallback)
  {
   double vol[];
   int b0 = 0, nb = 0;
   double tot = 0;
   bool done = false;
   if(InpUseTicks)
     {
      MqlTick tk[];
      int n = CopyTicksRange(_Symbol, tk, COPY_TICKS_INFO, (ulong)fromSrv * 1000, (ulong)toSrv * 1000 - 1);
      if(n >= 30)
        {
         double lo = DBL_MAX, hi = -DBL_MAX;
         for(int i = 0; i < n; i++) if(tk[i].bid > 0) { lo = MathMin(lo, tk[i].bid); hi = MathMax(hi, tk[i].bid); }
         b0 = (int)MathFloor(lo / InpBin); nb = (int)MathFloor(hi / InpBin) - b0 + 1;
         if(nb >= 1 && nb <= 20000)
           {
            ArrayResize(vol, nb); ArrayInitialize(vol, 0);
            for(int i = 0; i < n; i++)
              {
               if(tk[i].bid <= 0) continue;
               double w = tk[i].volume_real > 0 ? tk[i].volume_real : 1.0;
               vol[(int)MathFloor(tk[i].bid / InpBin) - b0] += w; tot += w;
              }
            done = tot > 0;
            g_method = StringFormat("ticks (%d)", n);
           }
        }
      else if(!allowFallback) return false;   // ticks may still be loading: try again next second
     }
   if(!done)
     {
      MqlRates r[];
      int n = CopyRates(_Symbol, PERIOD_M1, fromSrv, toSrv - 1, r);
      if(n < InpRangeMin * 0.6) return false;
      double lo = DBL_MAX, hi = -DBL_MAX;
      for(int i = 0; i < n; i++) { lo = MathMin(lo, r[i].low); hi = MathMax(hi, r[i].high); }
      b0 = (int)MathFloor(lo / InpBin); nb = (int)MathFloor(hi / InpBin) - b0 + 1;
      if(nb < 1 || nb > 20000) return false;
      ArrayResize(vol, nb); ArrayInitialize(vol, 0); tot = 0;
      for(int i = 0; i < n; i++)
        {
         int a = (int)MathFloor(r[i].low / InpBin) - b0, b = (int)MathFloor(r[i].high / InpBin) - b0;
         double v = (double)r[i].tick_volume / (b - a + 1);
         for(int k = a; k <= b; k++) { vol[k] += v; tot += v; }
        }
      g_method = "1-minute candles";
     }
   int poc = 0;
   for(int k = 1; k < nb; k++) if(vol[k] > vol[poc]) poc = k;
   int l = poc, h = poc; double acc = vol[poc];
   while(acc < InpValueArea / 100.0 * tot && (l > 0 || h < nb - 1))
     {
      double up = h < nb - 1 ? vol[h + 1] + (h + 2 < nb ? vol[h + 2] : 0) : -1;
      double dn = l > 0 ? vol[l - 1] + (l - 2 >= 0 ? vol[l - 2] : 0) : -1;
      if(up >= dn) { acc += up; h = MathMin(nb - 1, h + 2); }
      else { acc += dn; l = MathMax(0, l - 2); }
     }
   g_vah = (b0 + h + 1) * InpBin; g_val = (b0 + l) * InpBin; g_poc = (b0 + poc + 0.5) * InpBin;
   DrawLine("AS_VAH", g_vah, clrRed, "VAH"); DrawLine("AS_VAL", g_val, clrDodgerBlue, "VAL"); DrawLine("AS_POC", g_poc, clrGray, "POC");
   return true;
  }

void DrawLine(string name, double price, color c, string txt)
  {
   ObjectDelete(0, name);
   ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, c);
   ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DASH);
   ObjectSetString(0, name, OBJPROP_TEXT, txt);
  }

int OpenCount()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) c++;
     }
   return c;
  }

void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol)
         if(trade.PositionClose(t)) Print("AsiaSweep: closed (", why, ")");
     }
  }

void Open(int dir)
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask - bid > InpMaxSpread) { g_last = "signal skipped: spread too wide"; return; }
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price = dir > 0 ? ask : bid;
   double sl = NormalizeDouble(price - dir * InpSlPips * InpPip, digits), tp = NormalizeDouble(price + dir * InpTpPips * InpPip, digits);
   bool ok = dir > 0 ? trade.Buy(InpLots, _Symbol, 0, sl, tp, "AsiaSweep") : trade.Sell(InpLots, _Symbol, 0, sl, tp, "AsiaSweep");
   if(ok && trade.ResultRetcode() == TRADE_RETCODE_DONE)
     {
      g_trades++;
      if(dir > 0) g_buyUsed = true; else g_sellUsed = true;
      g_last = StringFormat("%s at %.2f (sweep of %s), SL %.2f, TP %.2f", dir > 0 ? "BUY" : "SELL", price, dir > 0 ? "VAL" : "VAH", sl, tp);
      Print("AsiaSweep: ", g_last);
     }
   else Print("AsiaSweep: order failed: ", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
  }

void OnTimer()
  {
   int off = Offset();
   datetime utc = TimeCurrent() - off;
   int day = (int)(utc / 86400);
   if(day != g_day) { g_day = day; g_ready = false; g_buyUsed = false; g_sellUsed = false; g_trades = 0; g_last = "waiting for today's range"; }
   datetime rs = (datetime)(day * 86400 + InpStartHour * 3600 + InpStartMinute * 60), re = rs + InpRangeMin * 60;
   datetime endT = (datetime)(day * 86400 + InpEndHour * 3600);
   // end of the trading window: close what is still open
   if(utc >= endT && OpenCount() > 0) CloseAll("end of the window");
   // build today's profile once the range is complete
   if(!g_ready && utc >= re + 5)
     {
      if(BuildProfile(rs + off, re + off, utc >= re + 60))
        {
         g_ready = true;
         g_last = StringFormat("range ready: VAH %.2f  VAL %.2f  POC %.2f  (from %s)", g_vah, g_val, g_poc, g_method);
         Print("AsiaSweep: ", g_last);
        }
     }
   // a newly closed 1-minute candle inside the window
   datetime t0 = iTime(_Symbol, PERIOD_M1, 0);
   if(g_ready && t0 != 0 && t0 != g_lastBar)
     {
      g_lastBar = t0;
      datetime barUtc = iTime(_Symbol, PERIOD_M1, 1) - off;
      if(barUtc >= re && utc < endT && OpenCount() == 0 && g_trades < InpMaxPerDay)
        {
         double h = iHigh(_Symbol, PERIOD_M1, 1), l = iLow(_Symbol, PERIOD_M1, 1), c = iClose(_Symbol, PERIOD_M1, 1);
         if(h > g_vah && c < g_vah && (!InpOnePerSide || !g_sellUsed)) Open(-1);
         else if(l < g_val && c > g_val && (!InpOnePerSide || !g_buyUsed)) Open(1);
        }
     }
   // stats from closed deals
   static datetime lastStats = 0;
   if(TimeCurrent() - lastStats >= 10)
     {
      lastStats = TimeCurrent();
      g_won = 0; g_lost = 0; g_net = 0;
      if(HistorySelect(0, TimeCurrent() + 60))
         for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
           {
            ulong d = HistoryDealGetTicket(i);
            if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
            double p = HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION) + HistoryDealGetDouble(d, DEAL_SWAP);
            g_net += p; if(p > 0) g_won++; else g_lost++;
           }
     }
   Comment("AsiaSweep  ", _Symbol, "   range ", StringFormat("%02d:%02d", InpStartHour, InpStartMinute), " UTC + ", InpRangeMin, " min",
           (AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL ? "   REAL ACCOUNT" : "   demo"), "\n",
           g_ready ? StringFormat("VAH %.2f   VAL %.2f   POC %.2f   (profile from %s)", g_vah, g_val, g_poc, g_method) : "range not ready yet", "\n",
           "Today: ", g_trades, " trades   |   ", g_last, "\n",
           "Since start: ", g_won, " won, ", g_lost, " lost, net ", DoubleToString(g_net, 2));
  }
//+------------------------------------------------------------------+
