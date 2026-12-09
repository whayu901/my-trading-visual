//+------------------------------------------------------------------+
//|  AutoSR_MultiTF_SND.mq5                                          |
//|  Auto Support & Resistance Zone — H1, M30, M15, M5               |
//|                                                                  |
//|  Salinan yang disesuaikan dari AutoSR_MultiTF.mq5 (robentogo).   |
//|  File asli TIDAK diubah. Perbedaan:                              |
//|   1. Lebar zona dari ATR14 tiap TF (asli: tetap 2.1 x 10 point,  |
//|      di XAU 3 digit = cuma +/- $0.021, nyaris garis).            |
//|   2. Hanya bar yang sudah close (asli ikut bar berjalan -> zona  |
//|      bisa muncul/hilang di tengah candle).                       |
//|   3. Zona yang sudah ditembus CLOSE disembunyikan.               |
//|   4. Zona HTF diperpanjang ke kanan sampai candle terbaru.       |
//|   5. Pindai 300 bar per TF (asli 44 bar).                        |
//|   6. Kalau data TF besar belum ter-load, dicoba lagi tick        |
//|      berikutnya.                                                 |
//|   7. Warna support hijau, resistance pink.                       |
//|  v2.4 (4 Des 2026):                                              |
//|   8. Zona dari TF berbeda yang tumpang tindih DIGABUNG jadi satu |
//|      kotak, label menyebut semua TF-nya (mis. "H1+M15 S").       |
//|      Zona gabungan = level yang dilihat beberapa TF sekaligus.   |
//|   9. Label di ujung KANAN dekat harga sekarang, selalu terlihat. |
//+------------------------------------------------------------------+
#property copyright   "robentogo (asli) - penyesuaian snd"
#property version     "2.4"
#property indicator_chart_window
#property indicator_plots 0

//--- Input Parameters
input group "=== ZONE SETTINGS ==="
input int    SwingLookback    = 5;                 // Candle kiri/kanan untuk deteksi swing
input int    MaxZones         = 8;                 // Jumlah zona per timeframe
input int    BarsToScan       = 300;               // Bar per TF yang dipindai
input bool   UseATRWidth      = true;              // Lebar zona dari ATR14 (disarankan untuk XAU)
input double ZoneATRMult      = 0.25;              // Setengah tebal zona = ATR14 TF itu x nilai ini
input double ZoneWidthPips    = 2.1;               // Dipakai kalau UseATRWidth = false (cara asli)
input bool   HideBrokenZones  = true;              // Sembunyikan zona yang sudah ditembus close
input bool   MergeOverlap     = true;              // Gabung zona antar-TF yang tumpang tindih
input bool   ShowZoneLabel    = true;              // Tampilkan label TF di zona
input bool   LabelOnRight     = true;              // Label di ujung kanan (dekat harga sekarang)
input color  ColorSupport     = clrDarkSeaGreen;   // Warna Support
input color  ColorResistance  = clrLightPink;      // Warna Resistance

input group "=== TF Visibility ==="
input bool   ShowH1           = true;
input bool   ShowM30          = true;
input bool   ShowM15          = true;
input bool   ShowM5           = true;

//--- Globals
string PrefixName = "AutoSRsnd_";

struct SRZone
{
   double   top;
   double   bot;
   datetime t;      // awal kotak (waktu paling lama)
   int      mask;   // bit TF: 1=H1, 2=M30, 4=M15, 8=M5
};

//+------------------------------------------------------------------+
int OnInit()
{
   DrawAllZones();
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   DeleteAllZones();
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
   static datetime lastBar = 0;
   if(time[rates_total - 1] != lastBar)
   {
      DeleteAllZones();
      // lastBar hanya dicatat kalau semua TF berhasil digambar;
      // kalau data TF besar belum siap, coba lagi di tick berikutnya.
      if(DrawAllZones())
         lastBar = time[rates_total - 1];
   }
   return rates_total;
}

