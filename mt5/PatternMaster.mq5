//+------------------------------------------------------------------+
//|                                                PatternMaster.mq5 |
//|  All 28 MetaQuotes candle-pattern EAs in one Expert Advisor:     |
//|  7 patterns x 4 confirmations (CCI, MFI, RSI, Stochastic).       |
//+------------------------------------------------------------------+
#property copyright "PatternMaster"
#property version   "1.00"
#property description "7 candle patterns x 4 oscillators (CCI, MFI, RSI, Stochastic) = the 28 MetaQuotes pattern EAs in one."
#property description "EACH mode: every pattern+oscillator pair trades on its own, exactly like the 28 separate bots."
#property description "VOTE mode: one trade per pattern when enough oscillators agree."
#include <Trade\Trade.mqh>

enum ENUM_PM_MODE
  {
   PM_EACH = 0,   // Each pair on its own (like the 28 separate bots)
   PM_VOTE = 1    // One trade per pattern when enough oscillators agree
  };
enum ENUM_PM_STOP
  {
   PM_POINTS = 0, // Points (MetaQuotes original: 200 / 200)
   PM_PRICE  = 1, // Price distance (2.0 = $2 on gold)
   PM_ATR    = 2  // ATR multiple (works on any broker and symbol)
  };

input group "=== Patterns (turn each on/off) ==="
input bool InpBC = true;              // 3 Black Crows / 3 White Soldiers
input bool InpEN = true;              // Bearish / Bullish Engulfing
input bool InpHA = true;              // Bearish / Bullish Harami
input bool InpML = true;              // Bearish / Bullish Meeting Lines
input bool InpDC = true;              // Dark Cloud Cover / Piercing Line
input bool InpHM = true;              // Hanging Man / Hammer
input bool InpME = true;              // Evening / Morning Star and Doji
input bool InpRelaxGaps = false;      // Dark Cloud/Piercing without a price gap (gaps are rare on 24h markets)

input group "=== Confirmation oscillators ==="
input bool InpUseCCI = true;          // CCI  (buy < -50, sell > 50)
input bool InpUseMFI = true;          // MFI  (buy < 40,  sell > 60)
input bool InpUseRSI = true;          // RSI  (buy < 40,  sell > 60)
input bool InpUseSTO = true;          // Stochastic signal line (buy < 30, sell > 70)
input ENUM_PM_MODE InpMode = PM_EACH; // How to combine
input int  InpMinVotes = 1;           // VOTE mode: oscillators that must agree (0 = pattern alone)

input group "=== Indicator settings (MetaQuotes defaults) ==="
input int  InpAvgBody   = 12;         // Bars for the average candle body
input int  InpMAPeriod  = 5;          // Trend MA period
input int  InpCCIPeriod = 37;         // CCI period
input int  InpMFIPeriod = 37;         // MFI period
input int  InpRSIPeriod = 37;         // RSI period
input int  InpStochK    = 47;         // Stochastic %K
input int  InpStochD    = 9;          // Stochastic %D
input int  InpStochSlow = 13;         // Stochastic slowing
input ENUM_APPLIED_VOLUME InpVolume = VOLUME_TICK; // MFI volume

input group "=== Exits ==="
input uint   InpDuration     = 10;    // Close after this many bars (0 = off)
input bool   InpCloseBySignal = true; // Close when the oscillator gives its exit signal
input ENUM_PM_STOP InpStopMode = PM_ATR; // Stop loss / take profit type
input uint   InpSLPoints = 200;       // SL in points (Points mode)
input uint   InpTPPoints = 200;       // TP in points (Points mode)
input double InpSLPrice  = 2.0;       // SL price distance (Price mode)
input double InpTPPrice  = 2.0;       // TP price distance (Price mode)
input double InpSLATR    = 1.0;       // SL x ATR (ATR mode)
input double InpTPATR    = 1.0;       // TP x ATR (ATR mode)
input int    InpATRPeriod = 14;       // ATR period

