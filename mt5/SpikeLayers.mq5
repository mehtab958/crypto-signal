//+------------------------------------------------------------------+
//| SpikeLayers v1.0  -  Deriv MT5: Boom / Crash spike layers         |
//| Boom: buy layers (waits for the up-spike). Crash: sell layers.   |
//| A new layer every 5 minutes, each layer bigger (x1.5 default).   |
//| ALL layers close together when the total profit reaches the      |
//| target (a spike does that), or at the emergency stop.            |
//| Spikes have no memory: Boom/Crash 1000 spike on average every    |
//| 1,000 ticks (about 16.6 min), and gaps over 60-90 min happen     |
//| often. Growing layers lose big in those gaps. Demo first.        |
//+------------------------------------------------------------------+
#property copyright "SpikeLayers"
#property version   "1.00"
#property description "Deriv Boom/Crash: a layer every 5 minutes with growing lots, close all at the target (spike) or the emergency stop."
#property description "Spikes are random (memoryless). Demo first."

#include <Trade\Trade.mqh>

enum ENUM_SL_DIR { DIR_AUTO = 0, DIR_BUY = 1, DIR_SELL = 2 };

input ENUM_SL_DIR InpDir      = DIR_AUTO; // Direction (auto: Boom = buy, Crash = sell)
input int    InpLayerMin      = 5;        // A new layer every this many minutes while no spike
input double InpBaseLot       = 0.20;     // First layer lot (Boom/Crash 1000 minimum is 0.20)
input double InpMultiplier    = 1.5;      // Each layer = previous layer x this (1 = same lot)
input int    InpMaxLayers     = 8;        // Max layers per cycle
input double InpMaxLot        = 10.0;     // Never more than this per layer
input double InpTargetMoney   = 1.0;      // Close ALL when the layers together make this profit ($)
input double InpEmergencyPct  = 30.0;     // Close ALL if the layers lose this % of balance (0 = off)
input int    InpPauseMin      = 30;       // After an emergency close, wait this many minutes
input long   InpMagic         = 100010;   // Magic number

CTrade   trade;
int      g_dir = 0;
datetime g_lastLayer = 0, g_pauseUntil = 0;
string   g_status = "starting", g_last = "-";
int      g_cycles = 0, g_wins = 0, g_emerg = 0;
double   g_net = 0;

int OnInit()
  {
   string s = _Symbol; StringToUpper(s);
   if(InpDir == DIR_BUY) g_dir = 1;
   else if(InpDir == DIR_SELL) g_dir = -1;
   else if(StringFind(s, "BOOM") >= 0) g_dir = 1;
   else if(StringFind(s, "CRASH") >= 0) g_dir = -1;
   if(g_dir == 0) { Alert("SpikeLayers: put it on a Boom or Crash chart, or choose the direction in the settings."); return INIT_PARAMETERS_INCORRECT; }
   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("SpikeLayers: not a hedging account; layers will merge into one position (still works).");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(1000);
   EventSetTimer(1);
   Print("SpikeLayers started on ", _Symbol, ": ", g_dir > 0 ? "BUY" : "SELL", " layers every ", InpLayerMin, " min, x", InpMultiplier, ", max ", InpMaxLayers,
         ", close at +", InpTargetMoney, ", emergency ", InpEmergencyPct, "%");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }

int Layers(double &profit, double &lots, datetime &newest)
  {
   int n = 0; profit = 0; lots = 0; newest = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      lots += PositionGetDouble(POSITION_VOLUME);
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME); if(ot > newest) newest = ot;
      n++;
     }
   return n;
  }

void CloseAll(string why, double p)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) trade.PositionClose(t);
     }
   g_cycles++; g_net += p; if(p > 0) g_wins++;
   g_last = StringFormat("%s %s: closed all at %.2f", TimeToString(TimeCurrent(), TIME_SECONDS), why, p);
   Print("SpikeLayers: ", g_last);
  }

int StepDigits(double step) { int d = 0; while(d < 8 && MathAbs(step * MathPow(10, d) - MathRound(step * MathPow(10, d))) > 1e-7) d++; return d; }

