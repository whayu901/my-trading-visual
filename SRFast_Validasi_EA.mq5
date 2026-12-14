//+------------------------------------------------------------------+
//|  SRFast_Validasi_EA.mq5                                          |
//|  EA VALIDASI untuk Strategy Tester — TIDAK membuka order.         |
//|  Mengukur seberapa sering peristiwa SRFast_SND "benar":           |
//|                                                                  |
//|   SUPPORT HOLD / RESISTANCE HOLD (rejection di box S/R)          |
//|     Valid  = harga bergerak TargetATR x ATR14 menjauhi zona       |
//|              SEBELUM ada close yang menembus zona.                |
//|     Gagal  = close menembus zona lebih dulu.                     |
//|                                                                  |
//|   RBS / SBR (zona berbalik fungsi)                               |
//|     1) Retest? harga kembali menyentuh zona dalam RetestMaxBars.  |
//|     2) Kalau retest: Valid = ditolak (bergerak TargetATR x ATR    |
//|        searah flip) SEBELUM zona direbut kembali oleh close.      |
//|        Gagal = close kembali ke sisi semula (flip batal).         |
//|                                                                  |
//|   Ukuran pembanding (simetris): dari close peristiwa, mana yang   |
//|   kena duluan, +1 ATR searah atau -1 ATR melawan. Dibandingkan    |
//|   dengan bar ACAK (semua bar) di arah dan kondisi bias yang sama. |
//|                                                                  |
//|  Jalankan dengan Modelling "Open prices only" (cepat): EA hanya   |
//|  bekerja di candle yang sudah close.                              |
//|  Hasil: ringkasan di tab Journal + CSV per peristiwa di folder    |
//|  Common\Files (MetaQuotes\Terminal\Common\Files).                 |
//+------------------------------------------------------------------+
#property copyright   "snd"
#property version     "1.00"
#property description "Validasi SBR/RBS & rejection SRFast_SND tanpa membuka order"
#property tester_indicator "SRFast_SND.ex5"

enum ENUM_EA_BIAS { EA_BIAS_EMA = 0, EA_BIAS_SMA = 1 };

input group "=== Indikator SRFast_SND ==="
input bool            UseBiasFilter = true;            // (tidak dipakai untuk peristiwa mentah; diteruskan saja)
input ENUM_EA_BIAS    BiasType      = EA_BIAS_EMA;     // Tipe MA bias (untuk pemisahan searah/melawan bias)
input int             BiasLen       = 50;              // Panjang MA bias (default 50, sama dengan indikator)
input ENUM_TIMEFRAMES BiasTF        = PERIOD_CURRENT;  // TF bias (M15 = aturan "M15 DECIDES")

input group "=== Ukuran validasi ==="
input double TargetATR     = 1.0;   // Gerak yang dianggap "valid" (x ATR14)
input int    MaxBars       = 48;    // Batas waktu tunggu hasil (48 x M5 = 4 jam)
input int    RetestMaxBars = 48;    // Batas waktu tunggu retest setelah SBR/RBS
input bool   WriteCSV      = true;  // Tulis CSV per peristiwa ke Common\Files

input group "=== Pola rejection (wick + konfirmasi) ==="
input double WickMinRatio  = 0.5;   // Wick panjang: wick >= ini x panjang candle sentuhan
input double WickMinATR    = 0.3;   // ...dan wick >= ini x ATR14

// Tipe peristiwa
#define T_SUP   0   // support hold      (arah +1)
#define T_RES   1   // resistance hold   (arah -1)
#define T_RBS   2   // resistance jebol -> support (arah +1, tunggu retest)
#define T_SBR   3   // support jebol -> resistance (arah -1, tunggu retest)
#define T_RBSR  4   // retest RBS yang ditandai indikator (arah +1)
#define T_SBRR  5   // retest SBR yang ditandai indikator (arah -1)
string TNAME[6] = { "Support hold", "Resistance hold", "RBS (flip naik)", "SBR (flip turun)",
                    "Retest RBS (indikator)", "Retest SBR (indikator)" };