input group "=== Money ==="
input double InpLot      = 0.01;      // Fixed lot
input double InpRiskPct  = 0.0;       // Risk % of balance per trade (0 = use fixed lot)
input int    InpMaxOpen  = 0;         // Max open trades of this EA (0 = no limit)
input int    InpMaxSpread = 0;        // Max spread in points (0 = no limit)
input uint   InpSlippage = 10;        // Slippage in points
input long   InpMagic    = 120000;    // Magic base (uses base+1 .. base+35)
input bool   InpDrawArrows = true;    // Draw arrows for the signals it trades

//--- tables
string PCODE[7] = {"BC", "EN", "HA", "ML", "DC", "HM", "ME"};
string ONAME[5] = {"CCI", "MFI", "RSI", "STO", "PAT"};
double BUYLT[4]  = {-50, 40, 40, 30};
double SELLGT[4] = { 50, 60, 60, 70};
double HILV[4]   = { 80, 70, 70, 80};
double LOLV[4]   = {-80, 30, 30, 20};

//--- handles
int hOsc[4], hMA = INVALID_HANDLE, hATR = INVALID_HANDLE;

//--- state of the last closed bar
MqlRates R[];
double   gAvg = 0, gMA2 = 0;
int      gSig[7];
string   gSigName[7];
double   gO1[4], gO2[4];
bool     gConfB[4], gConfS[4], gCloseL[4], gCloseS[4];
bool     gSkip[7][5];
bool     gUseP[7], gUseO[4];
datetime gLastBar = 0, gStart = 0;
string   gBarLine = "", gWhy = "", gLastErr = "";
uint     gLastPanel = 0;
int      gOpenedTotal = 0;

CTrade trade;

//+------------------------------------------------------------------+
int OnInit()
  {
   for(int o = 0; o < 4; o++) hOsc[o] = INVALID_HANDLE;
   hOsc[0] = iCCI(_Symbol, _Period, InpCCIPeriod, PRICE_CLOSE);
   hOsc[1] = iMFI(_Symbol, _Period, InpMFIPeriod, InpVolume);
   hOsc[2] = iRSI(_Symbol, _Period, InpRSIPeriod, PRICE_CLOSE);
   hOsc[3] = iStochastic(_Symbol, _Period, InpStochK, InpStochD, InpStochSlow, MODE_SMA, STO_LOWHIGH);
   hMA     = iMA(_Symbol, _Period, InpMAPeriod, 0, MODE_SMA, PRICE_CLOSE);
   hATR    = iATR(_Symbol, _Period, InpATRPeriod);
   for(int o = 0; o < 4; o++)
      if(hOsc[o] == INVALID_HANDLE) { Print("PatternMaster: cannot create ", ONAME[o]); return(INIT_FAILED); }
   if(hMA == INVALID_HANDLE || hATR == INVALID_HANDLE) { Print("PatternMaster: cannot create MA/ATR"); return(INIT_FAILED); }

   gUseP[0] = InpBC; gUseP[1] = InpEN; gUseP[2] = InpHA; gUseP[3] = InpML;
   gUseP[4] = InpDC; gUseP[5] = InpHM; gUseP[6] = InpME;
   gUseO[0] = InpUseCCI; gUseO[1] = InpUseMFI; gUseO[2] = InpUseRSI; gUseO[3] = InpUseSTO;

   trade.SetDeviationInPoints(InpSlippage);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.LogLevel(LOG_LEVEL_ERRORS);
   ArraySetAsSeries(R, true);
   gStart = TimeCurrent();
   gLastBar = iTime(_Symbol, _Period, 0);   // first trade decision on the NEXT new candle (no stale signals)
   Evaluate();                              // show the last closed candle on the panel now
   EventSetTimer(1);
   Panel(true);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   for(int o = 0; o < 4; o++) if(hOsc[o] != INVALID_HANDLE) IndicatorRelease(hOsc[o]);
   if(hMA != INVALID_HANDLE)  IndicatorRelease(hMA);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
   if(reason == REASON_REMOVE) ObjectsDeleteAll(0, "PM_");
   Comment("");
  }

void OnTimer() { Panel(false); }

//+------------------------------------------------------------------+
void OnTick()
  {
   datetime bar0 = iTime(_Symbol, _Period, 0);
   if(bar0 == 0) return;
   if(bar0 != gLastBar)
     {
      if(!Evaluate()) return;               // data not ready: try again next tick
      gLastBar = bar0;
      ManageExits();
      OpenSignals();
      Panel(true);
     }
   Panel(false);
  }

