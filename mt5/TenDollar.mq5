//+------------------------------------------------------------------+
//|                                                    TenDollar.mq5 |
//|  One trade at a time. Close at +$10 profit or -$10 loss, then    |
//|  open the next one. Unlimited trades, lot 0.03 by default.       |
//+------------------------------------------------------------------+
#property copyright "TenDollar"
#property version   "1.00"
#property description "One trade at a time: closes at +$10 or -$10 (account currency), then opens the next trade."
#property description "Stop loss and take profit are also placed at the broker, so they work even if MT5 is closed."
#include <Trade\Trade.mqh>

enum ENUM_TD_DIR
  {
   TD_TREND_1H   = 0, // 1-hour trend (close vs EMA 50)
   TD_TREND_BOTH = 1, // 15m and 1h trend must agree (waits otherwise)
   TD_LAST_CANDLE = 2,// Direction of the last closed candle (timeframe below)
   TD_FLIP_LOSS  = 3, // Same side after a win, other side after a loss
   TD_BUY_ONLY   = 4, // Buy only
   TD_SELL_ONLY  = 5  // Sell only
  };

input group "=== Trade ==="
input double InpLot        = 0.03;          // Lot size
input double InpProfitUSD  = 10.0;          // Close at this profit ($)
input double InpLossUSD    = 10.0;          // Close at this loss ($)
input ENUM_TD_DIR InpDir   = TD_TREND_BOTH; // How to choose BUY or SELL
input ENUM_TIMEFRAMES InpCandleTF = PERIOD_M15; // Timeframe for "last closed candle"
input int    InpEMA        = 50;            // EMA period for the trend modes
input bool   InpBrokerStops = true;         // Also place SL/TP at the broker
input int    InpWaitSeconds = 0;            // Pause between trades (seconds)

input group "=== Safety (all optional) ==="
input int    InpMaxSpread   = 0;            // Max spread in points (0 = no limit)
input bool   InpFridayClose = true;         // Close and pause Friday 20:30 GMT (weekend gaps can skip the $10 stop)
input int    InpStartHourGMT = 0;           // Trade from this hour GMT (0 and 24 = all day)
input int    InpEndHourGMT   = 24;          // ...until this hour GMT
input double InpDailyLossStop = 0;          // Stop for the day after this loss ($, 0 = never)
input long   InpMagic       = 101010;       // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE, hE60 = INVALID_HANDLE;
datetime gLastClose = 0, gLastTry = 0, gStart = 0;
int      gLastDir = 0;
bool     gLastWin = true;
string   gWhy = "", gErr = "";
uint     gLastPanel = 0;

//+------------------------------------------------------------------+
int OnInit()
  {
   hE15 = iMA(_Symbol, PERIOD_M15, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   hE60 = iMA(_Symbol, PERIOD_H1, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   if(hE15 == INVALID_HANDLE || hE60 == INVALID_HANDLE) { Print("TenDollar: cannot create EMA"); return(INIT_FAILED); }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   gStart = TimeCurrent();
   LoadLastResult();
   if(gLastClose == 0) gLastClose = gStart;   // only look at new history from now on
   EventSetTimer(1);
   Panel(true);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   IndicatorRelease(hE15); IndicatorRelease(hE60);
   Comment("");
  }

void OnTimer() { Work(); }
void OnTick()  { Work(); }

//+------------------------------------------------------------------+
ulong OurTicket(double &money)
  {
   money = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      money = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + EntryCommission(PositionGetInteger(POSITION_IDENTIFIER));
      return(t);
     }
   return(0);
  }

double EntryCommission(long posId)
  {
   double c = 0;
   if(HistorySelectByPosition(posId))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d > 0) c += HistoryDealGetDouble(d, DEAL_COMMISSION);
        }
   return(c);
  }

void LoadLastResult()
  {
   if(!HistorySelect(TimeCurrent() - 30 * 86400, TimeCurrent() + 60)) return;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      double v = HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
      gLastWin = v > 0;
      // the closing deal of a BUY is a SELL deal
      gLastDir = HistoryDealGetInteger(d, DEAL_TYPE) == DEAL_TYPE_SELL ? 1 : -1;
      gLastClose = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
      return;
     }
  }

