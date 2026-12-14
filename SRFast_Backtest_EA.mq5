//+------------------------------------------------------------------+
//|  SRFast_Backtest_EA.mq5                                          |
//|  EA UJI untuk Strategy Tester: trading sinyal ◆ dari indikator   |
//|  SRFast_SND (port supportAndResistance.pine) dengan aturan        |
//|  playbook — sama dengan backtest Python (backtest_playbook.py):   |
//|    - entry di open candle setelah ◆ terkonfirmasi                |
//|    - SL di luar zona + SL_BufferATR x ATR14, TP = RR x risiko     |
//|    - satu posisi sekaligus, tutup paksa setelah MaxHoldBars       |
//|                                                                  |
//|  Butuh SRFast_SND.ex5 di MQL5\Indicators (versi dengan buffer     |
//|  tepi zona 7 & 8). Default MENOLAK trading di akun real.          |
//|                                                                  |
//|  Cek di tab Journal tester: baris "SRFast_SND init: ..." harus    |
//|  menulis bias/TF/skipNew sesuai input EA ini dan "alerts OFF".    |
//+------------------------------------------------------------------+
#property copyright   "snd"
#property version     "1.00"
#property description "EA uji: trading sinyal diamond SRFast_SND dengan aturan playbook. Default menolak akun real."

#property tester_indicator "SRFast_SND.ex5"   // ikut dikirim ke agent Strategy Tester

#include <Trade\Trade.mqh>

enum ENUM_EA_BIAS { EA_BIAS_EMA = 0, EA_BIAS_SMA = 1 };  // urutan sama dengan ENUM_SR_BIAS di indikator

input group "=== Indikator SRFast_SND ==="
input bool            UseBiasFilter = true;            // Filter bias MA
input ENUM_EA_BIAS    BiasType      = EA_BIAS_EMA;     // Tipe MA bias
input int             BiasLen       = 50;              // Panjang MA bias (default 50, sama dengan indikator)
input ENUM_TIMEFRAMES BiasTF        = PERIOD_CURRENT;  // TF bias (CURRENT = TF chart, M15 = aturan "M15 DECIDES")
input bool            SkipNewLevel  = true;            // Saring diamond palsu saat level baru

input group "=== Jenis sinyal ==="
input bool   TradeBuy  = true;   // Ambil sinyal BUY
input bool   TradeSell = true;   // Ambil sinyal SELL

input group "=== Filter tambahan ==="
input bool   UseSession       = false;  // Batasi jam entry
input int    SessionStartHour = 12;     // Jam server mulai (Exness = UTC; 12 = 19:00 WIB)
input int    SessionEndHour   = 18;     // Jam server selesai (18 = 01:00 WIB)
input double MaxSpreadPrice   = 0.50;   // Skip kalau spread > ini (harga)

input group "=== Risiko & exit ==="
input double RiskPercent      = 1.0;    // % balance per trade (0 = pakai FixedLot)
input double FixedLot         = 0.01;   // Lot tetap kalau RiskPercent = 0
input double SL_BufferATR     = 0.25;   // Buffer SL di luar zona (x ATR14)
input double RR               = 2.0;    // Target = RR x risiko
input int    MaxHoldBars      = 48;     // Tutup paksa setelah N bar (48 x M5 = 4 jam)
input bool   AllowRealAccount = false;  // Izinkan trading di akun REAL
input long   Magic            = 2026121001;

CTrade   trade;
int      hSR  = INVALID_HANDLE;
int      hATR = INVALID_HANDLE;
datetime lastSignalBar = 0;
int      nSignals = 0, nOpened = 0, nSkipped = 0;