//+------------------------------------------------------------------+
double Buf(int h, int buffer, int shift)
  {
   double a[1];
   if(CopyBuffer(h, buffer, shift, 1, a) != 1) return(EMPTY_VALUE);
   return(a[0]);
  }
double Op(int i) { return(R[i].open);  }
double Cl(int i) { return(R[i].close); }
double Hi(int i) { return(R[i].high);  }
double Lo(int i) { return(R[i].low);   }
double Mid(int i)   { return((Hi(i) + Lo(i)) / 2.0); }
double MidOC(int i) { return((Op(i) + Cl(i)) / 2.0); }

//+------------------------------------------------------------------+
//| Read the last closed candle: patterns, oscillators, exit signals |
//+------------------------------------------------------------------+
bool Evaluate()
  {
   int need = InpAvgBody + 5;
   if(CopyRates(_Symbol, _Period, 0, need, R) < need) { gWhy = "waiting for price history"; return(false); }
   double s = 0;
   for(int i = 1; i <= InpAvgBody; i++) s += MathAbs(Op(i) - Cl(i));
   gAvg = s / InpAvgBody;
   gMA2 = Buf(hMA, 0, 2);
   if(gMA2 == EMPTY_VALUE) { gWhy = "waiting for indicators"; return(false); }

   for(int o = 0; o < 4; o++)
     {
      int b = (o == 3) ? SIGNAL_LINE : 0;
      gO1[o] = Buf(hOsc[o], b, 1);
      gO2[o] = Buf(hOsc[o], b, 2);
      if(gO1[o] == EMPTY_VALUE || gO2[o] == EMPTY_VALUE) { gWhy = "waiting for " + ONAME[o]; return(false); }
      gConfB[o]  = gO1[o] < BUYLT[o];
      gConfS[o]  = gO1[o] > SELLGT[o];
      gCloseL[o] = (gO1[o] < HILV[o] && gO2[o] > HILV[o]) || (gO1[o] < LOLV[o] && gO2[o] > LOLV[o]);
      gCloseS[o] = (gO1[o] > LOLV[o] && gO2[o] < LOLV[o]) || (gO1[o] > HILV[o] && gO2[o] < HILV[o]);
      if(gCloseS[o]) gCloseL[o] = false;    // as in the original EAs: the short-close check wins
     }
   for(int p = 0; p < 7; p++) { string nm = ""; gSig[p] = gUseP[p] ? Detect(p, nm) : 0; gSigName[p] = nm; }
   return(true);
  }