double EMAat(int h, int shift) { double a[1]; if(CopyBuffer(h, 0, shift, 1, a) != 1) return(0); return(a[0]); }

int TrendOf(int h, ENUM_TIMEFRAMES tf)
  {
   double e = EMAat(h, 1), c = iClose(_Symbol, tf, 1);
   if(e <= 0 || c <= 0) return(0);
   return(c > e ? 1 : -1);
  }

int PickDirection(string &why)
  {
   switch(InpDir)
     {
      case TD_BUY_ONLY:  why = "buy only"; return(1);
      case TD_SELL_ONLY: why = "sell only"; return(-1);
      case TD_TREND_1H:
        {
         int t = TrendOf(hE60, PERIOD_H1);
         why = t > 0 ? "1h trend up" : (t < 0 ? "1h trend down" : "waiting for 1h data");
         return(t);
        }
      case TD_TREND_BOTH:
        {
         int a = TrendOf(hE15, PERIOD_M15), b = TrendOf(hE60, PERIOD_H1);
         if(a != 0 && a == b) { why = a > 0 ? "15m and 1h trend up" : "15m and 1h trend down"; return(a); }
         why = "waiting: 15m and 1h trends disagree"; return(0);
        }
      case TD_LAST_CANDLE:
        {
         double o = iOpen(_Symbol, InpCandleTF, 1), c = iClose(_Symbol, InpCandleTF, 1);
         if(o <= 0) { why = "waiting for candle data"; return(0); }
         why = "last " + StringSubstr(EnumToString(InpCandleTF), 7) + (c >= o ? " candle green" : " candle red");
         return(c >= o ? 1 : -1);
        }
      case TD_FLIP_LOSS:
        {
         if(gLastDir == 0) { why = "first trade: 1h trend"; int t = TrendOf(hE60, PERIOD_H1); return(t == 0 ? 1 : t); }
         why = gLastWin ? "last trade won: same side" : "last trade lost: other side";
         return(gLastWin ? gLastDir : -gLastDir);
        }
     }
   return(0);
  }

double TodayPL(int &n)
  {
   n = 0; double s = 0;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   if(!HistorySelect(StructToTime(d), TimeCurrent() + 60)) return(0);
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong dl = HistoryDealGetTicket(i);
      if(dl == 0 || HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol) continue;
      s += HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) + HistoryDealGetDouble(dl, DEAL_COMMISSION);
      if(HistoryDealGetInteger(dl, DEAL_ENTRY) == DEAL_ENTRY_OUT) n++;
     }
   return(s);
  }

bool FridayStop()
  {
   if(!InpFridayClose) return(false);
   MqlDateTime g; TimeToStruct(TimeGMT(), g);
   return(g.day_of_week == 5 && (g.hour > 20 || (g.hour == 20 && g.min >= 30)));
  }

bool InHours()
  {
   if(InpStartHourGMT <= 0 && InpEndHourGMT >= 24) return(true);
   MqlDateTime g; TimeToStruct(TimeGMT(), g);
   if(InpStartHourGMT <= InpEndHourGMT) return(g.hour >= InpStartHourGMT && g.hour < InpEndHourGMT);
   return(g.hour >= InpStartHourGMT || g.hour < InpEndHourGMT);
  }

