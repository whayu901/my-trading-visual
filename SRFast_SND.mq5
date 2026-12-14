//+------------------------------------------------------------------+
//|  SRFast_SND.mq5                                                  |
//|  Port MT5 dari supportAndResistance.pine ("SR Fast 7,2,1")      |
//|                                                                  |
//|  Yang dibawa dari Pine:                                          |
//|   - Auto setting per TF (M1 5,2,0.6 | M5 8,2,1.0 | M15 10,2,1.0 |
//|     M30 12,3,1.2 | D1+ 15,4,1.5 | lainnya 7,2,1.0), XAU/GOLD +20%|
//|   - Box S/R: pivot CLOSE + filter delta volume, lebar ATR(200)   |
//|     (RMA, sama dengan ta.atr) x box width                        |
//|   - Box berubah oranye saat jebol (SBR/RBS), kembali saat hold   |
//|   - 4 sinyal ◆: support hold, resistance hold, retest RBS,       |
//|     retest SBR, difilter bias MA (EMA/SMA, TF chart / HTF)       |
//|   - Saringan ◆ palsu saat level baru terbentuk (fix 30 Nov 2026) |
//|   - Label SBR / RBS                                              |
//|   - MA cepat/lambat (visual saja, tidak mempengaruhi ◆)          |
//|   - Order Block (LuxAlgo, CC BY-NC-SA 4.0): 3 OB terbaru per sisi|
//|   - Label di dalam box OB: "Order Block Below" (bullish) /       |
//|     "Order Block Upper" (bearish), bisa dimatikan (14 Des 2026)  |
//|   - Alert MT5 untuk tiap ◆ (+ keterangan kalau di dalam OB)      |
//|   - Konteks kualitas di alert (9 Des 2026): jarak ke MA200 dalam |
//|     ATR, bias M15 searah/berlawanan, ruang ke level lawan (R).   |
//|     Hanya informasi; kapan sinyal muncul TIDAK berubah.          |
//|                                                                  |
//|  Belum dibawa: Liquidity Swings, tabel info, arsiran antar-MA,   |
//|  alert konfluensi cross M5.                                      |
//|                                                                  |
//|  Beda sengaja dari Pine: semua dihitung dari candle yang SUDAH   |
//|  close (tidak repaint, state flip tidak berubah di tengah candle).|
//|  ◆ digambar di candle sentuhan (offset -1 seperti Pine).         |
//+------------------------------------------------------------------+
#property copyright   "snd - port dari supportAndResistance.pine (basis ChartPrime MPL 2.0)"
#property version     "1.00"
#property description "SR Fast 7,2,1 versi MT5: box S/R + diamond + bias MA + Order Block"
#property indicator_chart_window
#property indicator_buffers 14
#property indicator_plots   5

#property indicator_label1  "BUY diamond"
#property indicator_type1   DRAW_ARROW
#property indicator_color1  clrLimeGreen
#property indicator_width1  1
#property indicator_label2  "SELL diamond"
#property indicator_type2   DRAW_ARROW
#property indicator_color2  clrRed
#property indicator_width2  1
#property indicator_label3  "MA Bias"
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrDeepSkyBlue
#property indicator_width3  3
#property indicator_label4  "MA Cepat"
#property indicator_type4   DRAW_LINE
#property indicator_color4  clrOrange
#property indicator_width4  1
#property indicator_label5  "MA Lambat"
#property indicator_type5   DRAW_LINE
#property indicator_color5  clrMediumOrchid
#property indicator_width5  1

enum ENUM_SR_MA   { SR_EMA = 0, SR_SMA = 1, SR_WMA = 2 };
enum ENUM_SR_BIAS { BIAS_EMA = 0, BIAS_SMA = 1 };

//--- Inputs
input group "=== Settings ==="
input bool   AutoSettings    = true;   // Auto-adjust settings by timeframe
input int    ManualLookback  = 7;      // Manual lookback (dipakai kalau Auto OFF)
input int    ManualVolLen    = 2;      // Manual volume filter
input double ManualBoxWidth  = 1.0;    // Manual box width (x ATR200)

input group "=== MA Bias Filter (default 50) ==="
input bool            ShowMA200     = true;            // Tampilkan garis MA bias
input bool            UseBiasFilter = true;            // BUY hanya di atas MA bias, SELL hanya di bawah
input ENUM_SR_BIAS    BiasType      = BIAS_EMA;        // Tipe MA bias
input int             BiasLen       = 50;              // Panjang MA bias (default 50 sejak 14 Des 2026; dulu 200)
input ENUM_TIMEFRAMES BiasTF        = PERIOD_CURRENT;  // TF bias (CURRENT = TF chart; isi M15 untuk bias M15)

input group "=== Sinyal Diamond ==="
input bool   SkipNewLevel     = true;   // Saring diamond palsu saat level baru terbentuk
input bool   EnableAlerts     = true;   // Alert MT5 saat diamond muncul
input bool   PushNotification = true;   // Juga kirim push ke MT5 di HP
input bool   AlertContext     = true;   // Tambah konteks kualitas di alert (tidak mengubah sinyal)
input double WeakBiasATR      = 0.5;    // Jarak ke MA bias < ini (x ATR14) = bias lemah

input group "=== MA visual ==="
input bool       ShowMA  = true;    // Tampilkan MA cepat & lambat
input ENUM_SR_MA MAType  = SR_EMA;  // Tipe MA
input int        MAFast  = 13;      // MA cepat
input int        MASlow  = 21;      // MA lambat

