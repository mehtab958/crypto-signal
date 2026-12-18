//+------------------------------------------------------------------+
//|                                                 MinuteTriple.mq5 |
//|  Every minute: open a set of 3 trades. Each trade closes on its  |
//|  own at +$0.30 profit or -$0.70 loss. Continuous, no day limits. |
//+------------------------------------------------------------------+
#property copyright "MinuteTriple"
#property version   "1.00"
#property description "Every minute opens a set of trades (default 3). Each trade closes at +0.30 or -0.70 (account currency)."
#property description "Stop loss and take profit sit at the broker, so every trade closes even if MT5 is closed."
#include <Trade\Trade.mqh>

enum ENUM_MT_DIR
  {
   MT_TREND_BOTH = 0, // 15m and 1h trend agree (skips the minute otherwise)
   MT_TREND_1H   = 1, // 1-hour trend (close vs EMA 50)
   MT_LAST_1M    = 2, // Direction of the last 1-minute candle
   MT_ALTERNATE  = 3, // Buy set, then sell set, then buy set...
   MT_BUY_ONLY   = 4, // Buy only
   MT_SELL_ONLY  = 5  // Sell only
  };

input group "=== Trades ==="
input double InpLot          = 0.01;        // Lot per trade
input int    InpTradesPerSet = 3;           // Trades in each set
input int    InpEverySeconds = 60;          // Open a new set every ... seconds
input double InpTPMoney      = 0.30;        // Close each trade at this profit ($)
input double InpSLMoney      = 0.70;        // Close each trade at this loss ($)
input ENUM_MT_DIR InpDir     = MT_TREND_BOTH; // How to choose BUY or SELL
input int    InpEMA          = 50;          // EMA period for the trend modes

input group "=== Safety (all optional) ==="
input int    InpMaxOpen      = 0;           // Max open trades (0 = no limit; margin is always checked)
input int    InpMaxSpread    = 0;           // Max spread in points (0 = no limit)
input bool   InpFridayClose  = true;        // Close all and pause Friday 20:30 GMT (weekend gaps skip stops)
input long   InpMagic        = 303030;      // Magic number

CTrade   trade;
int      hE15 = INVALID_HANDLE, hE60 = INVALID_HANDLE;
datetime gLastSet = 0, gStart = 0;
int      gSets = 0, gAltDir = 1;
string   gWhy = "starting", gErr = "";
uint     gLastPanel = 0;

//+------------------------------------------------------------------+
int OnInit()
  {
   hE15 = iMA(_Symbol, PERIOD_M15, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   hE60 = iMA(_Symbol, PERIOD_H1, InpEMA, 0, MODE_EMA, PRICE_CLOSE);
   if(hE15 == INVALID_HANDLE || hE60 == INVALID_HANDLE) { Print("MinuteTriple: cannot create EMA"); return(INIT_FAILED); }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   gStart = TimeCurrent();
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
int CountOpen(double &pl)
  {
   int n = 0; pl = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++; pl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return(n);
  }

double EMAat(int h) { double a[1]; if(CopyBuffer(h, 0, 1, 1, a) != 1) return(0); return(a[0]); }
int TrendOf(int h, ENUM_TIMEFRAMES tf)
  {
   double e = EMAat(h), c = iClose(_Symbol, tf, 1);
   if(e <= 0 || c <= 0) return(0);
   return(c > e ? 1 : -1);
  }

int PickDirection(string &why)
  {
   switch(InpDir)
     {
      case MT_BUY_ONLY:  why = "buy only"; return(1);
      case MT_SELL_ONLY: why = "sell only"; return(-1);
      case MT_ALTERNATE: why = "alternate"; return(gAltDir);
      case MT_TREND_1H:
        {
         int t = TrendOf(hE60, PERIOD_H1);
         why = t > 0 ? "1h trend up" : (t < 0 ? "1h trend down" : "waiting for 1h data");
         return(t);
        }
      case MT_TREND_BOTH:
        {
         int a = TrendOf(hE15, PERIOD_M15), b = TrendOf(hE60, PERIOD_H1);
         if(a != 0 && a == b) { why = a > 0 ? "15m+1h trend up" : "15m+1h trend down"; return(a); }
         why = "skipping: 15m and 1h trends disagree"; return(0);
        }
      case MT_LAST_1M:
        {
         double o = iOpen(_Symbol, PERIOD_M1, 1), c = iClose(_Symbol, PERIOD_M1, 1);
         if(o <= 0) { why = "waiting for 1m data"; return(0); }
         why = c >= o ? "last 1m candle green" : "last 1m candle red";
         return(c >= o ? 1 : -1);
        }
     }
   return(0);
  }

bool FridayStop()
  {
   if(!InpFridayClose) return(false);
   MqlDateTime g; TimeToStruct(TimeGMT(), g);
   return(g.day_of_week == 5 && (g.hour > 20 || (g.hour == 20 && g.min >= 30)));
  }

void CloseAll(string why)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(!trade.PositionClose(t)) gErr = "close failed: " + trade.ResultRetcodeDescription();
     }
   Print("MinuteTriple: closed all (", why, ")");
  }

// backup: close any trade that is past its target (if the broker stop could not be set)
void CheckMoney()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      double m = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      bool hasStops = PositionGetDouble(POSITION_SL) > 0 && PositionGetDouble(POSITION_TP) > 0;
      if(!hasStops && (m >= InpTPMoney || m <= -InpSLMoney)) trade.PositionClose(t);
     }
  }