//+------------------------------------------------------------------+
//| The 7 patterns, same rules and order as the MetaQuotes EAs       |
//| (Piercing Line fixed: the original never trades it and instead   |
//|  buys on almost every candle because of a stray return(true))    |
//+------------------------------------------------------------------+
int Detect(int p, string &name)
  {
   double a = gAvg, ma = gMA2;
   switch(p)
     {
      case 0:
         if(Op(3) - Cl(3) > a && Op(2) - Cl(2) > a && Op(1) - Cl(1) > a && Mid(2) < Mid(3) && Mid(1) < Mid(2)) { name = "3 Black Crows"; return(-1); }
         if(Cl(3) - Op(3) > a && Cl(2) - Op(2) > a && Cl(1) - Op(1) > a && Mid(2) > Mid(3) && Mid(1) > Mid(2)) { name = "3 White Soldiers"; return(1); }
         break;
      case 1:
         if(Op(2) < Cl(2) && Op(1) - Cl(1) > a && Cl(1) < Op(2) && MidOC(2) > ma && Op(1) > Cl(2)) { name = "Bearish Engulfing"; return(-1); }
         if(Op(2) > Cl(2) && Cl(1) - Op(1) > a && Cl(1) > Op(2) && MidOC(2) < ma && Op(1) < Cl(2)) { name = "Bullish Engulfing"; return(1); }
         break;
      case 2:
         if(Cl(1) < Op(1) && Cl(2) - Op(2) > a && Cl(1) > Op(2) && Op(1) < Cl(2) && Mid(2) > ma) { name = "Bearish Harami"; return(-1); }
         if(Cl(1) > Op(1) && Op(2) - Cl(2) > a && Cl(1) < Op(2) && Op(1) > Cl(2) && Mid(2) < ma) { name = "Bullish Harami"; return(1); }
         break;
      case 3:
         if(Cl(2) - Op(2) > a && Op(1) - Cl(1) > a && MathAbs(Cl(1) - Cl(2)) < 0.1 * a) { name = "Bearish Meeting Lines"; return(-1); }
         if(Op(2) - Cl(2) > a && Cl(1) - Op(1) > a && MathAbs(Cl(1) - Cl(2)) < 0.1 * a) { name = "Bullish Meeting Lines"; return(1); }
         break;
      case 4:
        {
         bool gapUp = InpRelaxGaps ? (Op(1) >= Cl(2)) : (Op(1) > Hi(2));
         bool gapDn = InpRelaxGaps ? (Op(1) <= Cl(2)) : (Op(1) < Lo(2));
         if(Cl(2) - Op(2) > a && Cl(1) < Cl(2) && Cl(1) > Op(2) && MidOC(2) > ma && gapUp) { name = "Dark Cloud Cover"; return(-1); }
         if(Cl(1) - Op(1) > a && Op(2) - Cl(2) > a && Cl(1) > Cl(2) && Cl(1) < Op(2) && MidOC(2) < ma && gapDn) { name = "Piercing Line"; return(1); }
         break;
        }
      case 5:
        {
         bool bodyTop = MathMin(Op(1), Cl(1)) > Hi(1) - (Hi(1) - Lo(1)) / 3.0;
         if(Mid(1) > ma && bodyTop && Cl(1) > Cl(2) && Op(1) > Op(2)) { name = "Hanging Man"; return(-1); }
         if(Mid(1) < ma && bodyTop && Cl(1) < Cl(2) && Op(1) < Op(2)) { name = "Hammer"; return(1); }
         break;
        }
      case 6:
         if(Cl(3) - Op(3) > a && MathAbs(Cl(2) - Op(2)) < a * 0.1 && Cl(2) > Cl(3) && Op(2) > Op(3) && Op(1) < Cl(2) && Cl(1) < Cl(2)) { name = "Evening Doji"; return(-1); }
         if(Cl(3) - Op(3) > a && MathAbs(Cl(2) - Op(2)) < a * 0.5 && Cl(2) > Cl(3) && Op(2) > Op(3) && Cl(1) < MidOC(3)) { name = "Evening Star"; return(-1); }
         if(Op(3) - Cl(3) > a && MathAbs(Cl(2) - Op(2)) < a * 0.1 && Cl(2) < Cl(3) && Op(2) < Op(3) && Op(1) > Cl(2) && Cl(1) > Cl(2)) { name = "Morning Doji"; return(1); }
         if(Op(3) - Cl(3) > a && MathAbs(Cl(2) - Op(2)) < a * 0.5 && Cl(2) < Cl(3) && Op(2) < Op(3) && Cl(1) > MidOC(3)) { name = "Morning Star"; return(1); }
         break;
     }
   return(0);
  }

bool Confirms(int o, int dir) { return(dir > 0 ? gConfB[o] : gConfS[o]); }

//+------------------------------------------------------------------+
//| Positions: magic = base + 1 + pattern*5 + oscillator (4 = none)  |
//+------------------------------------------------------------------+
long MagicOf(int p, int o) { return(InpMagic + 1 + p * 5 + o); }
bool Decode(long magic, int &p, int &o)
  {
   long d = magic - InpMagic - 1;
   if(d < 0 || d >= 35) return(false);
   p = (int)(d / 5); o = (int)(d % 5);
   return(true);
  }
bool HasPos(int p, int o, int dir)        // o = -1: any oscillator
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int pp, oo;
      if(!Decode(PositionGetInteger(POSITION_MAGIC), pp, oo)) continue;
      if(pp != p || (o >= 0 && oo != o)) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if((dir > 0 && type == POSITION_TYPE_BUY) || (dir < 0 && type == POSITION_TYPE_SELL)) return(true);
     }
   return(false);
  }
