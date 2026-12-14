//+------------------------------------------------------------------+
//|  SVP_SND.mq5                                                     |
//|  Port MT5 RINGKAS dari svp.pine (Session Volume Profile)         |
//|                                                                  |
//|  Yang dibawa dari Pine (rumus sama):                             |
//|   - Profil volume per sesi: volume tiap candle disebar ke N baris|
//|     harga sesuai porsi overlap high-low candle dengan baris itu. |
//|   - POC = baris volume terbesar. VAH/VAL = melebar dari POC ke   |
//|     baris tetangga yang volumenya lebih besar sampai 70% volume. |
//|   - Histogram sesi berjalan (naik/turun, warna beda di dalam VA).|
//|   - Level sesi SEBELUMNYA: pPOC / pVAH / pVAL (sudah final).     |
//|   - Mode sesi: Harian atau Custom (mis. London-NY).              |
//|                                                                  |
//|  Tambahan khusus MT5:                                            |
//|   - Profil dihitung dari data M1 (input SourceTF), jadi angkanya |
//|     SAMA di chart M1/M5/M15. Di Pine profil ikut TF chart.       |
//|   - Alert + push saat candle yang SUDAH close menyentuh pPOC /   |
//|     pVAH / pVAL sesi sebelumnya (sekali per level per sesi).     |
//|                                                                  |
//|  Tidak dibawa: candle HTF, Max Volume Price, tabel ATR (tampilan)|
//|                                                                  |
//|  ⚠️ Beda angka vs TradingView itu NORMAL:                        |
//|   - feed berbeda (Exness vs OANDA dll.), volume = TICK volume;   |
//|   - batas hari = jam SERVER broker (Exness = UTC, 00:00 = 07:00  |
//|     WIB), sedangkan TradingView pakai hari bursa simbolnya.      |
//|  Backtest Jul 2026: SVP sebagai filter entry / target TP belum   |
//|  terbukti menambah edge. Pakai sebagai PETA LEVEL, bukan alasan  |
//|  entry.                                                          |
//+------------------------------------------------------------------+
#property copyright   "snd - port ringkas dari svp.pine"
#property version     "1.00"
#property description "Session Volume Profile: POC / VAH / VAL sesi berjalan + sesi sebelumnya, alert sentuh level"
#property indicator_chart_window
#property indicator_buffers 0
#property indicator_plots   0

enum ENUM_SVP_SESSION { SVP_DAILY = 0, SVP_CUSTOM = 1 };

input group "=== Sesi (jam SERVER broker) ==="
input ENUM_SVP_SESSION SessionMode = SVP_DAILY; // Mode sesi: Harian / Custom
input int    DayStartHour     = 0;     // Harian: jam mulai hari (server; Exness UTC, 0 = 07:00 WIB)
input int    SessStartHour    = 7;     // Custom: jam mulai (server)
input int    SessStartMin     = 0;     // Custom: menit mulai
input int    SessEndHour      = 21;    // Custom: jam selesai (server)
input int    SessEndMin       = 0;     // Custom: menit selesai

input group "=== Profil ==="
input ENUM_TIMEFRAMES SourceTF = PERIOD_M1;     // Data profil (M1 = paling akurat)
input int    ValueAreaPct     = 70;    // Value Area (%)
input int    NumRows          = 200;   // Jumlah baris harga (50-500)
input bool   ShowHistogram    = true;  // Tampilkan histogram sesi berjalan
input int    HistWidthPct     = 30;    // Lebar histogram (% panjang sesi berjalan)
input color  UpColor          = C'30,75,75';   // Volume naik (di luar VA)
input color  DownColor        = C'75,30,75';   // Volume turun (di luar VA)
input color  VAUpColor        = C'0,120,120';  // Volume naik (di dalam VA)
input color  VADownColor      = C'120,0,120';  // Volume turun (di dalam VA)

input group "=== POC / VAH / VAL sesi berjalan ==="
input bool   ShowCurLevels    = true;          // Tampilkan POC/VAH/VAL sesi berjalan
input color  PocColor         = clrMagenta;    // Warna POC
input int    PocWidth         = 2;             // Tebal POC
input color  VaColor          = clrSilver;     // Warna VAH/VAL
input bool   ExtendCurRight   = false;         // Perpanjang ke kanan