double Norm(double lots)
  {
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   double v = MathFloor(lots / step + 1e-9) * step;
   v = MathMax(v, mn); v = MathMin(v, InpMaxLot); if(mx > 0) v = MathMin(v, mx);
   return NormalizeDouble(v, StepDigits(step));
  }

bool AddLayer(int n)
  {
   double lot = Norm(InpBaseLot * MathPow(InpMultiplier, n));
   bool ok = g_dir > 0 ? trade.Buy(lot, _Symbol, 0, 0, 0, StringFormat("SpikeLayers L%d", n + 1))
                       : trade.Sell(lot, _Symbol, 0, 0, 0, StringFormat("SpikeLayers L%d", n + 1));
   uint rc = trade.ResultRetcode();
   if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL))
     {
      g_lastLayer = TimeCurrent();
      g_last = StringFormat("%s layer %d: %s %.2f lots", TimeToString(TimeCurrent(), TIME_SECONDS), n + 1, g_dir > 0 ? "BUY" : "SELL", lot);
      Print("SpikeLayers: ", g_last);
      return true;
     }
   g_last = StringFormat("layer %d REFUSED: %s (%d)", n + 1, trade.ResultRetcodeDescription(), rc);
   Print("SpikeLayers: ", g_last);
   g_lastLayer = TimeCurrent();      // retry after the next interval, not every second
   return false;
  }

void Run()
  {
   double p, lots; datetime newest;
   int n = Layers(p, lots, newest);
   if(n > 0)
     {
      if(p >= InpTargetMoney) { CloseAll("TARGET (spike)", p); return; }
      double lim = AccountInfoDouble(ACCOUNT_BALANCE) * InpEmergencyPct / 100.0;
      if(InpEmergencyPct > 0 && p <= -lim) { CloseAll("EMERGENCY STOP", p); g_emerg++; g_pauseUntil = TimeCurrent() + InpPauseMin * 60; return; }
      if(g_lastLayer < newest) g_lastLayer = newest;
     }
   if(TimeCurrent() < g_pauseUntil) { g_status = StringFormat("pause after the emergency stop until %s", TimeToString(g_pauseUntil, TIME_MINUTES)); return; }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)) { g_status = "NOT TRADING: Algo Trading is off"; return; }
   if(n == 0) { AddLayer(0); g_status = "new cycle started"; return; }
   if(n >= InpMaxLayers) { g_status = StringFormat("all %d layers open, waiting for the spike / target / emergency stop", n); return; }
   if(TimeCurrent() - g_lastLayer >= InpLayerMin * 60) AddLayer(n);
   g_status = StringFormat("%d layer(s) open, next layer in %d s", n, (int)MathMax(0, InpLayerMin * 60 - (TimeCurrent() - g_lastLayer)));
  }

void OnTick() { Run(); }

void OnTimer()
  {
   Run();
   double p, lots; datetime newest;
   int n = Layers(p, lots, newest);
   double lim = AccountInfoDouble(ACCOUNT_BALANCE) * InpEmergencyPct / 100.0;
   Comment("SpikeLayers  ", _Symbol, "   ", g_dir > 0 ? "BUY layers (Boom)" : "SELL layers (Crash)", ", every ", InpLayerMin, " min, x", DoubleToString(InpMultiplier, 2), ", max ", InpMaxLayers, "\n",
           "Open: ", n, " layers, ", DoubleToString(lots, 2), " lots, P/L ", DoubleToString(p, 2), "   target +", DoubleToString(InpTargetMoney, 2),
           InpEmergencyPct > 0 ? StringFormat("   emergency -%.2f", lim) : "   no emergency stop", "\n",
           "Status: ", g_status, "\n",
           "Last: ", g_last, "\n",
           "Since start: ", g_cycles, " cycles, ", g_wins, " in profit, ", g_emerg, " emergency stops, net ", DoubleToString(g_net, 2));
  }
//+------------------------------------------------------------------+