input group "=== Box S/R ==="
input int    MaxBoxes      = 100;             // Simpan maksimal N box di chart
input color  SupColor      = C'25,85,40';     // Support (cocok untuk background gelap)
input color  ResColor      = C'105,30,30';    // Resistance
input color  FlipColor     = C'130,80,10';    // Zona flip SBR/RBS (oranye)
input color  LabelColor    = clrOrange;       // Warna label SBR/RBS
input color  BoxTextColor  = clrSilver;       // Warna teks "Vol: ..."

input group "=== Order Block (LuxAlgo) ==="
input bool   OBEnable          = true;            // Tampilkan Order Block
input int    OBLength          = 5;               // Volume pivot length
input int    OBBullShow        = 3;               // Jumlah Bullish OB
input int    OBBearShow        = 3;               // Jumlah Bearish OB
input bool   OBMitigationClose = false;           // Mitigasi pakai CLOSE (false = Wick)
input color  OBBullColor       = C'20,45,110';    // Bullish OB (biru; S/R tetap hijau/merah)
input color  OBBearColor       = C'75,30,105';    // Bearish OB (ungu; S/R tetap hijau/merah)
input color  OBMidColor        = clrGray;         // Garis tengah OB
input bool   OBShowLabel       = true;            // Tampilkan label "Order Block Below/Upper"
input int    OBLabelFontSize   = 8;               // Ukuran font label OB
input color  OBBullLabelColor  = C'120,170,255';  // Warna label Bullish OB (biru muda)
input color  OBBearLabelColor  = C'200,150,255';  // Warna label Bearish OB (ungu muda)

//--- Buffers
double BuyBuf[], SellBuf[], MA200Buf[], FastBuf[], SlowBuf[], AtrBuf[], VolBuf[];
// Buffer 7 & 8 (tersembunyi) untuk EA backtest: tepi zona tempat SL diletakkan,
// diisi di bar yang sama dengan ◆. BUY = batas bawah zona, SELL = batas atas zona.
double ZoneBuyBuf[], ZoneSellBuf[];
// Buffer 9-13 (tersembunyi) untuk EA validasi: peristiwa MENTAH per bar (tanpa filter bias)
// + level zona aktif. EvtBuf = bitmask:
//   1 support hold | 2 resistance hold | 4 RBS (resistance jebol, label RBS)
//   8 SBR (support jebol, label SBR) | 16 retest RBS | 32 retest SBR
//   64 close > MA200 | 128 MA200 valid
// Peristiwa di bar saat level baru menggantikan level lama (artefak crossover) TIDAK dicatat.
double EvtBuf[], LvS[], LvS1[], LvR[], LvR1[];

//--- Effective settings
int    gL = 7, gVolLen = 2;
double gBoxW = 1.0;
string PFX = "SRF_";

//--- S/R state
double S = 0, S1 = 0, R = 0, R1 = 0;
double Sp = 0, S1p = 0, Rp = 0, R1p = 0;
bool   hasS = false, hasR = false, hasSp = false, hasRp = false;
bool   supIsRes = false, resIsSup = false;
bool   isBuyVol = true;
string curSup = "", curRes = "";
string boxFifo[];
long   boxSeq = 0;
int    lastProcessed = -1;

//--- Order Block state
struct OBZ { double top; double btm; double avg; datetime left; };
OBZ    obBull[], obBear[];
int    obOs = 0;

//--- HTF bias
int      hHTF = INVALID_HANDLE;
int      hCtx = INVALID_HANDLE;   // MA200 M15 khusus untuk konteks alert
double   htfMA[];
datetime htfTime[];
bool     useHTF = false;