input group "=== Level sesi sebelumnya ==="
input bool   ShowPrev         = true;          // Tampilkan pPOC/pVAH/pVAL
input int    NumPrev          = 1;             // Jumlah sesi ke belakang (1-5)
input int    MinSessionBars   = 60;            // Sesi dengan bar < ini (di SourceTF) dilewati, mis. pembukaan Minggu
input bool   ExtendPrevRight  = true;          // Perpanjang ke kanan
input color  PrevPocColor     = clrOrange;     // Warna pPOC
input color  PrevVaColor      = clrDodgerBlue; // Warna pVAH/pVAL
input int    PrevWidth        = 1;             // Tebal garis
input bool   ShowLabels       = true;          // Tampilkan label harga
input int    LabelFontSize    = 8;             // Ukuran font label

input group "=== Alert ==="
input bool   EnableAlerts     = true;          // Alert saat candle close menyentuh pPOC/pVAH/pVAL
input bool   PushNotification = true;          // Juga kirim push ke MT5 di HP

#define PFX      "SVP_"
#define MAX_PREV 5

struct SvpLv
{
   datetime st;
   datetime en;
   double   poc;
   double   vah;
   double   val;
   bool     ok;
};

SvpLv    gCur;
SvpLv    gPrev[MAX_PREV];
int      gPrevCount = 0;

// Profil terakhir yang dihitung (sesi berjalan dihitung PALING AKHIR, jadi ini miliknya)
double   gVol[], gUp[], gDn[];
double   gLo = 0.0, gStep = 0.0;
int      gPocIdx = -1, gVahIdx = -1, gValIdx = -1;

int      gRows = 200, gNumPrev = 1, gStartSec = 0, gLenSec = 86400;
datetime gLastSrc  = 0;
bool     gNeedCalc = true;
datetime gAlerted[3];   // gPrev[0].st yang sudah di-alert, per level POC/VAH/VAL

//+------------------------------------------------------------------+
int Mod(int x, int m) { return ((x % m) + m) % m; }

string TfName()
{
   return StringSubstr(EnumToString((ENUM_TIMEFRAMES)_Period), 7);
}

//+------------------------------------------------------------------+
int OnInit()
{
   gRows    = MathMax(50, MathMin(500, NumRows));
   gNumPrev = MathMax(1, MathMin(MAX_PREV, NumPrev));

   if(SessionMode == SVP_DAILY)
   {
      gStartSec = Mod(DayStartHour, 24) * 3600;
      gLenSec   = 86400;
   }
   else
   {
      int s = Mod(SessStartHour, 24) * 3600 + Mod(SessStartMin, 60) * 60;
      int e = Mod(SessEndHour, 24) * 3600 + Mod(SessEndMin, 60) * 60;
      gStartSec = s;
      gLenSec   = Mod(e - s, 86400);
      if(gLenSec == 0) gLenSec = 86400;
   }

   for(int j = 0; j < 3; j++) gAlerted[j] = 0;
   gCur.ok    = false;
   gPrevCount = 0;
   gLastSrc   = 0;
   gNeedCalc  = true;

   IndicatorSetString(INDICATOR_SHORTNAME, "SVP_SND");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, PFX);
   ChartRedraw();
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
   if(rates_total < 2)
      return 0;

   if(prev_calculated == 0)
      gNeedCalc = true;

   // Hitung ulang hanya saat ada bar SourceTF baru (default: tiap 1 menit)
   datetime src0 = iTime(_Symbol, SourceTF, 0);
   if(src0 > 0 && (gNeedCalc || src0 != gLastSrc))
   {
      if(Recalc(src0))
      {
         gLastSrc  = src0;
         gNeedCalc = false;
      }
      else
         gNeedCalc = true;   // history belum siap, coba lagi di tick berikutnya
      Draw(time[rates_total - 1]);
   }

   // Alert hanya untuk candle baru yang sudah close (tidak saat memuat history)
   if(EnableAlerts && prev_calculated > 0 && rates_total > prev_calculated)
      CheckTouch(rates_total - 2, time, high, low);

   return rates_total;
}