struct VCase
{
   int      type;
   int      dir;        // +1 naik, -1 turun
   datetime t0;
   int      age;        // bar berjalan sejak peristiwa / sejak retest
   int      phase;      // 0 = menunggu retest (khusus RBS/SBR), 1 = aktif
   double   zlo, zhi;   // zona
   double   entry, atr;
   bool     biasAligned;
   bool     done;
   // hasil
   int      zoneRes;    // 1 valid, -1 gagal, 0 timeout
   int      symRes;     // 1 searah dulu, -1 melawan dulu, 0 timeout
   bool     retested;
   bool     retestFail; // retest langsung close di sisi semula
   // pola (hanya peristiwa rejection: support/resistance hold & retest versi indikator)
   double   wickR, wickA; // wick candle sentuhan: rasio terhadap panjang candle, dan dalam ATR
   int      wickCat;      // 0 pendek, 1 panjang
   int      confCat;      // 0 tidak ada, 1 lemah (close searah), 2 kuat (close melewati ujung candle wick)
};

struct BCase { double entry, atr; int age; bool bull; bool done; };

int    hSR = INVALID_HANDLE, hATR = INVALID_HANDLE;
VCase  cases[];
BCase  base[];
int    fileH = INVALID_HANDLE;

// statistik: [type][0=searah bias,1=melawan bias]
int  nEvt[6][2], zValid[6][2], zFail[6][2], zTime[6][2];
int  sWin[6][2], sLoss[6][2];
int  nRetest[6][2], nRetestFail[6][2], nNoRetest[6][2];
int  TDIR[6] = { +1, -1, +1, -1, +1, -1 };   // arah tiap tipe peristiwa
// statistik pola rejection: [wick 0/1][konfirmasi 0/1/2][0=searah bias,1=melawan bias]
int  pN[2][3][2], pValid[2][3][2], pFail[2][3][2], pTime[2][3][2];
int  pWin[2][3][2], pLoss[2][3][2], pBuyDone[2][3][2], pSellDone[2][3][2];
string CONFNAME[3] = { "tanpa konfirmasi", "konfirmasi lemah", "konfirmasi kuat" };
// baseline acak: [0=bias bull,1=bias bear][0=naik dulu,1=turun dulu]
int  bUp[2], bDn[2];