//+------------------------------------------------------------------+
int OnInit()
{
   SetIndexBuffer(0, BuyBuf,   INDICATOR_DATA);
   SetIndexBuffer(1, SellBuf,  INDICATOR_DATA);
   SetIndexBuffer(2, MA200Buf, INDICATOR_DATA);
   SetIndexBuffer(3, FastBuf,  INDICATOR_DATA);
   SetIndexBuffer(4, SlowBuf,  INDICATOR_DATA);
   SetIndexBuffer(5, AtrBuf,   INDICATOR_CALCULATIONS);
   SetIndexBuffer(6, VolBuf,   INDICATOR_CALCULATIONS);
   SetIndexBuffer(7, ZoneBuyBuf,  INDICATOR_CALCULATIONS);
   SetIndexBuffer(8, ZoneSellBuf, INDICATOR_CALCULATIONS);
   SetIndexBuffer(9,  EvtBuf, INDICATOR_CALCULATIONS);
   SetIndexBuffer(10, LvS,    INDICATOR_CALCULATIONS);
   SetIndexBuffer(11, LvS1,   INDICATOR_CALCULATIONS);
   SetIndexBuffer(12, LvR,    INDICATOR_CALCULATIONS);
   SetIndexBuffer(13, LvR1,   INDICATOR_CALCULATIONS);

   PlotIndexSetInteger(0, PLOT_ARROW, 117);        // Wingdings ◆
   PlotIndexSetInteger(1, PLOT_ARROW, 117);
   PlotIndexSetInteger(0, PLOT_ARROW_SHIFT, 12);   // di bawah candle
   PlotIndexSetInteger(1, PLOT_ARROW_SHIFT, -12);  // di atas candle
   for(int p = 0; p < 5; p++)
      PlotIndexSetDouble(p, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   if(!ShowMA200) PlotIndexSetInteger(2, PLOT_DRAW_TYPE, DRAW_NONE);
   if(!ShowMA)
   {
      PlotIndexSetInteger(3, PLOT_DRAW_TYPE, DRAW_NONE);
      PlotIndexSetInteger(4, PLOT_DRAW_TYPE, DRAW_NONE);
   }

   // Auto settings (sama dengan getOptimalSettings() di Pine)
   if(AutoSettings)
   {
      switch(_Period)
      {
         case PERIOD_M1:  gL = 5;  gVolLen = 2; gBoxW = 0.6; break;
         case PERIOD_M5:  gL = 8;  gVolLen = 2; gBoxW = 1.0; break;
         case PERIOD_M15: gL = 10; gVolLen = 2; gBoxW = 1.0; break;
         case PERIOD_M30: gL = 12; gVolLen = 3; gBoxW = 1.2; break;
         default:
            if(PeriodSeconds(_Period) >= PeriodSeconds(PERIOD_D1)) { gL = 15; gVolLen = 4; gBoxW = 1.5; }
            else                                                   { gL = 7;  gVolLen = 2; gBoxW = 1.0; }
      }
   }
   else
   {
      gL = MathMax(1, ManualLookback);
      gVolLen = MathMax(1, ManualVolLen);
      gBoxW = ManualBoxWidth;
   }
   string sym = _Symbol;
   StringToUpper(sym);
   if(StringFind(sym, "XAU") >= 0 || StringFind(sym, "GOLD") >= 0)
      gBoxW *= 1.2;

   useHTF = (BiasTF != PERIOD_CURRENT && BiasTF != _Period);
   if(useHTF)
   {
      hHTF = iMA(_Symbol, BiasTF, BiasLen, 0, BiasType == BIAS_SMA ? MODE_SMA : MODE_EMA, PRICE_CLOSE);
      if(hHTF == INVALID_HANDLE)
      {
         Print("SRFast_SND: gagal membuat MA bias di ", EnumToString(BiasTF));
         return INIT_FAILED;
      }
   }

   // Konteks alert: bias M15 (hanya kalau chart di bawah M15)
   if(AlertContext && PeriodSeconds(_Period) < PeriodSeconds(PERIOD_M15))
      hCtx = iMA(_Symbol, PERIOD_M15, BiasLen, 0, BiasType == BIAS_SMA ? MODE_SMA : MODE_EMA, PRICE_CLOSE);

   IndicatorSetString(INDICATOR_SHORTNAME,
      StringFormat("SR Fast %d,%d,%.1f", gL, gVolLen, gBoxW));
   // Satu baris log supaya setting yang benar-benar dipakai bisa dicek
   // (penting saat dipanggil EA lewat iCustom di Strategy Tester).
   PrintFormat("SRFast_SND init: %s %s | lookback %d vol %d box %.2f | bias %s %s len %d TF %s | skipNew %s | alerts %s",
               _Symbol, EnumToString(_Period), gL, gVolLen, gBoxW,
               UseBiasFilter ? "ON" : "OFF", BiasType == BIAS_SMA ? "SMA" : "EMA", BiasLen,
               EnumToString(BiasTF), SkipNewLevel ? "ON" : "OFF", EnableAlerts ? "ON" : "OFF");
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, PFX);
   if(hHTF != INVALID_HANDLE)
      IndicatorRelease(hHTF);
   if(hCtx != INVALID_HANDLE)
      IndicatorRelease(hCtx);
   ChartRedraw();
}