//+------------------------------------------------------------------+
//| Cari sesi berjalan + sesi sebelumnya, hitung profilnya            |
//+------------------------------------------------------------------+
bool Recalc(datetime now)
{
   // Reset dulu: kalau gagal di tengah jalan, gVol/gUp/gDn bisa sudah berisi profil
   // sesi lama, jadi histogram sesi berjalan tidak boleh digambar dari data itu.
   gCur.ok = false;

   // Sesi berjalan = sesi terakhir yang SUDAH dimulai (jam server)
   datetime anchor = now - (now % 86400);
   if(now < anchor + gStartSec)
      anchor -= 86400;

   // Sesi sebelumnya dulu; yang tak punya bar (libur) / terlalu pendek dilewati
   gPrevCount = 0;
   if(ShowPrev || EnableAlerts)
   {
      datetime a = anchor;
      for(int k = 0; k < 14 && gPrevCount < gNumPrev; k++)
      {
         a -= 86400;
         SvpLv lv;
         lv.st = a + gStartSec;
         lv.en = lv.st + gLenSec;
         int m = CalcProfile(lv.st, lv.en, lv);
         if(m < 0)
            return false;
         if(!lv.ok || m < MinSessionBars)
            continue;
         gPrev[gPrevCount] = lv;
         gPrevCount++;
      }
   }

   // Sesi berjalan PALING AKHIR supaya gVol/gUp/gDn berisi profilnya (untuk histogram)
   gCur.st = anchor + gStartSec;
   gCur.en = gCur.st + gLenSec;
   int n = CalcProfile(gCur.st, gCur.en, gCur);
   if(n < 0)
      return false;
   return true;
}

//+------------------------------------------------------------------+
//| Profil volume satu sesi [st, en). Rumus sama dengan svp.pine.    |
//| Return: -1 = data belum siap, 0 = tidak ada bar, >0 = jumlah bar |
//+------------------------------------------------------------------+
int CalcProfile(datetime st, datetime en, SvpLv &lv)
{
   lv.ok = false;
   lv.poc = 0.0; lv.vah = 0.0; lv.val = 0.0;

   int cnt = Bars(_Symbol, SourceTF, st, en - 1);
   if(cnt <= 0)
      return 0;

   MqlRates r[];
   int n = CopyRates(_Symbol, SourceTF, st, en - 1, r);
   if(n <= 0)
      return -1;

   double hi = r[0].high, lo = r[0].low;
   for(int i = 1; i < n; i++)
   {
      if(r[i].high > hi) hi = r[i].high;
      if(r[i].low  < lo) lo = r[i].low;
   }
   double range = hi - lo;
   if(range <= 0.0)
      return n;

   double step = range / gRows;
   ArrayResize(gVol, gRows);
   ArrayResize(gUp,  gRows);
   ArrayResize(gDn,  gRows);
   ArrayInitialize(gVol, 0.0);
   ArrayInitialize(gUp,  0.0);
   ArrayInitialize(gDn,  0.0);

   for(int i = 0; i < n; i++)
   {
      double v = (double)r[i].tick_volume;
      if(v <= 0.0)
         continue;
      int sRow = (int)MathFloor((r[i].low  - lo) / step);
      int eRow = (int)MathFloor((r[i].high - lo) / step);
      sRow = MathMax(0, MathMin(gRows - 1, sRow));
      eRow = MathMax(0, MathMin(gRows - 1, eRow));
      int    rowsCount = eRow - sRow + 1;
      double barRange  = r[i].high - r[i].low;
      bool   bull      = r[i].close >= r[i].open;

      for(int j = sRow; j <= eRow; j++)
      {
         double add;
         if(barRange > 0.0)
         {
            double pLo = lo + step * j;
            double pHi = lo + step * (j + 1);
            double ov  = MathMax(0.0, MathMin(r[i].high, pHi) - MathMax(r[i].low, pLo));
            add = v * ov / barRange;
         }
         else
            add = v / rowsCount;

         gVol[j] += add;
         if(bull) gUp[j] += add;
         else     gDn[j] += add;
      }
   }

   int poc = ArrayMaximum(gVol, 0, WHOLE_ARRAY);
   if(poc < 0 || gVol[poc] <= 0.0)
      return n;

   double total = 0.0;
   for(int j = 0; j < gRows; j++)
      total += gVol[j];
   double target = total * ValueAreaPct / 100.0;

   // Value Area: sama persis dengan Pine (bandingkan 1 baris atas vs 1 baris bawah)
   int    up  = poc, dn = poc;
   double acc = gVol[poc];
   while(acc < target && (up < gRows - 1 || dn > 0))
   {
      double above = (up < gRows - 1) ? gVol[up + 1] : 0.0;
      double below = (dn > 0)         ? gVol[dn - 1] : 0.0;
      if(above > below && up < gRows - 1) { up++; acc += above; }
      else if(dn > 0)                     { dn--; acc += below; }
      else if(up < gRows - 1)             { up++; acc += above; }
      else break;
   }

   lv.poc = lo + step * (poc + 0.5);
   lv.vah = lo + step * (up  + 0.5);
   lv.val = lo + step * (dn  + 0.5);
   lv.ok  = true;

   gLo = lo; gStep = step;
   gPocIdx = poc; gVahIdx = up; gValIdx = dn;
   return n;
}