int CountOurs(double &openPL)
  {
   int n = 0; openPL = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int pp, oo;
      if(!Decode(PositionGetInteger(POSITION_MAGIC), pp, oo)) continue;
      n++; openPL += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return(n);
  }

//+------------------------------------------------------------------+
//| Exits: time limit and oscillator exit signal (as the originals)  |
//+------------------------------------------------------------------+
void ManageExits()
  {
   for(int p = 0; p < 7; p++) for(int o = 0; o < 5; o++) gSkip[p][o] = false;
   // a pair that has a fresh confirmed signal skips its exit check this candle (original behaviour)
   for(int p = 0; p < 7; p++)
     {
      if(gSig[p] == 0) continue;
      int votes = 0;
      for(int o = 0; o < 4; o++) if(gUseO[o] && Confirms(o, gSig[p])) votes++;
      for(int o = 0; o < 4; o++)
        {
         if(InpMode == PM_EACH && gUseO[o] && Confirms(o, gSig[p])) gSkip[p][o] = true;
         if(InpMode == PM_VOTE && votes >= InpMinVotes) gSkip[p][o] = true;
        }
      if(InpMode == PM_VOTE && votes >= InpMinVotes) gSkip[p][4] = true;
     }
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      int p, o;
      if(!Decode(PositionGetInteger(POSITION_MAGIC), p, o)) continue;
      long type = PositionGetInteger(POSITION_TYPE);
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
      string why = "";
      if(InpDuration > 0 && iBarShift(_Symbol, _Period, ot) >= (int)InpDuration) why = "time (" + (string)InpDuration + " bars)";
      else if(InpCloseBySignal && o < 4 && !gSkip[p][o])
        {
         if(type == POSITION_TYPE_BUY && gCloseL[o])  why = ONAME[o] + " exit signal";
         if(type == POSITION_TYPE_SELL && gCloseS[o]) why = ONAME[o] + " exit signal";
        }
      if(why != "")
        {
         if(trade.PositionClose(t, InpSlippage)) PrintFormat("PatternMaster: closed #%I64u %s-%s by %s", t, PCODE[p], ONAME[o], why);
         else gLastErr = "close failed: " + trade.ResultRetcodeDescription();
        }
     }
  }

//+------------------------------------------------------------------+
//| Entries                                                          |
//+------------------------------------------------------------------+
void OpenSignals()
  {
   bool algo = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) && MQLInfoInteger(MQL_TRADE_ALLOWED);
   gBarLine = ""; gWhy = "";
   int opened = 0, found = 0;
   for(int p = 0; p < 7; p++)
     {
      if(gSig[p] == 0) continue;
      found++;
      int dir = gSig[p];
      string conf = "", noconf = "";
      int votes = 0, lead = -1;
      for(int o = 0; o < 4; o++)
        {
         if(!gUseO[o]) continue;
         if(Confirms(o, dir)) { votes++; if(lead < 0) lead = o; conf += (conf == "" ? "" : ",") + ONAME[o]; }
         else noconf += StringFormat("%s%s %.0f", noconf == "" ? "" : ", ", ONAME[o], gO1[o]);
        }
      string side = dir > 0 ? "BUY" : "SELL";
      gBarLine += StringFormat("%s %s: %s\n", gSigName[p], side,
                               votes > 0 ? "confirmed by " + conf : "no oscillator agreed (" + noconf + ")");
      if(!algo) { gWhy = "Algo Trading is OFF - press the Algo Trading button"; continue; }
      if(InpMode == PM_EACH)
        {
         for(int o = 0; o < 4; o++)
           {
            if(!gUseO[o] || !Confirms(o, dir)) continue;
            if(HasPos(p, o, dir)) continue;        // one position per direction per pair, like the originals
            if(OpenTrade(p, o, dir)) opened++;
           }
        }
      else if(votes >= InpMinVotes && !HasPos(p, -1, dir))
        {
         if(OpenTrade(p, lead >= 0 ? lead : 4, dir)) opened++;
        }
     }
   if(found == 0) gWhy = "no pattern on the last candle (checked once per new candle)";
   else if(gWhy == "" && opened == 0) gWhy = "pattern found but not traded (no confirmation, already open, or a limit)";
   else if(opened > 0) gWhy = StringFormat("opened %d trade(s) on this candle", opened);
  }