//+------------------------------------------------------------------+
void ResetState()
{
   ObjectsDeleteAll(0, PFX);
   S = S1 = R = R1 = Sp = S1p = Rp = R1p = 0;
   hasS = hasR = hasSp = hasRp = false;
   supIsRes = resIsSup = false;
   isBuyVol = true;
   curSup = curRes = "";
   ArrayResize(boxFifo, 0);
   boxSeq = 0;
   lastProcessed = -1;
   ArrayResize(obBull, 0);
   ArrayResize(obBear, 0);
   obOs = 0;
}

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   int minBars = MathMax(BiasLen, 200) + 2 * gL + 5;
   if(rates_total < minBars)
      return 0;

   if(prev_calculated == 0)
   {
      ResetState();
      ArrayInitialize(BuyBuf,   EMPTY_VALUE);
      ArrayInitialize(SellBuf,  EMPTY_VALUE);
      ArrayInitialize(MA200Buf, EMPTY_VALUE);
      ArrayInitialize(FastBuf,  EMPTY_VALUE);
      ArrayInitialize(SlowBuf,  EMPTY_VALUE);
      ArrayInitialize(AtrBuf,   0.0);
      ArrayInitialize(VolBuf,   0.0);
      ArrayInitialize(ZoneBuyBuf,  EMPTY_VALUE);
      ArrayInitialize(ZoneSellBuf, EMPTY_VALUE);
      ArrayInitialize(EvtBuf, 0.0);
      ArrayInitialize(LvS,  EMPTY_VALUE);
      ArrayInitialize(LvS1, EMPTY_VALUE);
      ArrayInitialize(LvR,  EMPTY_VALUE);
      ArrayInitialize(LvR1, EMPTY_VALUE);
   }

   // 1) MA (garis visual + MA200 TF chart). Aman dihitung sampai candle berjalan:
   //    nilai bar t hanya membaca bar sebelumnya.
   int maStart = (prev_calculated == 0) ? 0 : MathMax(0, prev_calculated - 1);
   for(int t = maStart; t < rates_total; t++)
   {
      FastBuf[t] = CalcMA(FastBuf, close, t, MAFast, MAType);
      SlowBuf[t] = CalcMA(SlowBuf, close, t, MASlow, MAType);
      if(!useHTF)
         MA200Buf[t] = CalcMA(MA200Buf, close, t, BiasLen, BiasType == BIAS_SMA ? SR_SMA : SR_EMA);
   }

   // 2) MA200 dari TF lebih besar (non-repaint: nilai bar HTF sebelumnya yang sudah close)
   if(useHTF)
   {
      if(!LoadHTF())
         return prev_calculated;   // data HTF belum siap, coba lagi tick berikutnya
      for(int t = maStart; t < rates_total; t++)
         MA200Buf[t] = HTFValue(time[t]);
   }

   // 3) Proses candle yang sudah close
   int last = rates_total - 2;
   bool live = (prev_calculated > 0);
   for(int t = lastProcessed + 1; t <= last; t++)
      ProcessBar(t, time, open, high, low, close, tick_volume, live && t == last);
   lastProcessed = last;

   BuyBuf[rates_total - 1]      = EMPTY_VALUE;
   SellBuf[rates_total - 1]     = EMPTY_VALUE;
   ZoneBuyBuf[rates_total - 1]  = EMPTY_VALUE;
   ZoneSellBuf[rates_total - 1] = EMPTY_VALUE;
   EvtBuf[rates_total - 1] = 0.0;
   LvS[rates_total - 1]  = EMPTY_VALUE;
   LvS1[rates_total - 1] = EMPTY_VALUE;
   LvR[rates_total - 1]  = EMPTY_VALUE;
   LvR1[rates_total - 1] = EMPTY_VALUE;

   // 4) Box berjalan diperpanjang ke candle terbaru (+1 bar seperti Pine)
   datetime tRight = time[rates_total - 1] + PeriodSeconds(_Period);
   if(curSup != "") ObjectSetInteger(0, curSup, OBJPROP_TIME, 1, tRight);
   if(curRes != "") ObjectSetInteger(0, curRes, OBJPROP_TIME, 1, tRight);

   // 5) Order Block
   DrawOrderBlocks(time[rates_total - 1]);

   return rates_total;
}