//+------------------------------------------------------------------+
//| Gambar                                                           |
//+------------------------------------------------------------------+
void Draw(datetime tNow)
{
   ObjectsDeleteAll(0, PFX);
   int ps = PeriodSeconds(_Period);

   if(gCur.ok)
   {
      datetime tR = (tNow > gCur.st) ? tNow : gCur.st;

      // Histogram: berangkat dari awal sesi ke kanan. Bagian naik dulu, lalu turun.
      if(ShowHistogram && gPocIdx >= 0 && gVol[gPocIdx] > 0.0)
      {
         double maxV    = gVol[gPocIdx];
         long   spanSec = (long)(tR - gCur.st);
         if(spanSec < ps) spanSec = ps;
         double wSec = spanSec * HistWidthPct / 100.0;

         for(int j = 0; j < gRows; j++)
         {
            if(gVol[j] <= 0.0)
               continue;
            bool     inVA = (j >= gValIdx && j <= gVahIdx);
            double   pLo  = gLo + gStep * j;
            double   pHi  = pLo + gStep;
            datetime t0   = gCur.st;
            datetime t1   = t0 + (int)MathRound(wSec * gUp[j] / maxV);
            datetime t2   = t1 + (int)MathRound(wSec * gDn[j] / maxV);
            if(t1 > t0) Rect(PFX + "H_U" + IntegerToString(j), t0, t1, pHi, pLo, inVA ? VAUpColor : UpColor);
            if(t2 > t1) Rect(PFX + "H_D" + IntegerToString(j), t1, t2, pHi, pLo, inVA ? VADownColor : DownColor);
         }
      }

      if(ShowCurLevels)
      {
         HLine(PFX + "C_POC", gCur.st, tR, gCur.poc, PocColor, PocWidth, STYLE_SOLID, ExtendCurRight);
         HLine(PFX + "C_VAH", gCur.st, tR, gCur.vah, VaColor,  1,        STYLE_SOLID, ExtendCurRight);
         HLine(PFX + "C_VAL", gCur.st, tR, gCur.val, VaColor,  1,        STYLE_SOLID, ExtendCurRight);
         if(ShowLabels)
         {
            Txt(PFX + "C_POC_t", tR, gCur.poc, "POC " + DoubleToString(gCur.poc, _Digits), PocColor);
            Txt(PFX + "C_VAH_t", tR, gCur.vah, "VAH " + DoubleToString(gCur.vah, _Digits), VaColor);
            Txt(PFX + "C_VAL_t", tR, gCur.val, "VAL " + DoubleToString(gCur.val, _Digits), VaColor);
         }
      }
   }

   if(ShowPrev)
   {
      for(int k = 0; k < gPrevCount; k++)
      {
         string   id  = "P" + IntegerToString(k);
         string   suf = (k == 0) ? "" : "-" + IntegerToString(k + 1);
         datetime tL  = ExtendPrevRight ? tNow : gPrev[k].en;
         HLine(PFX + id + "_POC", gPrev[k].st, gPrev[k].en, gPrev[k].poc, PrevPocColor, PrevWidth, STYLE_SOLID, ExtendPrevRight);
         HLine(PFX + id + "_VAH", gPrev[k].st, gPrev[k].en, gPrev[k].vah, PrevVaColor,  PrevWidth, STYLE_DASH,  ExtendPrevRight);
         HLine(PFX + id + "_VAL", gPrev[k].st, gPrev[k].en, gPrev[k].val, PrevVaColor,  PrevWidth, STYLE_DASH,  ExtendPrevRight);
         if(ShowLabels)
         {
            Txt(PFX + id + "_POC_t", tL, gPrev[k].poc, "pPOC" + suf + " " + DoubleToString(gPrev[k].poc, _Digits), PrevPocColor);
            Txt(PFX + id + "_VAH_t", tL, gPrev[k].vah, "pVAH" + suf + " " + DoubleToString(gPrev[k].vah, _Digits), PrevVaColor);
            Txt(PFX + id + "_VAL_t", tL, gPrev[k].val, "pVAL" + suf + " " + DoubleToString(gPrev[k].val, _Digits), PrevVaColor);
         }
      }
   }

   ChartRedraw();
}