//+------------------------------------------------------------------+
bool DrawAllZones()
{
   SRZone sup[], res[];
   ArrayResize(sup, 0);
   ArrayResize(res, 0);

   bool ok = true;
   if(ShowH1)  ok = CollectZones(PERIOD_H1,  1, sup, res) && ok;
   if(ShowM30) ok = CollectZones(PERIOD_M30, 2, sup, res) && ok;
   if(ShowM15) ok = CollectZones(PERIOD_M15, 4, sup, res) && ok;
   if(ShowM5)  ok = CollectZones(PERIOD_M5,  8, sup, res) && ok;

   if(MergeOverlap)
   {
      MergeZones(sup);
      MergeZones(res);
   }

   datetime tEnd   = TimeCurrent() + PeriodSeconds(PERIOD_D1);
   datetime tLabel = iTime(_Symbol, _Period, 0) + 2 * PeriodSeconds(_Period);

   for(int i = 0; i < ArraySize(res); i++)
   {
      string nm = PrefixName + "R_" + IntegerToString(i);
      DrawRectZone(nm, res[i].t, res[i].top, tEnd, res[i].bot, ColorResistance);
      if(ShowZoneLabel)
         DrawLabel(nm + "_lbl", LabelOnRight ? tLabel : res[i].t, res[i].top,
                   MaskText(res[i].mask) + " R", ColorResistance, ANCHOR_LEFT_LOWER);
   }
   for(int i = 0; i < ArraySize(sup); i++)
   {
      string nm = PrefixName + "S_" + IntegerToString(i);
      DrawRectZone(nm, sup[i].t, sup[i].top, tEnd, sup[i].bot, ColorSupport);
      if(ShowZoneLabel)
         DrawLabel(nm + "_lbl", LabelOnRight ? tLabel : sup[i].t, sup[i].bot,
                   MaskText(sup[i].mask) + " S", ColorSupport, ANCHOR_LEFT_UPPER);
   }
   return ok;
}

//+------------------------------------------------------------------+
//| Kumpulkan zona satu TF (logika deteksi sama seperti v2.3)        |
//+------------------------------------------------------------------+
bool CollectZones(ENUM_TIMEFRAMES tf, int bit, SRZone &sup[], SRZone &res[])
{
   double h[], l[], c[];
   datetime tm[];
   ArraySetAsSeries(h,  true);
   ArraySetAsSeries(l,  true);
   ArraySetAsSeries(c,  true);
   ArraySetAsSeries(tm, true);

   // Mulai dari shift 1 = hanya bar yang sudah close (tidak repaint)
   int n = CopyHigh(_Symbol, tf, 1, BarsToScan, h);
   if(n <= SwingLookback * 2 + 15)
      return false;
   if(CopyLow(_Symbol,   tf, 1, n, l)  != n) return false;
   if(CopyClose(_Symbol, tf, 1, n, c)  != n) return false;
   if(CopyTime(_Symbol,  tf, 1, n, tm) != n) return false;

   double half;
   if(UseATRWidth)
   {
      double sum = 0.0;
      for(int i = 0; i < 14; i++)
         sum += MathMax(h[i] - l[i], MathMax(MathAbs(h[i] - c[i + 1]), MathAbs(l[i] - c[i + 1])));
      half = sum / 14.0 * ZoneATRMult;
   }
   else
      half = ZoneWidthPips * _Point * 10;

   // --- Swing HIGH (Resistance) ---
   int drawn = 0;
   for(int i = SwingLookback; i < n - SwingLookback && drawn < MaxZones; i++)
   {
      bool sw = true;
      for(int k = 1; k <= SwingLookback; k++)
         if(h[i] <= h[i - k] || h[i] <= h[i + k]) { sw = false; break; }
      if(!sw)
         continue;
      double top = h[i] + half, bot = h[i] - half;
      if(HideBrokenZones)
      {
         bool broken = false;
         for(int j = i - 1; j >= 0; j--)
            if(c[j] > top) { broken = true; break; }
         if(broken)
            continue;
      }
      AddZone(res, top, bot, tm[i + SwingLookback], bit);
      drawn++;
   }

   // --- Swing LOW (Support) ---
   drawn = 0;
   for(int i = SwingLookback; i < n - SwingLookback && drawn < MaxZones; i++)
   {
      bool sw = true;
      for(int k = 1; k <= SwingLookback; k++)
         if(l[i] >= l[i - k] || l[i] >= l[i + k]) { sw = false; break; }
      if(!sw)
         continue;
      double top = l[i] + half, bot = l[i] - half;
      if(HideBrokenZones)
      {
         bool broken = false;
         for(int j = i - 1; j >= 0; j--)
            if(c[j] < bot) { broken = true; break; }
         if(broken)
            continue;
      }
      AddZone(sup, top, bot, tm[i + SwingLookback], bit);
      drawn++;
   }
   return true;
}