//+------------------------------------------------------------------+
//| Satu candle yang sudah close — urutan sama dengan Pine           |
//+------------------------------------------------------------------+
void ProcessBar(int t, const datetime &time[], const double &open[], const double &high[],
                const double &low[], const double &close[], const long &tick_volume[], bool alertBar)
{
   BuyBuf[t]      = EMPTY_VALUE;
   SellBuf[t]     = EMPTY_VALUE;
   ZoneBuyBuf[t]  = EMPTY_VALUE;
   ZoneSellBuf[t] = EMPTY_VALUE;

   // --- delta volume (upAndDownVolume)
   if(close[t] > open[t])      isBuyVol = true;
   else if(close[t] < open[t]) isBuyVol = false;
   double v = (double)tick_volume[t];
   VolBuf[t] = isBuyVol ? v : -v;
   double Vol = VolBuf[t];
   double vh = -DBL_MAX, vl = DBL_MAX;
   for(int k = 0; k < gVolLen && t - k >= 0; k++)
   {
      double x = VolBuf[t - k] / 2.5;
      vh = MathMax(vh, x);
      vl = MathMin(vl, x);
   }

   // --- ATR(200) RMA, sama dengan ta.atr
   double tr = (t == 0) ? high[t] - low[t]
             : MathMax(high[t] - low[t], MathMax(MathAbs(high[t] - close[t - 1]), MathAbs(low[t] - close[t - 1])));
   if(t < 199)
      AtrBuf[t] = 0.0;
   else if(t == 199)
   {
      double sum = 0.0;
      for(int i = 0; i <= 199; i++)
         sum += (i == 0) ? high[i] - low[i]
              : MathMax(high[i] - low[i], MathMax(MathAbs(high[i] - close[i - 1]), MathAbs(low[i] - close[i - 1])));
      AtrBuf[t] = sum / 200.0;
   }
   else
      AtrBuf[t] = (AtrBuf[t - 1] * 199.0 + tr) / 200.0;
   double width = AtrBuf[t] * gBoxW;

   // --- pivot CLOSE (ta.pivothigh/low(close, L, L))
   double pv = 0.0;
   if(width > 0 && PivotLow(close, t, gL, pv) && Vol > vh)
   {
      S = pv; S1 = pv - width; hasS = true;
      NewBox(curSup, true, time[t - gL], time[t], S, S1, Vol);
   }
   if(width > 0 && PivotHigh(close, t, gL, pv) && Vol < vl)
   {
      R = pv; R1 = pv + width; hasR = true;
      NewBox(curRes, false, time[t - gL], time[t], R1, R, Vol);
   }

   // --- break / hold (ta.crossover/crossunder dengan level[1])
   bool brekoutRes = false, resHolds = false, supHolds = false, brekoutSup = false;
   bool rbsCross = false, sbrCross = false;
   if(t >= 1)
   {
      if(hasR && hasRp)
      {
         brekoutRes = low[t]  > R1 && low[t - 1]  <= R1p;
         resHolds   = high[t] < R  && high[t - 1] >= Rp;
         rbsCross   = low[t]  > R  && low[t - 1]  <= Rp;
      }
      if(hasS && hasSp)
      {
         supHolds   = low[t]  > S  && low[t - 1]  <= Sp;
         brekoutSup = high[t] < S1 && high[t - 1] >= S1p;
         sbrCross   = high[t] < S  && high[t - 1] >= Sp;
      }
   }

   // --- warna box flip
   if(curSup != "")
   {
      if(brekoutSup) ObjectSetInteger(0, curSup, OBJPROP_COLOR, FlipColor);
      if(supHolds)   ObjectSetInteger(0, curSup, OBJPROP_COLOR, SupColor);
   }
   if(curRes != "")
   {
      if(brekoutRes) ObjectSetInteger(0, curRes, OBJPROP_COLOR, FlipColor);
      if(resHolds)   ObjectSetInteger(0, curRes, OBJPROP_COLOR, ResColor);
   }

   // --- state flip
   bool supIsResPrev = supIsRes, resIsSupPrev = resIsSup;
   if(brekoutRes)    resIsSup = true;
   else if(resHolds) resIsSup = false;
   if(brekoutSup)    supIsRes = true;
   else if(supHolds) supIsRes = false;

   // --- Order Block (diupdate sebelum sinyal supaya konfluensi pakai OB terkini)
   UpdateOrderBlocks(t, time, high, low, close, tick_volume);

   // --- bias MA200
   double ma = MA200Buf[t];
   bool maOk = (ma != EMPTY_VALUE && ma > 0);
   bool bullBias = !UseBiasFilter || (maOk && close[t] > ma);
   bool bearBias = !UseBiasFilter || (maOk && close[t] < ma);

   // --- saringan ◆ palsu
   bool supNew = SkipNewLevel && hasS && (!hasSp || S != Sp);
   bool resNew = SkipNewLevel && hasR && (!hasRp || R != Rp);

   bool sigResHolds = resHolds && bearBias && !resNew;
   bool sigSupHolds = supHolds && bullBias && !supNew;
   bool sigRbsBuy   = resIsSup && rbsCross && bullBias && !resNew;
   bool sigSbrSell  = supIsRes && sbrCross && bearBias && !supNew;

   // ◆ di candle sentuhan (offset -1 seperti Pine)
   if(t >= 1)
   {
      if(sigSupHolds || sigRbsBuy)
      {
         BuyBuf[t - 1] = low[t - 1];
         // batas bawah zona: support hold = S1, retest RBS = R (dasar box resistance lama)
         double zl = sigSupHolds ? S1 : R;
         if(sigSupHolds && sigRbsBuy) zl = MathMin(S1, R);
         ZoneBuyBuf[t - 1] = zl;
      }
      if(sigResHolds || sigSbrSell)
      {
         SellBuf[t - 1] = high[t - 1];
         // batas atas zona: resistance hold = R1, retest SBR = S (puncak box support lama)
         double zh = sigResHolds ? R1 : S;
         if(sigResHolds && sigSbrSell) zh = MathMax(R1, S);
         ZoneSellBuf[t - 1] = zh;
      }
   }

   // --- label SBR / RBS
   if(t >= 1)
   {
      if(brekoutSup && !supIsResPrev && hasSp)
         FlipLabel(time[t - 1], Sp, "SBR", ANCHOR_LOWER);
      if(brekoutRes && !resIsSupPrev && hasRp)
         FlipLabel(time[t - 1], Rp, "RBS", ANCHOR_UPPER);
   }

   // --- alert (hanya candle yang baru saja close, bukan history)
   if(alertBar && EnableAlerts)
   {
      bool inBull = InOB(obBull, OBBullShow, low[t], high[t]);
      bool inBear = InOB(obBear, OBBearShow, low[t], high[t]);
      string tf = StringSubstr(EnumToString(_Period), 7);
      string px = DoubleToString(close[t], _Digits);
      if(sigRbsBuy)   SendAlert("BUY retest RBS (resistance jadi support)", tf, px, Context(true,  1, t, high, low, close, inBull));
      if(sigSupHolds) SendAlert("BUY support hold", tf, px, Context(true,  0, t, high, low, close, inBull));
      if(sigSbrSell)  SendAlert("SELL retest SBR (support jadi resistance)", tf, px, Context(false, 2, t, high, low, close, inBear));
      if(sigResHolds) SendAlert("SELL resistance hold", tf, px, Context(false, 3, t, high, low, close, inBear));
      if(brekoutRes)  SendAlert("Resistance jebol, tunggu retest", tf, px, "");
      if(brekoutSup)  SendAlert("Support jebol, tunggu retest", tf, px, "");
   }

   // --- peristiwa mentah untuk EA validasi (tanpa filter bias; artefak level baru dibuang)
   {
      bool sNewRaw = hasS && (!hasSp || S != Sp);
      bool rNewRaw = hasR && (!hasRp || R != Rp);
      int mask = 0;
      if(supHolds && !sNewRaw)                                mask |= 1;
      if(resHolds && !rNewRaw)                                mask |= 2;
      if(brekoutRes && !resIsSupPrev && !rNewRaw)             mask |= 4;
      if(brekoutSup && !supIsResPrev && !sNewRaw)             mask |= 8;
      if(resIsSup && rbsCross && !brekoutRes && !rNewRaw)     mask |= 16;
      if(supIsRes && sbrCross && !brekoutSup && !sNewRaw)     mask |= 32;
      if(maOk && close[t] > ma)                               mask |= 64;
      if(maOk)                                                mask |= 128;
      EvtBuf[t] = mask;
      LvS[t]  = hasS ? S  : EMPTY_VALUE;
      LvS1[t] = hasS ? S1 : EMPTY_VALUE;
      LvR[t]  = hasR ? R  : EMPTY_VALUE;
      LvR1[t] = hasR ? R1 : EMPTY_VALUE;
   }

   Sp = S; S1p = S1; Rp = R; R1p = R1;
   hasSp = hasS; hasRp = hasR;
}