void Rect(string nm, datetime t1, datetime t2, double p1, double p2, color clr)
{
   ObjectCreate(0, nm, OBJ_RECTANGLE, 0, t1, p1, t2, p2);
   ObjectSetInteger(0, nm, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, nm, OBJPROP_FILL,       true);
   ObjectSetInteger(0, nm, OBJPROP_BACK,       true);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);
}

void HLine(string nm, datetime t1, datetime t2, double p, color clr, int width, int style, bool ray)
{
   if(t2 <= t1)
      t2 = t1 + PeriodSeconds(_Period);
   ObjectCreate(0, nm, OBJ_TREND, 0, t1, p, t2, p);
   ObjectSetInteger(0, nm, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, nm, OBJPROP_WIDTH,      width);
   ObjectSetInteger(0, nm, OBJPROP_STYLE,      style);
   ObjectSetInteger(0, nm, OBJPROP_RAY_RIGHT,  ray);
   ObjectSetInteger(0, nm, OBJPROP_BACK,       false);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);
}

void Txt(string nm, datetime t, double p, string text, color clr)
{
   ObjectCreate(0, nm, OBJ_TEXT, 0, t, p);
   ObjectSetString(0,  nm, OBJPROP_TEXT,       text);
   ObjectSetString(0,  nm, OBJPROP_FONT,       "Arial");
   ObjectSetInteger(0, nm, OBJPROP_FONTSIZE,   LabelFontSize);
   ObjectSetInteger(0, nm, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, nm, OBJPROP_ANCHOR,     ANCHOR_LEFT_LOWER);
   ObjectSetInteger(0, nm, OBJPROP_BACK,       false);
   ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);
}

//+------------------------------------------------------------------+
//| Alert: candle close (index b) menyentuh level sesi sebelumnya     |
//+------------------------------------------------------------------+
void CheckTouch(int b, const datetime &time[], const double &high[], const double &low[])
{
   if(b < 0 || gPrevCount == 0 || !gCur.ok)
      return;
   // Hanya candle di dalam sesi berjalan: mencegah alert palsu di candle terakhir
   // sesi lama saat pergantian sesi, dan (mode Custom) di luar jam sesi.
   if(time[b] < gCur.st || time[b] >= gCur.en)
      return;

   string nm[3] = {"pPOC", "pVAH", "pVAL"};
   double lv[3];
   lv[0] = gPrev[0].poc;
   lv[1] = gPrev[0].vah;
   lv[2] = gPrev[0].val;

   for(int j = 0; j < 3; j++)
   {
      if(gAlerted[j] == gPrev[0].st)
         continue;
      if(low[b] <= lv[j] && high[b] >= lv[j])
      {
         gAlerted[j] = gPrev[0].st;
         string msg = StringFormat("SVP %s %s | sentuh %s %s | pVAH %s pPOC %s pVAL %s",
                                   _Symbol, TfName(), nm[j], DoubleToString(lv[j], _Digits),
                                   DoubleToString(lv[1], _Digits), DoubleToString(lv[0], _Digits),
                                   DoubleToString(lv[2], _Digits));
         Alert(msg);
         if(PushNotification)
            SendNotification(msg);
      }
   }
}
//+------------------------------------------------------------------+