//+------------------------------------------------------------------+
int OnInit()
{
   hSR = iCustom(_Symbol, _Period, "SRFast_SND",
                 true, 7, 2, 1.0,     // AutoSettings, ManualLookback, ManualVolLen, ManualBoxWidth
                 true,                // ShowMA200
                 UseBiasFilter,
                 (int)BiasType,
                 BiasLen,
                 BiasTF,
                 true,                // SkipNewLevel
                 false, false, false);// EnableAlerts, PushNotification, AlertContext
   hATR = iATR(_Symbol, _Period, 14);
   if(hSR == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("SRFast_Validasi_EA: gagal memuat SRFast_SND / ATR. Pastikan SRFast_SND.ex5 (versi dengan buffer peristiwa) ada di MQL5\\Indicators.");
      return INIT_FAILED;
   }
   ArrayInitialize(nEvt, 0);   ArrayInitialize(zValid, 0); ArrayInitialize(zFail, 0); ArrayInitialize(zTime, 0);
   ArrayInitialize(sWin, 0);   ArrayInitialize(sLoss, 0);
   ArrayInitialize(nRetest, 0); ArrayInitialize(nRetestFail, 0); ArrayInitialize(nNoRetest, 0);
   ArrayInitialize(bUp, 0);     ArrayInitialize(bDn, 0);
   ArrayInitialize(pN, 0);      ArrayInitialize(pValid, 0); ArrayInitialize(pFail, 0); ArrayInitialize(pTime, 0);
   ArrayInitialize(pWin, 0);    ArrayInitialize(pLoss, 0);
   ArrayInitialize(pBuyDone, 0); ArrayInitialize(pSellDone, 0);

   if(WriteCSV)
   {
      string fn = StringFormat("SRFast_validasi_%s_%s.csv", _Symbol, StringSubstr(EnumToString(_Period), 7));
      fileH = FileOpen(fn, FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
      if(fileH != INVALID_HANDLE)
         FileWrite(fileH, "waktu", "tipe", "arah", "searah_bias", "zona_bawah", "zona_atas", "atr",
                   "retest", "retest_langsung_gagal", "hasil_zona", "hasil_simetris", "bar",
                   "wick_rasio", "wick_atr", "wick", "konfirmasi");
   }
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnTick()
{
   static datetime lastBar = 0;
   datetime cur = iTime(_Symbol, _Period, 0);
   if(cur == 0 || cur == lastBar)
      return;
   lastBar = cur;
   if(BarsCalculated(hSR) <= 0)
      return;

   // candle yang baru close = shift 1
   double h = iHigh(_Symbol, _Period, 1), l = iLow(_Symbol, _Period, 1), c = iClose(_Symbol, _Period, 1);
   datetime t1 = iTime(_Symbol, _Period, 1);
   double atrA[], ev[], s[], s1[], r[], r1[];
   if(CopyBuffer(hATR, 0, 1, 1, atrA) != 1 || atrA[0] <= 0) return;
   if(CopyBuffer(hSR, 9,  1, 1, ev) != 1)
   {
      static bool warned = false;
      if(!warned)
      {
         warned = true;
         Print("SRFast_Validasi_EA: buffer peristiwa (9) SRFast_SND tidak terbaca. SRFast_SND.ex5 kemungkinan versi lama:",
               " buka SRFast_SND.mq5 di MetaEditor, tekan F7 (Compile), lalu ulangi test.");
      }
      return;
   }
   if(CopyBuffer(hSR, 10, 1, 1, s)  != 1) return;
   if(CopyBuffer(hSR, 11, 1, 1, s1) != 1) return;
   if(CopyBuffer(hSR, 12, 1, 1, r)  != 1) return;
   if(CopyBuffer(hSR, 13, 1, 1, r1) != 1) return;
   double atr = atrA[0];

   // 1) update peristiwa & baseline yang sedang berjalan (pakai candle ini)
   UpdateCases(h, l, c, atr);
   UpdateBase(h, l);

   // 2) baseline acak baru dari candle ini
   int mask = (int)ev[0];
   bool maOk = (mask & 128) != 0;
   bool bull = (mask & 64) != 0;
   if(maOk)
   {
      int k = ArraySize(base);
      ArrayResize(base, k + 1);
      base[k].entry = c; base[k].atr = atr; base[k].age = 0; base[k].bull = bull; base[k].done = false;
   }

   // 3) peristiwa baru di candle ini
   if(!maOk) return;
   bool okS = s[0]  != EMPTY_VALUE && s1[0] != EMPTY_VALUE;
   bool okR = r[0]  != EMPTY_VALUE && r1[0] != EMPTY_VALUE;

   // --- pola: candle sentuhan = shift 2 (menusuk zona), candle konfirmasi = shift 1 (peristiwa)
   double o1 = iOpen(_Symbol, _Period, 1);
   double o2 = iOpen(_Symbol, _Period, 2), h2 = iHigh(_Symbol, _Period, 2);
   double l2 = iLow(_Symbol, _Period, 2),  c2 = iClose(_Symbol, _Period, 2);
   double rng2 = h2 - l2;
   // BUY: wick bawah candle sentuhan; konfirmasi kuat = close di atas high candle sentuhan
   double wBuy  = MathMin(o2, c2) - l2;
   double wRBuy = rng2 > 0 ? wBuy / rng2 : 0.0;
   int    cBuy  = (c > h2) ? 2 : (c > o1 ? 1 : 0);
   // SELL: wick atas candle sentuhan; konfirmasi kuat = close di bawah low candle sentuhan
   double wSell  = h2 - MathMax(o2, c2);
   double wRSell = rng2 > 0 ? wSell / rng2 : 0.0;
   int    cSell  = (c < l2) ? 2 : (c < o1 ? 1 : 0);

   if((mask & 1)  && okS) AddCase(T_SUP,  +1, t1, s1[0], s[0],  c, atr, bull, 1, wRBuy,  wBuy  / atr, cBuy);
   if((mask & 2)  && okR) AddCase(T_RES,  -1, t1, r[0],  r1[0], c, atr, bull, 1, wRSell, wSell / atr, cSell);
   if((mask & 4)  && okR) AddCase(T_RBS,  +1, t1, r[0],  r1[0], c, atr, bull, 0, 0, 0, -1);
   if((mask & 8)  && okS) AddCase(T_SBR,  -1, t1, s1[0], s[0],  c, atr, bull, 0, 0, 0, -1);
   if((mask & 16) && okR) AddCase(T_RBSR, +1, t1, r[0],  r1[0], c, atr, bull, 1, wRBuy,  wBuy  / atr, cBuy);
   if((mask & 32) && okS) AddCase(T_SBRR, -1, t1, s1[0], s[0],  c, atr, bull, 1, wRSell, wSell / atr, cSell);

   // rapikan array sesekali
   if(ArraySize(cases) > 500) Compact();
   if(ArraySize(base)  > 2000) CompactBase();
}

//+------------------------------------------------------------------+
void AddCase(int type, int dir, datetime t0, double zlo, double zhi, double entry, double atr, bool bull, int phase,
             double wickR, double wickA, int confCat)
{
   int k = ArraySize(cases);
   ArrayResize(cases, k + 1);
   cases[k].type = type; cases[k].dir = dir; cases[k].t0 = t0; cases[k].age = 0;
   cases[k].phase = phase; cases[k].zlo = MathMin(zlo, zhi); cases[k].zhi = MathMax(zlo, zhi);
   cases[k].entry = entry; cases[k].atr = atr;
   cases[k].biasAligned = (dir > 0) == bull;
   cases[k].done = false; cases[k].zoneRes = 0; cases[k].symRes = 0;
   cases[k].retested = (phase == 1); cases[k].retestFail = false;
   cases[k].wickR = wickR; cases[k].wickA = wickA;
   cases[k].wickCat = (wickR >= WickMinRatio && wickA >= WickMinATR) ? 1 : 0;
   cases[k].confCat = confCat;   // -1 = bukan peristiwa rejection (flip SBR/RBS)
   nEvt[type][cases[k].biasAligned ? 0 : 1]++;
   if(confCat >= 0)
      pN[cases[k].wickCat][confCat][cases[k].biasAligned ? 0 : 1]++;
}

// Aturan: candle yang sama kena target & gagal -> dihitung gagal (konservatif)
void UpdateCases(double h, double l, double c, double atr)
{
   for(int i = 0; i < ArraySize(cases); i++)
   {
      if(cases[i].done) continue;
      int b = cases[i].biasAligned ? 0 : 1;
      int ty = cases[i].type;
      cases[i].age++;

      // --- fase tunggu retest (RBS / SBR)
      if(cases[i].phase == 0)
      {
         bool touch = cases[i].dir > 0 ? (l <= cases[i].zhi) : (h >= cases[i].zlo);
         if(touch)
         {
            cases[i].retested = true;
            nRetest[ty][b]++;
            bool back = cases[i].dir > 0 ? (c < cases[i].zlo) : (c > cases[i].zhi);
            if(back)
            {
               cases[i].retestFail = true;
               nRetestFail[ty][b]++;
               Finish(i, -1, 0);   // zona gagal; ukuran 1:1 tidak dihitung
               continue;
            }
            cases[i].phase = 1; cases[i].age = 0;
            cases[i].entry = c; cases[i].atr = atr;
         }
         else if(cases[i].age >= RetestMaxBars)
         {
            nNoRetest[ty][b]++;
            Finish(i, 0, 0);
         }
         continue;
      }

      // --- fase aktif
      double tgtUp  = cases[i].entry + TargetATR * cases[i].atr;
      double tgtDn  = cases[i].entry - TargetATR * cases[i].atr;
      bool hitFav   = cases[i].dir > 0 ? (h >= tgtUp) : (l <= tgtDn);
      bool hitAdv   = cases[i].dir > 0 ? (l <= tgtDn) : (h >= tgtUp);
      bool zoneBrk  = cases[i].dir > 0 ? (c < cases[i].zlo) : (c > cases[i].zhi);

      if(cases[i].symRes == 0)
      {
         if(hitAdv)      cases[i].symRes = -1;
         else if(hitFav) cases[i].symRes = 1;
      }
      if(cases[i].zoneRes == 0)
      {
         if(zoneBrk)     cases[i].zoneRes = -1;
         else if(hitFav) cases[i].zoneRes = 1;
      }
      if((cases[i].zoneRes != 0 && cases[i].symRes != 0) || cases[i].age >= MaxBars)
         Finish(i, cases[i].zoneRes, cases[i].symRes);
   }
}

void Finish(int i, int zoneRes, int symRes)
{
   cases[i].done = true;
   cases[i].zoneRes = zoneRes;
   cases[i].symRes  = symRes;
   int b = cases[i].biasAligned ? 0 : 1;
   int ty = cases[i].type;
   if(cases[i].retested)   // peristiwa tanpa retest tidak dinilai kualitas zonanya
   {
      if(zoneRes > 0) zValid[ty][b]++; else if(zoneRes < 0) zFail[ty][b]++; else zTime[ty][b]++;
      if(symRes > 0) sWin[ty][b]++;    else if(symRes < 0) sLoss[ty][b]++;
   }
   if(cases[i].confCat >= 0)   // statistik pola rejection
   {
      int w = cases[i].wickCat, cf = cases[i].confCat;
      if(zoneRes > 0) pValid[w][cf][b]++; else if(zoneRes < 0) pFail[w][cf][b]++; else pTime[w][cf][b]++;
      if(symRes != 0)
      {
         if(symRes > 0) pWin[w][cf][b]++; else pLoss[w][cf][b]++;
         if(cases[i].dir > 0) pBuyDone[w][cf][b]++; else pSellDone[w][cf][b]++;
      }
   }
   if(fileH != INVALID_HANDLE)
      FileWrite(fileH, TimeToString(cases[i].t0, TIME_DATE | TIME_MINUTES), TNAME[ty],
                cases[i].dir > 0 ? "naik" : "turun", cases[i].biasAligned ? "ya" : "tidak",
                DoubleToString(cases[i].zlo, _Digits), DoubleToString(cases[i].zhi, _Digits),
                DoubleToString(cases[i].atr, _Digits),
                cases[i].retested ? "ya" : "tidak", cases[i].retestFail ? "ya" : "tidak",
                zoneRes > 0 ? "valid" : (zoneRes < 0 ? "gagal" : "timeout"),
                symRes > 0 ? "searah" : (symRes < 0 ? "melawan" : (cases[i].retestFail ? "n/a" : "timeout")),
                cases[i].age,
                DoubleToString(cases[i].wickR, 2), DoubleToString(cases[i].wickA, 2),
                cases[i].confCat < 0 ? "-" : (cases[i].wickCat == 1 ? "panjang" : "pendek"),
                cases[i].confCat < 0 ? "-" : CONFNAME[cases[i].confCat]);
}

// Peluang acak "searah dulu" untuk arah & kondisi bias yang sama (dari baseline sejauh ini)
double BaseRate(int dir, bool aligned)
{
   // searah bias + arah naik => bias bull; melawan bias + arah naik => bias bear
   bool bull = (dir > 0) == aligned;
   int bi = bull ? 0 : 1;
   int tot = bUp[bi] + bDn[bi];
   if(tot == 0) return 0.5;
   return dir > 0 ? (double)bUp[bi] / tot : (double)bDn[bi] / tot;
}

void UpdateBase(double h, double l)
{
   for(int i = 0; i < ArraySize(base); i++)
   {
      if(base[i].done) continue;
      base[i].age++;
      double up = base[i].entry + TargetATR * base[i].atr;
      double dn = base[i].entry - TargetATR * base[i].atr;
      bool hu = h >= up, hd = l <= dn;
      int bi = base[i].bull ? 0 : 1;
      if(hu && hd)  { base[i].done = true; }          // ambigu: tidak dihitung
      else if(hu)   { bUp[bi]++; base[i].done = true; }
      else if(hd)   { bDn[bi]++; base[i].done = true; }
      else if(base[i].age >= MaxBars) base[i].done = true;
   }
}

void Compact()
{
   VCase tmp[];
   int n = 0;
   for(int i = 0; i < ArraySize(cases); i++)
      if(!cases[i].done) { ArrayResize(tmp, n + 1); tmp[n++] = cases[i]; }
   ArrayResize(cases, n);
   for(int i = 0; i < n; i++) cases[i] = tmp[i];
}

void CompactBase()
{
   BCase tmp[];
   int n = 0;
   for(int i = 0; i < ArraySize(base); i++)
      if(!base[i].done) { ArrayResize(tmp, n + 1); tmp[n++] = base[i]; }
   ArrayResize(base, n);
   for(int i = 0; i < n; i++) base[i] = tmp[i];
}

//+------------------------------------------------------------------+
string Pct(int a, int b) { return b > 0 ? StringFormat("%.1f%%", 100.0 * a / b) : "-"; }

void OnDeinit(const int reason)
{
   Print("================ SRFast VALIDASI: ", _Symbol, " ", EnumToString(_Period), " ================");
   PrintFormat("Target valid = %.2f ATR14, batas %d bar, retest maks %d bar. Bar acak: bias bull naik-dulu %s | bias bear turun-dulu %s",
               TargetATR, MaxBars, RetestMaxBars, Pct(bUp[0], bUp[0] + bDn[0]), Pct(bDn[1], bUp[1] + bDn[1]));
   for(int ty = 0; ty < 6; ty++)
   {
      for(int b = 0; b < 2; b++)
      {
         if(nEvt[ty][b] == 0) continue;
         int zDone = zValid[ty][b] + zFail[ty][b] + zTime[ty][b];
         int sDone = sWin[ty][b] + sLoss[ty][b];
         // pembanding: peluang bar acak bergerak searah dulu, arah & bias sama, dari SELURUH periode
         string baseTxt = StringFormat("%.1f%%", 100.0 * BaseRate(TDIR[ty], b == 0));
         string line = StringFormat("%-24s %-14s n=%4d", TNAME[ty], b == 0 ? "searah bias" : "melawan bias", nEvt[ty][b]);
         if(ty == T_RBS || ty == T_SBR)
            line += StringFormat(" | retest %s, langsung gagal %s, tak retest %s",
                                 Pct(nRetest[ty][b], nEvt[ty][b]), Pct(nRetestFail[ty][b], nRetest[ty][b]),
                                 Pct(nNoRetest[ty][b], nEvt[ty][b]));
         line += StringFormat(" | zona: valid %s gagal %s timeout %s",
                              Pct(zValid[ty][b], zDone), Pct(zFail[ty][b], zDone), Pct(zTime[ty][b], zDone));
         line += StringFormat(" | 1:1 searah-dulu %s vs acak %s (n=%d)", Pct(sWin[ty][b], sDone), baseTxt, sDone);
         Print(line);
      }
   }
   // --- pola rejection: wick x konfirmasi (support/resistance hold + retest SBR/RBS versi indikator)
   Print("---------------- POLA REJECTION (wick candle sentuhan x candle konfirmasi) ----------------");
   PrintFormat("Wick panjang = wick >= %.0f%% panjang candle DAN >= %.2f ATR. Konfirmasi kuat = close melewati ujung candle wick.",
               WickMinRatio * 100.0, WickMinATR);
   for(int w = 1; w >= 0; w--)
      for(int cf = 2; cf >= 0; cf--)
         for(int b = 0; b < 2; b++)
         {
            if(pN[w][cf][b] == 0) continue;
            int zDone = pValid[w][cf][b] + pFail[w][cf][b] + pTime[w][cf][b];
            int sDone = pWin[w][cf][b] + pLoss[w][cf][b];
            double expRate = 0.0;
            if(sDone > 0)
               expRate = (pBuyDone[w][cf][b] * BaseRate(+1, b == 0) + pSellDone[w][cf][b] * BaseRate(-1, b == 0)) / sDone;
            PrintFormat("wick %-7s + %-16s %-12s n=%4d | zona: valid %s gagal(lanjut tembus) %s timeout %s | 1:1 searah-dulu %s vs acak %s",
                        w == 1 ? "panjang" : "pendek", CONFNAME[cf], b == 0 ? "searah bias" : "melawan bias",
                        pN[w][cf][b], Pct(pValid[w][cf][b], zDone), Pct(pFail[w][cf][b], zDone), Pct(pTime[w][cf][b], zDone),
                        Pct(pWin[w][cf][b], sDone), sDone > 0 ? StringFormat("%.1f%%", 100.0 * expRate) : "-");
         }

   Print("Catatan: 'zona valid' = gerak ", DoubleToString(TargetATR, 2),
         " ATR menjauhi zona sebelum close menembus zona. '1:1 searah-dulu' dibandingkan dengan bar acak di arah & bias yang sama; selisih kecil = belum ada keunggulan.");
   if(fileH != INVALID_HANDLE)
   {
      FileClose(fileH);
      Print("CSV per peristiwa: folder Common\\Files (MetaQuotes\\Terminal\\Common\\Files)");
   }
   if(hSR  != INVALID_HANDLE) IndicatorRelease(hSR);
   if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
}
//+------------------------------------------------------------------+
