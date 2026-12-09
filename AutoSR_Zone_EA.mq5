//+------------------------------------------------------------------+
//|  AutoSR_Zone_EA.mq5                                              |
//|  EA UJI: entry saat candle M5 menolak zona swing M15             |
//|  (zona sama dengan indikator AutoSR_MultiTF_SND), searah EMA200 M15.|
//|                                                                  |
//|  Dibuat untuk Strategy Tester / akun demo. Secara default EA     |
//|  MENOLAK trading di akun real (AllowRealAccount = false).         |
//|                                                                  |
//|  Aturan:                                                         |
//|   - Zona: swing high/low ZoneTF (default M15), bar sudah close,  |
//|     tebal = ATR14 ZoneTF x ZoneATRMult, zona yang sudah ditembus |
//|     close dibuang, maks MaxZones per sisi.                       |
//|   - Bias: BUY hanya kalau close BiasTF bar terakhir > EMA200,    |
//|     SELL hanya kalau < EMA200.                                   |
//|   - Entry (bar chart yang baru close):                           |
//|       BUY : low <= atas zona support, close > atas zona, bullish |
//|       SELL: high >= bawah zona resist, close < bawah zona, bearish|
//|   - SL di luar zona + SL_BufferATR x ATR14 chart, TP = RR x risk. |
//|   - Satu posisi sekaligus, satu zona sekali trade, tutup paksa   |
//|     setelah MaxHoldBars bar.                                      |
//+------------------------------------------------------------------+
#property copyright   "snd"
#property version     "1.00"
#property description "EA uji: pantulan di zona swing M15 + bias EMA200 M15. Default menolak akun real."

#include <Trade\Trade.mqh>

input group "=== ZONA (sama dengan AutoSR_MultiTF_SND) ==="
input ENUM_TIMEFRAMES ZoneTF        = PERIOD_M15; // Timeframe zona
input int             SwingLookback = 5;          // Candle kiri/kanan untuk swing
input int             MaxZones      = 8;          // Zona per sisi
input int             BarsToScan    = 300;        // Bar ZoneTF yang dipindai
input double          ZoneATRMult   = 0.25;       // Setengah tebal zona = ATR14 ZoneTF x ini

input group "=== FILTER ==="
input bool            UseBias           = true;        // Filter bias EMA
input ENUM_TIMEFRAMES BiasTF            = PERIOD_M15;  // Timeframe bias
input int             BiasEMA           = 200;         // Panjang EMA bias
input bool            RequireRejection  = true;        // Wajib candle searah (bullish/bearish)
input bool            OneTradePerZone   = true;        // Satu zona hanya ditradingkan sekali
input bool            UseSession        = false;       // Batasi jam trading
input int             SessionStartHour  = 7;           // Jam server mulai (Exness = UTC; 7 = 14:00 WIB)
input int             SessionEndHour    = 18;          // Jam server selesai (18 = 01:00 WIB)
input double          MaxSpreadPrice    = 0.50;        // Skip kalau spread > ini (harga)

input group "=== RISIKO ==="
input double          RiskPercent      = 1.0;    // % balance per trade (0 = pakai FixedLot)
input double          FixedLot         = 0.01;   // Lot tetap kalau RiskPercent = 0
input double          SL_BufferATR     = 0.25;   // Buffer SL di luar zona (x ATR14 chart)
input double          RR               = 2.0;    // Target = RR x risiko
input int             MaxHoldBars      = 48;     // Tutup paksa setelah N bar chart (48 x M5 = 4 jam)
input int             MaxTradesPerDay  = 5;      // Batas entry per hari
input bool            AllowRealAccount = false;  // Izinkan trading di akun REAL
input long            Magic            = 2026120401;

struct Zone
{
   double   top;
   double   bot;
   datetime t;     // waktu bar swing (identitas zona)
   int      dir;   // +1 support, -1 resistance
};

CTrade   trade;
int      hEMA = INVALID_HANDLE;
int      hATR = INVALID_HANDLE;
long     tradedKeys[];
int      tradesToday = 0;
int      todayKey    = -1;