//+------------------------------------------------------------------+
//| Moving average satu bar (array non-series, indeks 0 = terlama)   |
//+------------------------------------------------------------------+
double CalcMA(const double &buf[], const double &src[], int t, int len, ENUM_SR_MA type)
{
   if(len < 1 || t < len - 1)
      return EMPTY_VALUE;
   if(type == SR_SMA)
   {
      double s = 0.0;
      for(int i = t - len + 1; i <= t; i++) s += src[i];
      return s / len;
   }
   if(type == SR_WMA)
   {
      double s = 0.0, w = 0.0;
      for(int i = 0; i < len; i++) { s += src[t - i] * (len - i); w += (len - i); }
      return s / w;
   }
   // EMA: seed SMA (seperti ta.ema), lalu rekursif
   if(t == len - 1 || buf[t - 1] == EMPTY_VALUE)
   {
      double s = 0.0;
      for(int i = t - len + 1; i <= t; i++) s += src[i];
      return s / len;
   }
   double a = 2.0 / (len + 1.0);
   return a * src[t] + (1.0 - a) * buf[t - 1];
}

//+------------------------------------------------------------------+
//| Pivot (pusat t-L, dikonfirmasi di bar t)                         |
//+------------------------------------------------------------------+
bool PivotHigh(const double &a[], int t, int L, double &val)
{
   int c = t - L;
   if(c - L < 0) return false;
   double v = a[c];
   for(int k = 1; k <= L; k++)
      if(a[c - k] > v || a[c + k] >= v) return false;
   val = v;
   return true;
}

bool PivotLow(const double &a[], int t, int L, double &val)
{
   int c = t - L;
   if(c - L < 0) return false;
   double v = a[c];
   for(int k = 1; k <= L; k++)
      if(a[c - k] < v || a[c + k] <= v) return false;
   val = v;
   return true;
}

bool PivotHighVol(const long &a[], int t, int L)
{
   int c = t - L;
   if(c - L < 0) return false;
   long v = a[c];
   for(int k = 1; k <= L; k++)
      if(a[c - k] > v || a[c + k] >= v) return false;
   return true;
}

//+------------------------------------------------------------------+
//| Box S/R                                                          |
//+------------------------------------------------------------------+
void NewBox(string &cur, bool isSup, datetime tLeft, datetime tNow, double top, double bot, double vol)
{
   if(cur != "")
      ObjectSetInteger(0, cur, OBJPROP_TIME, 1, tNow);   // box lama berhenti di bar ini

   string nm = PFX + (isSup ? "S_" : "R_") + IntegerToString(boxSeq++);
   ObjectCreate(0, nm, OBJ_RECTANGLE, 0, tLeft, top, tNow, bot);
   ObjectSetInteger(0, nm, OBJPROP_COLOR,      isSup ? SupColor : ResColor);
   ObjectSetInteger(0, nm, OBJPROP_FILL,       true);
   ObjectSetInteger(0, nm, OBJPROP_BACK,       true);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);

   string tx = nm + "_t";
   ObjectCreate(0, tx, OBJ_TEXT, 0, tLeft, (top + bot) / 2.0);
   ObjectSetString(0,  tx, OBJPROP_TEXT,       "Vol: " + IntegerToString((long)MathRound(vol)));
   ObjectSetString(0,  tx, OBJPROP_FONT,       "Arial");
   ObjectSetInteger(0, tx, OBJPROP_FONTSIZE,   7);
   ObjectSetInteger(0, tx, OBJPROP_COLOR,      BoxTextColor);
   ObjectSetInteger(0, tx, OBJPROP_ANCHOR,     ANCHOR_LEFT);
   ObjectSetInteger(0, tx, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, tx, OBJPROP_HIDDEN,     true);

   cur = nm;
   int n = ArraySize(boxFifo);
   ArrayResize(boxFifo, n + 1);
   boxFifo[n] = nm;

   // buang box tertua (bukan box yang sedang aktif)
   int keep = MathMax(2, MaxBoxes);
   while(ArraySize(boxFifo) > keep)
   {
      string old = boxFifo[0];
      if(old != curSup && old != curRes)
      {
         ObjectDelete(0, old);
         ObjectDelete(0, old + "_t");
      }
      ArrayRemove(boxFifo, 0, 1);
   }
}

void FlipLabel(datetime t, double price, string text, ENUM_ANCHOR_POINT anchor)
{
   string nm = PFX + "L_" + text + "_" + IntegerToString((long)t);
   if(ObjectFind(0, nm) >= 0)
      return;
   ObjectCreate(0, nm, OBJ_TEXT, 0, t, price);
   ObjectSetString(0,  nm, OBJPROP_TEXT,       text);
   ObjectSetString(0,  nm, OBJPROP_FONT,       "Arial Bold");
   ObjectSetInteger(0, nm, OBJPROP_FONTSIZE,   8);
   ObjectSetInteger(0, nm, OBJPROP_COLOR,      LabelColor);
   ObjectSetInteger(0, nm, OBJPROP_ANCHOR,     anchor);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);
}