//+------------------------------------------------------------------+
int OnInit()
{
   // Urutan parameter = urutan input di SRFast_SND (input group tidak dihitung).
   hSR = iCustom(_Symbol, _Period, "SRFast_SND",
                 true,             // AutoSettings
                 7,                // ManualLookback
                 2,                // ManualVolLen
                 1.0,              // ManualBoxWidth
                 true,             // ShowMA200
                 UseBiasFilter,    // UseBiasFilter
                 (int)BiasType,    // BiasType
                 BiasLen,          // BiasLen
                 BiasTF,           // BiasTF
                 SkipNewLevel,     // SkipNewLevel
                 false,            // EnableAlerts  (matikan di tester)
                 false,            // PushNotification
                 false);           // AlertContext
   hATR = iATR(_Symbol, _Period, 14);
   if(hSR == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("SRFast_Backtest_EA: gagal memuat SRFast_SND / ATR. Pastikan SRFast_SND.ex5 ada di MQL5\\Indicators.");
      return INIT_FAILED;
   }
   trade.SetExpertMagicNumber((ulong)Magic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   PrintFormat("SRFast_Backtest_EA selesai: sinyal %d | dibuka %d | dilewati (posisi masih terbuka/spread/filter) %d",
               nSignals, nOpened, nSkipped);
   if(hSR  != INVALID_HANDLE) IndicatorRelease(hSR);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
}

//+------------------------------------------------------------------+
void OnTick()
{
   static datetime lastBar = 0;
   datetime cur = iTime(_Symbol, _Period, 0);
   if(cur == 0 || cur == lastBar)
      return;
   lastBar = cur;

   CloseExpiredPositions();

   if(BarsCalculated(hSR) <= 0)
      return;

   // ◆ ditulis indikator di candle sentuhan (shift 2) saat candle shift 1 close.
   double buy[], sell[], zBuy[], zSell[], atr[];
   if(CopyBuffer(hSR, 0, 2, 1, buy)   != 1) return;
   if(CopyBuffer(hSR, 1, 2, 1, sell)  != 1) return;
   if(CopyBuffer(hSR, 7, 2, 1, zBuy)  != 1) return;
   if(CopyBuffer(hSR, 8, 2, 1, zSell) != 1) return;
   if(CopyBuffer(hATR, 0, 1, 1, atr)  != 1 || atr[0] <= 0) return;

   datetime sigBar = iTime(_Symbol, _Period, 2);
   if(sigBar == lastSignalBar)
      return;

   bool isBuy  = TradeBuy  && buy[0]  != EMPTY_VALUE && buy[0]  > 0 && zBuy[0]  != EMPTY_VALUE && zBuy[0]  > 0;
   bool isSell = TradeSell && sell[0] != EMPTY_VALUE && sell[0] > 0 && zSell[0] != EMPTY_VALUE && zSell[0] > 0;
   if(!isBuy && !isSell)
      return;
   lastSignalBar = sigBar;
   nSignals++;

   if(isBuy && isSell)        // jarang: dua arah di candle yang sama — lewati
   {
      nSkipped++;
      return;
   }
   if(!TradingAllowed() || HasOpenPosition())
   {
      nSkipped++;
      return;
   }
   if(UseSession)
   {
      MqlDateTime dt;
      TimeToStruct(cur, dt);
      if(!InSession(dt.hour)) { nSkipped++; return; }
   }

   double buf = SL_BufferATR * atr[0];
   bool ok = isBuy ? OpenTrade(true,  zBuy[0]  - buf)
                   : OpenTrade(false, zSell[0] + buf);
   if(ok) nOpened++;
   else   nSkipped++;
}

//+------------------------------------------------------------------+
bool OpenTrade(bool isBuy, double sl)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0 || ask - bid > MaxSpreadPrice)
      return false;

   double entry = isBuy ? ask : bid;
   double risk  = isBuy ? entry - sl : sl - entry;
   if(risk <= 0)
      return false;
   double minDist = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(risk < minDist)
      return false;

   double tp = isBuy ? entry + RR * risk : entry - RR * risk;
   sl = NormalizeDouble(sl, _Digits);
   tp = NormalizeDouble(tp, _Digits);

   double lots = CalcLots(risk);
   if(lots <= 0)
      return false;

   bool ok = isBuy ? trade.Buy(lots, _Symbol, 0.0, sl, tp, "SRFast BUY")
                   : trade.Sell(lots, _Symbol, 0.0, sl, tp, "SRFast SELL");
   if(!ok)
      PrintFormat("SRFast_Backtest_EA: order gagal, retcode %u (%s)", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   return ok;
}

double CalcLots(double risk)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lots;
   if(RiskPercent <= 0)
      lots = FixedLot;
   else
   {
      double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickVal <= 0 || tickSize <= 0)
         return 0;
      lots = AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0 / (risk / tickSize * tickVal);
   }
   lots = MathFloor(lots / step) * step;
   if(lots < vmin)
      return 0;   // lot minimum melebihi risiko yang diizinkan: lewati, jangan dipaksa
   return MathMin(lots, vmax);
}

//+------------------------------------------------------------------+
void CloseExpiredPositions()
{
   int maxSec = MaxHoldBars * PeriodSeconds(_Period);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != Magic) continue;
      if(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME) >= maxSec)
         trade.PositionClose(ticket);
   }
}

bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == Magic)
         return true;
   }
   return false;
}

bool TradingAllowed()
{
   if(MQLInfoInteger(MQL_TESTER))
      return true;
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !AllowRealAccount)
   {
      static bool warned = false;
      if(!warned)
      {
         Print("SRFast_Backtest_EA: akun REAL terdeteksi, EA tidak membuka posisi. Pakai Strategy Tester / akun demo.");
         warned = true;
      }
      return false;
   }
   return true;
}

bool InSession(int hour)
{
   if(SessionStartHour <= SessionEndHour)
      return hour >= SessionStartHour && hour < SessionEndHour;
   return hour >= SessionStartHour || hour < SessionEndHour;
}
//+------------------------------------------------------------------+