double LotFor(double sld)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot = InpLot;
   if(InpRiskPct > 0 && sld > 0)
     {
      double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tv > 0 && ts > 0)
        {
         double perLot = sld / ts * tv;
         lot = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0 / perLot;
        }
     }
   if(step > 0) lot = MathFloor(lot / step + 1e-9) * step;
   lot = MathMax(mn, MathMin(mx, lot));
   return(NormalizeDouble(lot, 2));
  }

bool OpenTrade(int p, int o, int dir)
  {
   double pl;
   if(InpMaxOpen > 0 && CountOurs(pl) >= InpMaxOpen) { gWhy = "max open trades reached"; return(false); }
   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpread > 0 && spr > InpMaxSpread) { gWhy = StringFormat("spread %d > max %d", (int)spr, InpMaxSpread); return(false); }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double pt = _Point, spread = ask - bid;
   double sld = 0, tpd = 0;
   if(InpStopMode == PM_POINTS)
     {
      sld = InpSLPoints * pt; tpd = InpTPPoints * pt;
      if(sld > 0 && spread >= sld) sld = spread;     // as in the originals
      if(tpd > 0 && spread >= tpd) tpd = spread;
     }
   else if(InpStopMode == PM_PRICE) { sld = InpSLPrice; tpd = InpTPPrice; }
   else
     {
      double atr = Buf(hATR, 0, 1);
      if(atr == EMPTY_VALUE || atr <= 0) { gWhy = "ATR not ready"; return(false); }
      sld = InpSLATR * atr; tpd = InpTPATR * atr;
     }
   double minDist = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + spread;
   if(sld > 0 && sld < minDist) sld = minDist;
   if(tpd > 0 && tpd < minDist) tpd = minDist;

   int dg = _Digits;
   double lot = LotFor(sld);
   string cmt = "PM " + PCODE[p] + "-" + ONAME[o];
   trade.SetExpertMagicNumber(MagicOf(p, o));
   bool ok;
   if(dir > 0)
     {
      double sl = sld > 0 ? NormalizeDouble(ask - sld, dg) : 0, tp = tpd > 0 ? NormalizeDouble(ask + tpd, dg) : 0;
      ok = trade.Buy(lot, _Symbol, ask, sl, tp, cmt);
     }
   else
     {
      double sl = sld > 0 ? NormalizeDouble(bid + sld, dg) : 0, tp = tpd > 0 ? NormalizeDouble(bid - tpd, dg) : 0;
      ok = trade.Sell(lot, _Symbol, bid, sl, tp, cmt);
     }
   if(!ok || (trade.ResultRetcode() != TRADE_RETCODE_DONE && trade.ResultRetcode() != TRADE_RETCODE_PLACED))
     {
      gLastErr = StringFormat("%s %s failed: %s", dir > 0 ? "BUY" : "SELL", cmt, trade.ResultRetcodeDescription());
      Print("PatternMaster: ", gLastErr);
      return(false);
     }
   gOpenedTotal++;
   PrintFormat("PatternMaster: %s %.2f %s (%s, confirmed by %s)", dir > 0 ? "BUY" : "SELL", lot, _Symbol, gSigName[p], ONAME[o]);
   if(InpDrawArrows) Arrow(p, o, dir);
   return(true);
  }