//+------------------------------------------------------------------+
//| Order Block (LuxAlgo) — logika deteksi & mitigasi sama dengan Pine|
//+------------------------------------------------------------------+
void UpdateOrderBlocks(int t, const datetime &time[], const double &high[], const double &low[],
                       const double &close[], const long &tick_volume[])
{
   int L = OBLength;
   if(t < 2 * L)
      return;

   double upper = high[t], lower = low[t], cHi = close[t], cLo = close[t];
   for(int i = t - L + 1; i <= t; i++)
   {
      upper = MathMax(upper, high[i]);
      lower = MathMin(lower, low[i]);
      cHi   = MathMax(cHi, close[i]);
      cLo   = MathMin(cLo, close[i]);
   }
   int c = t - L;
   if(high[c] > upper)     obOs = 0;
   else if(low[c] < lower) obOs = 1;

   if(PivotHighVol(tick_volume, t, L))
   {
      double hl2 = (high[c] + low[c]) / 2.0;
      if(obOs == 1) AddOB(obBull, hl2, low[c], time[c]);
      else          AddOB(obBear, high[c], hl2, time[c]);
   }

   double tBull = OBMitigationClose ? cLo : lower;
   double tBear = OBMitigationClose ? cHi : upper;
   for(int i = ArraySize(obBull) - 1; i >= 0; i--)
      if(tBull < obBull[i].btm) ArrayRemove(obBull, i, 1);
   for(int i = ArraySize(obBear) - 1; i >= 0; i--)
      if(tBear > obBear[i].top) ArrayRemove(obBear, i, 1);
}

void AddOB(OBZ &arr[], double top, double btm, datetime left)
{
   int n = ArraySize(arr);
   ArrayResize(arr, n + 1);           // terbaru di akhir array
   arr[n].top  = top;
   arr[n].btm  = btm;
   arr[n].avg  = (top + btm) / 2.0;
   arr[n].left = left;
   if(ArraySize(arr) > 100)
      ArrayRemove(arr, 0, 1);
}

bool InOB(const OBZ &arr[], int show, double lo, double hi)
{
   int n = ArraySize(arr);
   for(int i = n - 1; i >= 0 && i >= n - show; i--)
      if(lo <= arr[i].top && hi >= arr[i].btm)
         return true;
   return false;
}

void DrawOrderBlocks(datetime tNow)
{
   ObjectsDeleteAll(0, PFX + "OB_");
   if(!OBEnable)
      return;
   datetime tEnd = tNow + PeriodSeconds(PERIOD_D1);
   // Bullish OB = di bawah harga (area buy), Bearish OB = di atas harga (area sell)
   DrawOBSide(obBull, OBBullShow, "OB_U", OBBullColor, tEnd, "Order Block Below", OBBullLabelColor, tNow);
   DrawOBSide(obBear, OBBearShow, "OB_D", OBBearColor, tEnd, "Order Block Upper", OBBearLabelColor, tNow);
}

void DrawOBSide(const OBZ &arr[], int show, string tag, color clr, datetime tEnd,
                string lblText, color lblClr, datetime tNow)
{
   int n = ArraySize(arr);
   for(int k = 0; k < show && n - 1 - k >= 0; k++)
   {
      int i = n - 1 - k;
      string nm = PFX + tag + IntegerToString(k);
      ObjectCreate(0, nm, OBJ_RECTANGLE, 0, arr[i].left, arr[i].top, tEnd, arr[i].btm);
      ObjectSetInteger(0, nm, OBJPROP_COLOR,      clr);
      ObjectSetInteger(0, nm, OBJPROP_FILL,       true);
      ObjectSetInteger(0, nm, OBJPROP_BACK,       true);
      ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);

      string ln = nm + "_m";
      ObjectCreate(0, ln, OBJ_TREND, 0, arr[i].left, arr[i].avg, tEnd, arr[i].avg);
      ObjectSetInteger(0, ln, OBJPROP_COLOR,      OBMidColor);
      ObjectSetInteger(0, ln, OBJPROP_STYLE,      STYLE_SOLID);
      ObjectSetInteger(0, ln, OBJPROP_WIDTH,      1);
      ObjectSetInteger(0, ln, OBJPROP_RAY_RIGHT,  false);
      ObjectSetInteger(0, ln, OBJPROP_BACK,       true);
      ObjectSetInteger(0, ln, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, ln, OBJPROP_HIDDEN,     true);

      // Label teks di dalam box (OBJ_RECTANGLE tidak bisa menampilkan teks).
      // Pojok kanan-bawah teks ditaruh di (candle terbaru, garis tengah) -> teks rata kanan
      // dekat candle terbaru, duduk tepat di atas garis tengah (tidak menimpa garisnya).
      // Nama diawali nm, jadi ikut terhapus oleh ObjectsDeleteAll(PFX + "OB_").
      if(OBShowLabel)
      {
         string tx = nm + "_t";
         ObjectCreate(0, tx, OBJ_TEXT, 0, tNow, arr[i].avg);
         ObjectSetString(0,  tx, OBJPROP_TEXT,       lblText);
         ObjectSetString(0,  tx, OBJPROP_FONT,       "Arial");
         ObjectSetInteger(0, tx, OBJPROP_FONTSIZE,   OBLabelFontSize);
         ObjectSetInteger(0, tx, OBJPROP_COLOR,      lblClr);
         ObjectSetInteger(0, tx, OBJPROP_ANCHOR,     ANCHOR_RIGHT_LOWER);
         ObjectSetInteger(0, tx, OBJPROP_BACK,       false);
         ObjectSetInteger(0, tx, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, tx, OBJPROP_HIDDEN,     true);
      }
   }
}