void AddZone(SRZone &arr[], double top, double bot, datetime t, int mask)
{
   int k = ArraySize(arr);
   ArrayResize(arr, k + 1);
   arr[k].top  = top;
   arr[k].bot  = bot;
   arr[k].t    = t;
   arr[k].mask = mask;
}

//+------------------------------------------------------------------+
//| Gabung zona yang tumpang tindih (urut dari bawah ke atas)        |
//+------------------------------------------------------------------+
void MergeZones(SRZone &z[])
{
   int n = ArraySize(z);
   if(n < 2)
      return;

   // insertion sort berdasarkan batas bawah
   for(int i = 1; i < n; i++)
   {
      SRZone cur = z[i];
      int j = i - 1;
      while(j >= 0 && z[j].bot > cur.bot)
      {
         z[j + 1] = z[j];
         j--;
      }
      z[j + 1] = cur;
   }

   SRZone out[];
   ArrayResize(out, 0);
   SRZone acc = z[0];
   for(int i = 1; i < n; i++)
   {
      if(z[i].bot <= acc.top)            // bersentuhan / tumpang tindih
      {
         acc.top  = MathMax(acc.top, z[i].top);
         acc.t    = (z[i].t < acc.t) ? z[i].t : acc.t;
         acc.mask = acc.mask | z[i].mask;
      }
      else
      {
         AddZone(out, acc.top, acc.bot, acc.t, acc.mask);
         acc = z[i];
      }
   }
   AddZone(out, acc.top, acc.bot, acc.t, acc.mask);

   ArrayResize(z, ArraySize(out));
   for(int i = 0; i < ArraySize(out); i++)
      z[i] = out[i];
}

string MaskText(int mask)
{
   string s = "";
   if((mask & 1) != 0) s += (s == "" ? "" : "+") + "H1";
   if((mask & 2) != 0) s += (s == "" ? "" : "+") + "M30";
   if((mask & 4) != 0) s += (s == "" ? "" : "+") + "M15";
   if((mask & 8) != 0) s += (s == "" ? "" : "+") + "M5";
   return s;
}

//+------------------------------------------------------------------+
void DrawRectZone(string name, datetime t1, double price1,
                  datetime t2, double price2, color clr)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);

   ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, price1, t2, price2);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_FILL,       true);
   ObjectSetInteger(0, name, OBJPROP_BACK,       true);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN,     true);
   ObjectSetInteger(0, name, OBJPROP_WIDTH,      1);
   ObjectSetInteger(0, name, OBJPROP_STYLE,      STYLE_SOLID);
}

//+------------------------------------------------------------------+
void DrawLabel(string name, datetime t, double price, string text, color clr, ENUM_ANCHOR_POINT anchor)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);

   ObjectCreate(0, name, OBJ_TEXT, 0, t, price);
   ObjectSetString(0,  name, OBJPROP_TEXT,       text);
   ObjectSetString(0,  name, OBJPROP_FONT,       "Arial Bold");
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   9);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR,     anchor);
   ObjectSetInteger(0, name, OBJPROP_BACK,       false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN,     true);
}

//+------------------------------------------------------------------+
void DeleteAllZones()
{
   int total = ObjectsTotal(0, 0, -1);
   for(int i = total - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, 0, -1);
      if(StringFind(name, PrefixName) == 0)
         ObjectDelete(0, name);
   }
}
//+------------------------------------------------------------------+