void Arrow(int p, int o, int dir)
  {
   string nm = StringFormat("PM_%I64d_%d_%d", (long)R[1].time, p, o);
   double price = dir > 0 ? R[1].low : R[1].high;
   if(ObjectFind(0, nm) < 0)
     {
      ObjectCreate(0, nm, dir > 0 ? OBJ_ARROW_BUY : OBJ_ARROW_SELL, 0, R[1].time, price);
      ObjectSetString(0, nm, OBJPROP_TOOLTIP, gSigName[p] + " + " + ONAME[o]);
     }
   string tx = StringFormat("PM_T_%I64d_%d", (long)R[1].time, p);
   if(ObjectFind(0, tx) < 0)
     {
      ObjectCreate(0, tx, OBJ_TEXT, 0, R[1].time, price);
      ObjectSetString(0, tx, OBJPROP_TEXT, PCODE[p]);
      ObjectSetInteger(0, tx, OBJPROP_COLOR, dir > 0 ? clrLime : clrRed);
      ObjectSetInteger(0, tx, OBJPROP_FONTSIZE, 8);
      ObjectSetInteger(0, tx, OBJPROP_ANCHOR, dir > 0 ? ANCHOR_UPPER : ANCHOR_LOWER);
     }
  }

//+------------------------------------------------------------------+
//| Panel                                                            |
//+------------------------------------------------------------------+
void Panel(bool force)
  {
   uint now = GetTickCount();
   if(!force && now - gLastPanel < 1000) return;
   gLastPanel = now;

   double openPL; int nOpen = CountOurs(openPL);
   double perP[7]; int cntP[7];
   for(int p = 0; p < 7; p++) { perP[p] = 0; cntP[p] = 0; }
   double tot = 0, today = 0; int nTot = 0, nToday = 0;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0;
   datetime dayStart = StructToTime(d);
   if(HistorySelect(gStart, TimeCurrent() + 60))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         ulong dl = HistoryDealGetTicket(i);
         if(dl == 0 || HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol) continue;
         if(HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
         int p, o;
         if(!Decode(HistoryDealGetInteger(dl, DEAL_MAGIC), p, o)) continue;
         double v = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_COMMISSION) + HistoryDealGetDouble(dl, DEAL_SWAP);
         perP[p] += v; cntP[p]++; tot += v; nTot++;
         if((datetime)HistoryDealGetInteger(dl, DEAL_TIME) >= dayStart) { today += v; nToday++; }
        }

   string stop = InpStopMode == PM_POINTS ? StringFormat("%d/%d points", InpSLPoints, InpTPPoints)
               : InpStopMode == PM_PRICE  ? StringFormat("%.2f/%.2f price", InpSLPrice, InpTPPrice)
               : StringFormat("%.1f/%.1f x ATR", InpSLATR, InpTPATR);
   string mode = InpMode == PM_EACH ? "EACH pair (28 bots)" : StringFormat("VOTE (>= %d oscillators)", InpMinVotes);
   int left = (int)(iTime(_Symbol, _Period, 0) + PeriodSeconds(_Period) - TimeCurrent());
   if(left < 0) left = 0;
   string s = StringFormat("PatternMaster v1.00 | %s %s | %s | SL/TP %s | lot %s | close after %d bars\n",
                           _Symbol, EnumToString(_Period), mode, stop,
                           InpRiskPct > 0 ? StringFormat("%.1f%% risk", InpRiskPct) : DoubleToString(InpLot, 2), InpDuration);
   s += StringFormat("Oscillators: CCI %.0f | MFI %.0f | RSI %.0f | Stoch %.0f      next candle in %d:%02d\n",
                     gO1[0], gO1[1], gO1[2], gO1[3], left / 60, left % 60);
   string bl = gBarLine;
   if(bl == "")
     {
      for(int p = 0; p < 7; p++) if(gSig[p] != 0) bl += gSigName[p] + (gSig[p] > 0 ? " BUY\n" : " SELL\n");
      if(bl == "") bl = "no pattern on the last closed candle\n";
     }
   s += "Last candle: " + bl;
   s += "Status: " + gWhy + "\n";
   if(gLastErr != "") s += "Last error: " + gLastErr + "\n";
   s += StringFormat("Open: %d trades, P/L %+.2f | Today: %+.2f (%d closed) | Since start: %+.2f (%d closed)\n",
                     nOpen, openPL, today, nToday, tot, nTot);
   string pp = "";
   for(int p = 0; p < 7; p++) if(cntP[p] > 0) pp += StringFormat("%s %+.2f (%d)  ", PCODE[p], perP[p], cntP[p]);
   if(pp != "") s += "By pattern: " + pp + "\n";
   Comment(s);
  }
//+------------------------------------------------------------------+