//+------------------------------------------------------------------+
//| MA200 HTF                                                        |
//+------------------------------------------------------------------+
bool LoadHTF()
{
   int n = MathMin(Bars(_Symbol, BiasTF), BarsCalculated(hHTF));
   if(n <= 1)
      return false;
   ArraySetAsSeries(htfMA, false);
   ArraySetAsSeries(htfTime, false);
   if(CopyBuffer(hHTF, 0, 0, n, htfMA) != n)  return false;
   if(CopyTime(_Symbol, BiasTF, 0, n, htfTime) != n) return false;
   return true;
}

// Nilai MA bar HTF SEBELUM bar HTF yang memuat waktu t (sudah close = tidak repaint)
double HTFValue(datetime t)
{
   int lo = 0, hi = ArraySize(htfTime) - 1, idx = -1;
   while(lo <= hi)
   {
      int mid = (lo + hi) / 2;
      if(htfTime[mid] <= t) { idx = mid; lo = mid + 1; }
      else                    hi = mid - 1;
   }
   if(idx < 1)
      return EMPTY_VALUE;
   double v = htfMA[idx - 1];
   return (v == EMPTY_VALUE || v <= 0) ? EMPTY_VALUE : v;
}

//+------------------------------------------------------------------+
//| Konteks alert — hanya informasi, TIDAK mengubah kapan sinyal     |
//| muncul. kind: 0 support hold, 1 retest RBS, 2 retest SBR,        |
//| 3 resistance hold.                                               |
//+------------------------------------------------------------------+
double ATR14At(int t, const double &high[], const double &low[], const double &close[])
{
   if(t < 15)
      return 0.0;
   double s = 0.0;
   for(int i = t - 13; i <= t; i++)
      s += MathMax(high[i] - low[i], MathMax(MathAbs(high[i] - close[i - 1]), MathAbs(low[i] - close[i - 1])));
   return s / 14.0;
}

string Context(bool isBuy, int kind, int t, const double &high[], const double &low[],
               const double &close[], bool inOB)
{
   string obTxt = inOB ? (isBuy ? " | di dalam Bullish OB" : " | di dalam Bearish OB") : "";
   if(!AlertContext)
      return obTxt;

   string s = "";
   int warn = 0;
   double a = ATR14At(t, high, low, close);
   double c = close[t];

   // 1) Jarak ke MA200 bias: dekat = arah belum jelas (beda broker bisa membalik bias)
   double ma = MA200Buf[t];
   if(a > 0 && ma != EMPTY_VALUE && ma > 0)
   {
      double d = MathAbs(c - ma) / a;
      s += StringFormat(" | MA%d %.1f ATR", BiasLen, d);
      if(d < WeakBiasATR) { s += " (BIAS LEMAH)"; warn++; }
   }

   // 2) Bias M15 (bar M15 terakhir yang sudah close)
   if(hCtx != INVALID_HANDLE)
   {
      double m[];
      double c15 = iClose(_Symbol, PERIOD_M15, 1);
      if(CopyBuffer(hCtx, 0, 1, 1, m) == 1 && m[0] > 0 && c15 > 0)
      {
         bool bull15 = c15 > m[0];
         bool agree  = (isBuy == bull15);
         s += " | M15 " + (bull15 ? "BULLISH" : "BEARISH") + (agree ? " (searah)" : " (BERLAWANAN)");
         if(!agree) warn++;
      }
   }

   // 3) Ruang ke level lawan, dalam R (SL di luar zona + 0.25 ATR seperti playbook)
   if(a > 0)
   {
      double buf = 0.25 * a, sl = 0.0, tgt = 0.0;
      bool hasT = false;
      if(kind == 0)      { sl = S1 - buf; if(hasR && !resIsSup && R > c) { tgt = R; hasT = true; } }
      else if(kind == 1) { sl = R - buf; }
      else if(kind == 2) { sl = S + buf; }
      else               { sl = R1 + buf; if(hasS && !supIsRes && S < c) { tgt = S; hasT = true; } }
      double risk = isBuy ? c - sl : sl - c;
      if(risk > 0 && hasT)
      {
         double rr = MathAbs(tgt - c) / risk;
         s += StringFormat(" | ruang %.1fR", rr);
         if(rr < 2.0) { s += " (KURANG)"; warn++; }
      }
      else
         s += " | ruang: belum ada level lawan";
   }

   string head = (warn == 0) ? " | KUALITAS: OK" : StringFormat(" | KUALITAS: LEMAH (%d peringatan)", warn);
   return head + s + obTxt;
}

//+------------------------------------------------------------------+
void SendAlert(string what, string tf, string px, string extra)
{
   string msg = StringFormat("SR Fast [%s %s] %s @ %s%s", _Symbol, tf, what, px, extra);
   if(StringLen(msg) > 255)                       // batas panjang push MT5
      msg = StringSubstr(msg, 0, 252) + "...";
   Alert(msg);
   if(PushNotification)
      SendNotification(msg);
}
//+------------------------------------------------------------------+