//+------------------------------------------------------------------+
int OnInit()
{
   hEMA = iMA(_Symbol, BiasTF, BiasEMA, 0, MODE_EMA, PRICE_CLOSE);
   hATR = iATR(_Symbol, _Period, 14);
   if(hEMA == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("AutoSR_Zone_EA: gagal membuat handle indikator");
      return INIT_FAILED;
   }
   trade.SetExpertMagicNumber((ulong)Magic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(50);
   ArrayResize(tradedKeys, 0);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(hEMA != INVALID_HANDLE) IndicatorRelease(hEMA);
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

   if(!TradingAllowed())
      return;
   if(HasOpenPosition())
      return;

   // reset hitungan harian
   MqlDateTime dt;
   TimeToStruct(cur, dt);
   int dk = dt.year * 1000 + dt.day_of_year;
   if(dk != todayKey)
   {
      todayKey    = dk;
      tradesToday = 0;
   }
   if(tradesToday >= MaxTradesPerDay)
      return;
   if(UseSession && !InSession(dt.hour))
      return;

   // candle chart yang baru close
   double o1 = iOpen(_Symbol, _Period, 1);
   double h1 = iHigh(_Symbol, _Period, 1);
   double l1 = iLow(_Symbol, _Period, 1);
   double c1 = iClose(_Symbol, _Period, 1);
   if(o1 == 0 || c1 == 0)
      return;

   // bias
   bool longOK = true, shortOK = true;
   if(UseBias)
   {
      double ema[];
      if(CopyBuffer(hEMA, 0, 1, 1, ema) != 1)
         return;
      double bc = iClose(_Symbol, BiasTF, 1);
      longOK  = bc > ema[0];
      shortOK = bc < ema[0];
   }

   double atr[];
   if(CopyBuffer(hATR, 0, 1, 1, atr) != 1 || atr[0] <= 0)
      return;
   double buf = SL_BufferATR * atr[0];

   Zone z[];
   int nz = GetZones(z);
   for(int i = 0; i < nz; i++)
   {
      long key = (long)z[i].t * 2 + (z[i].dir > 0 ? 1 : 0);
      if(OneTradePerZone && IsTraded(key))
         continue;

      if(z[i].dir > 0 && longOK)
      {
         bool touch = l1 <= z[i].top && c1 > z[i].top;
         bool rej   = !RequireRejection || c1 > o1;
         if(touch && rej && OpenTrade(true, z[i].bot - buf))
         {
            MarkTraded(key);
            tradesToday++;
            return;
         }
      }
      if(z[i].dir < 0 && shortOK)
      {
         bool touch = h1 >= z[i].bot && c1 < z[i].bot;
         bool rej   = !RequireRejection || c1 < o1;
         if(touch && rej && OpenTrade(false, z[i].top + buf))
         {
            MarkTraded(key);
            tradesToday++;
            return;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Zona swing ZoneTF — logika sama dengan AutoSR_MultiTF_SND        |
//+------------------------------------------------------------------+
int GetZones(Zone &out[])
{
   ArrayResize(out, 0);
   double h[], l[], c[];
   datetime tm[];
   ArraySetAsSeries(h,  true);
   ArraySetAsSeries(l,  true);
   ArraySetAsSeries(c,  true);
   ArraySetAsSeries(tm, true);

   int n = CopyHigh(_Symbol, ZoneTF, 1, BarsToScan, h);
   if(n <= SwingLookback * 2 + 15)
      return 0;
   if(CopyLow(_Symbol,   ZoneTF, 1, n, l)  != n) return 0;
   if(CopyClose(_Symbol, ZoneTF, 1, n, c)  != n) return 0;
   if(CopyTime(_Symbol,  ZoneTF, 1, n, tm) != n) return 0;

   double sum = 0.0;
   for(int i = 0; i < 14; i++)
      sum += MathMax(h[i] - l[i], MathMax(MathAbs(h[i] - c[i + 1]), MathAbs(l[i] - c[i + 1])));
   double half = sum / 14.0 * ZoneATRMult;

   int cntR = 0, cntS = 0;
   for(int i = SwingLookback; i < n - SwingLookback; i++)
   {
      if(cntR < MaxZones)
      {
         bool sw = true;
         for(int k = 1; k <= SwingLookback; k++)
            if(h[i] <= h[i - k] || h[i] <= h[i + k]) { sw = false; break; }
         if(sw)
         {
            double top = h[i] + half, bot = h[i] - half;
            bool broken = false;
            for(int j = i - 1; j >= 0; j--)
               if(c[j] > top) { broken = true; break; }
            if(!broken)
            {
               AddZone(out, top, bot, tm[i], -1);
               cntR++;
            }
         }
      }
      if(cntS < MaxZones)
      {
         bool sw = true;
         for(int k = 1; k <= SwingLookback; k++)
            if(l[i] >= l[i - k] || l[i] >= l[i + k]) { sw = false; break; }
         if(sw)
         {
            double top = l[i] + half, bot = l[i] - half;
            bool broken = false;
            for(int j = i - 1; j >= 0; j--)
               if(c[j] < bot) { broken = true; break; }
            if(!broken)
            {
               AddZone(out, top, bot, tm[i], +1);
               cntS++;
            }
         }
      }
      if(cntR >= MaxZones && cntS >= MaxZones)
         break;
   }
   return ArraySize(out);
}

void AddZone(Zone &arr[], double top, double bot, datetime t, int dir)
{
   int k = ArraySize(arr);
   ArrayResize(arr, k + 1);
   arr[k].top = top;
   arr[k].bot = bot;
   arr[k].t   = t;
   arr[k].dir = dir;
}

//+------------------------------------------------------------------+
bool OpenTrade(bool isBuy, double sl)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0 || bid <= 0)
      return false;
   if(ask - bid > MaxSpreadPrice)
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

   bool ok = isBuy ? trade.Buy(lots, _Symbol, 0.0, sl, tp, "AutoSR zone BUY")
                   : trade.Sell(lots, _Symbol, 0.0, sl, tp, "AutoSR zone SELL");
   if(!ok)
      PrintFormat("AutoSR_Zone_EA: order gagal, retcode %u (%s)", trade.ResultRetcode(), trade.ResultRetcodeDescription());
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
      double lossPerLot = risk / tickSize * tickVal;
      lots = AccountInfoDouble(ACCOUNT_BALANCE) * RiskPercent / 100.0 / lossPerLot;
   }
   lots = MathFloor(lots / step) * step;
   if(lots < vmin)
   {
      // Lot minimum sudah melebihi risiko yang diizinkan: skip, jangan dipaksa
      PrintFormat("AutoSR_Zone_EA: skip, lot %.3f < minimum %.3f (SL terlalu lebar untuk risiko %.2f%%)", lots, vmin, RiskPercent);
      return 0;
   }
   return MathMin(lots, vmax);
}

//+------------------------------------------------------------------+
void CloseExpiredPositions()
{
   int maxSec = MaxHoldBars * PeriodSeconds(_Period);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != Magic)
         continue;
      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      if(TimeCurrent() - opened >= maxSec)
         trade.PositionClose(ticket);
   }
}

bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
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
         Print("AutoSR_Zone_EA: akun REAL terdeteksi, EA tidak membuka posisi. Pakai Strategy Tester / akun demo, atau nyalakan AllowRealAccount dengan sadar.");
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
   return hour >= SessionStartHour || hour < SessionEndHour;   // sesi melewati tengah malam
}

bool IsTraded(long key)
{
   for(int i = ArraySize(tradedKeys) - 1; i >= 0; i--)
      if(tradedKeys[i] == key)
         return true;
   return false;
}

void MarkTraded(long key)
{
   int k = ArraySize(tradedKeys);
   ArrayResize(tradedKeys, k + 1);
   tradedKeys[k] = key;
}
//+------------------------------------------------------------------+