//+------------------------------------------------------------------+
void Work()
  {
   CheckMoney();
   if(FridayStop())
     {
      double pl; if(CountOpen(pl) > 0) CloseAll("Friday close");
      gWhy = "weekend pause (Friday close is on)"; Panel(false); return;
     }
   if(!(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED))) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; Panel(false); return; }
   if(TimeCurrent() - gLastSet < InpEverySeconds) { Panel(false); return; }
   if(!SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE)) { gWhy = "market closed"; Panel(false); return; }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpread > 0 && spr > InpMaxSpread) { gWhy = StringFormat("spread %d too wide", (int)spr); Panel(false); return; }
   double pl; int open = CountOpen(pl);
   if(InpMaxOpen > 0 && open + InpTradesPerSet > InpMaxOpen) { gWhy = "max open trades reached"; Panel(false); return; }

   string why; int dir = PickDirection(why);
   gLastSet = TimeCurrent();                 // one decision per period, even when it skips
   if(dir == 0) { gWhy = why; Panel(false); return; }

   double margin = 0;
   double price = dir > 0 ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, InpLot * InpTradesPerSet, price, margin)
      && margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     { gWhy = "not enough free margin for a new set"; Panel(false); return; }

   int ok = 0;
   for(int i = 0; i < InpTradesPerSet; i++) if(OpenOne(dir)) ok++;
   if(ok > 0) { gSets++; if(InpDir == MT_ALTERNATE) gAltDir = -gAltDir; }
   gWhy = StringFormat("opened %d %s (%s)", ok, dir > 0 ? "BUY" : "SELL", why);
   Panel(true);
  }

double PriceDistance(double money, bool profit)
  {
   double tv = SymbolInfoDouble(_Symbol, profit ? SYMBOL_TRADE_TICK_VALUE_PROFIT : SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tv <= 0) tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tv <= 0 || ts <= 0 || InpLot <= 0) return(0);
   return(money / (InpLot * tv / ts));
  }

bool OpenOne(int dir)
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double dsl = PriceDistance(InpSLMoney, false), dtp = PriceDistance(InpTPMoney, true);
   double lvl = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   double sl, tp;
   // the trade starts at minus the spread: TP and SL are measured from the opening price, so +0.30 / -0.70 is what you get
   if(dir > 0)
     {
      sl = ask - dsl; tp = ask + dtp;
      if(bid - sl < lvl) sl = bid - lvl;
      if(tp - bid < lvl) tp = bid + lvl;
     }
   else
     {
      sl = bid + dsl; tp = bid - dtp;
      if(sl - ask < lvl) sl = ask + lvl;
      if(ask - tp < lvl) tp = ask - lvl;
     }
   sl = NormalizeDouble(sl, _Digits); tp = NormalizeDouble(tp, _Digits);
   bool ok = dir > 0 ? trade.Buy(InpLot, _Symbol, ask, sl, tp, "MinuteTriple")
                     : trade.Sell(InpLot, _Symbol, bid, sl, tp, "MinuteTriple");
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
     {
      gErr = StringFormat("%s failed: %s", dir > 0 ? "BUY" : "SELL", trade.ResultRetcodeDescription());
      Print("MinuteTriple: ", gErr);
      return(false);
     }
   gErr = "";
   return(true);
  }

//+------------------------------------------------------------------+
void Panel(bool force)
  {
   uint now = GetTickCount();
   if(!force && now - gLastPanel < 1000) return;
   gLastPanel = now;
   int n = 0, w = 0, nT = 0, wT = 0; double tot = 0, today = 0;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   datetime dayStart = StructToTime(d);
   if(HistorySelect(gStart, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong dl = HistoryDealGetTicket(i);
         if(dl == 0 || HistoryDealGetInteger(dl, DEAL_MAGIC) != InpMagic || HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol) continue;
         double v = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) + HistoryDealGetDouble(dl, DEAL_COMMISSION);
         tot += v;
         bool out = HistoryDealGetInteger(dl, DEAL_ENTRY) == DEAL_ENTRY_OUT;
         if(out) { n++; if(v > 0) w++; }
         if((datetime)HistoryDealGetInteger(dl, DEAL_TIME) >= dayStart) { today += v; if(out) { nT++; if(v > 0) wT++; } }
        }
   double pl; int open = CountOpen(pl);
   string dirs[6] = {"15m+1h trend", "1h trend", "last 1m candle", "alternate", "buy only", "sell only"};
   string s = StringFormat("MinuteTriple v1.00 | %s | %d x %.2f lot every %ds | each closes +%.2f / -%.2f | side: %s\n",
                           _Symbol, InpTradesPerSet, InpLot, InpEverySeconds, InpTPMoney, InpSLMoney, dirs[(int)InpDir]);
   s += "Status: " + gWhy + "\n";
   if(gErr != "") s += "Last error: " + gErr + "\n";
   s += StringFormat("Open now: %d trades, %+.2f | Today: %d closed (%d won, %d lost) %+.2f | Since start: %d sets, %d closed (%d won), %+.2f\n",
                     open, pl, nT, wT, nT - wT, today, gSets, n, w, tot);
   Comment(s);
  }
//+------------------------------------------------------------------+