//+------------------------------------------------------------------+
void Work()
  {
   double money;
   ulong t = OurTicket(money);
   if(t > 0)
     {
      string why = "";
      if(money >= InpProfitUSD) why = StringFormat("profit %+.2f", money);
      else if(money <= -InpLossUSD) why = StringFormat("loss %+.2f", money);
      else if(FridayStop()) why = "Friday close before the weekend";
      if(why != "")
        {
         long type = PositionGetInteger(POSITION_TYPE);
         if(trade.PositionClose(t))
           {
            gLastDir = type == POSITION_TYPE_BUY ? 1 : -1; gLastWin = money > 0; gLastClose = TimeCurrent();
            PrintFormat("TenDollar: closed #%I64u (%s)", t, why);
           }
         else gErr = "close failed: " + trade.ResultRetcodeDescription();
        }
      else gWhy = StringFormat("trade open: %+.2f (closes at %+.2f or %+.2f)", money, InpProfitUSD, -InpLossUSD);
      Panel(false);
      return;
     }

   // a trade closed by the broker's SL/TP: pick up its result
   if(HistorySelect(gLastClose + 1, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
         if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
         gLastWin = HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_COMMISSION) > 0;
         gLastDir = HistoryDealGetInteger(d, DEAL_TYPE) == DEAL_TYPE_SELL ? 1 : -1;
         gLastClose = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
         break;
        }

   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(false); return; }
   if(FridayStop()) { gWhy = "weekend pause (Friday close is on)"; Panel(false); return; }
   if(!InHours()) { gWhy = "outside trading hours"; Panel(false); return; }
   int nd; double today = TodayPL(nd);
   if(InpDailyLossStop > 0 && today <= -InpDailyLossStop) { gWhy = StringFormat("daily loss stop reached (%.2f)", today); Panel(false); return; }
   if(TimeCurrent() - gLastClose < InpWaitSeconds) { gWhy = "pause between trades"; Panel(false); return; }
   if(TimeCurrent() - gLastTry < 3) return;                       // avoid double orders while one is in flight
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpread > 0 && spr > InpMaxSpread) { gWhy = StringFormat("spread %d too wide", (int)spr); Panel(false); return; }

   string why;
   int dir = PickDirection(why);
   if(dir == 0) { gWhy = why; Panel(false); return; }
   gLastTry = TimeCurrent();
   OpenTrade(dir, why);
   Panel(true);
  }

double PriceDistance(double usd, bool profit)
  {
   double tv = SymbolInfoDouble(_Symbol, profit ? SYMBOL_TRADE_TICK_VALUE_PROFIT : SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0 || InpLot <= 0) return(0);
   return(usd / (InpLot * tv / ts));
  }

void OpenTrade(int dir, string why)
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl = 0, tp = 0;
   if(InpBrokerStops)
     {
      double dl = PriceDistance(InpLossUSD, false), dp = PriceDistance(InpProfitUSD, true);
      double minD = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 2) * _Point;
      if(dl > 0 && dl < minD) dl = minD;
      if(dp > 0 && dp < minD) dp = minD;
      // a tiny extra room so the $ check above normally closes first at exactly the target
      if(dir > 0) { sl = dl > 0 ? NormalizeDouble(ask - dl * 1.02, _Digits) : 0; tp = dp > 0 ? NormalizeDouble(ask + dp * 1.02, _Digits) : 0; }
      else        { sl = dl > 0 ? NormalizeDouble(bid + dl * 1.02, _Digits) : 0; tp = dp > 0 ? NormalizeDouble(bid - dp * 1.02, _Digits) : 0; }
     }
   bool ok = dir > 0 ? trade.Buy(InpLot, _Symbol, ask, sl, tp, "TenDollar")
                     : trade.Sell(InpLot, _Symbol, bid, sl, tp, "TenDollar");
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
     {
      gErr = StringFormat("%s failed: %s", dir > 0 ? "BUY" : "SELL", trade.ResultRetcodeDescription());
      Print("TenDollar: ", gErr);
      return;
     }
   gErr = "";
   PrintFormat("TenDollar: %s %.2f %s (%s)", dir > 0 ? "BUY" : "SELL", InpLot, _Symbol, why);
  }

//+------------------------------------------------------------------+
void Panel(bool force)
  {
   uint now = GetTickCount();
   if(!force && now - gLastPanel < 1000) return;
   gLastPanel = now;
   int n = 0, w = 0; double tot = 0;
   if(HistorySelect(gStart, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong d = HistoryDealGetTicket(i);
         if(d == 0 || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
         double v = HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
         tot += v;
         if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_OUT) { n++; if(v > 0) w++; }
        }
   int nd; double today = TodayPL(nd);
   string dirs[6] = {"1h trend", "15m+1h trend", "last candle", "flip after loss", "buy only", "sell only"};
   string s = StringFormat("TenDollar v1.00 | %s | lot %.2f | close at +%.2f / -%.2f | side: %s\n",
                           _Symbol, InpLot, InpProfitUSD, InpLossUSD, dirs[(int)InpDir]);
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Since start: %d trades, %d won, %d lost, net %+.2f | Today: %d trades, %+.2f\n", n, w, n - w, tot, nd, today);
   Comment(s);
  }
//+------------------------------------------------------------------+
