//+------------------------------------------------------------------+
//|  AutoSR_MultiTF.mq5                                              |
//|  Auto Support & Resistance Zone — H1, M30, M15, M5              |
//+------------------------------------------------------------------+
#property copyright   "robentogo"
#property version     "2.2"
#property indicator_chart_window
#property indicator_plots 0

//--- Input Parameters
input group "=== ZONE SETTINGS ==="
input int    SwingLookback    = 5;                 // Candle kiri/kanan untuk deteksi swing
input int    MaxZones         = 8;                 // Jumlah zona per timeframe
input double ZoneWidthPips    = 2.1;               // Ketebalan zona (dalam points x10)
input bool   ShowZoneLabel    = true;              // Tampilkan label TF di zona
input color  ColorSupport     = clrPaleVioletRed;  // Warna Support (pink tua)
input color  ColorResistance  = clrLightPink;      // Warna Resistance (pink muda)

input group "=== TF Visibility ==="
input bool   ShowH1           = true;
input bool   ShowM30          = true;
input bool   ShowM15          = true;
input bool   ShowM5           = true;

//--- Globals
string PrefixName = "AutoSR_";
double ZoneWidth;

//+------------------------------------------------------------------+
int OnInit()
{
   ZoneWidth = ZoneWidthPips * _Point * 10;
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
      lastBar = time[rates_total - 1];
      DeleteAllZones();
      DrawAllZones();
   }
   return rates_total;
}

//+------------------------------------------------------------------+
void DrawAllZones()
{
   if(ShowH1)  DrawZonesForTF(PERIOD_H1,  "H1");
   if(ShowM30) DrawZonesForTF(PERIOD_M30, "M30");
   if(ShowM15) DrawZonesForTF(PERIOD_M15, "M15");
   if(ShowM5)  DrawZonesForTF(PERIOD_M5,  "M5");
}

//+------------------------------------------------------------------+
void DrawZonesForTF(ENUM_TIMEFRAMES tf, string tfLabel)
{
   int barsNeeded = (MaxZones * 3) + (SwingLookback * 2) + 10;

   double highArr[], lowArr[];
   datetime timeArr[];
   ArraySetAsSeries(highArr, true);
   ArraySetAsSeries(lowArr,  true);
   ArraySetAsSeries(timeArr, true);

   int copied = CopyHigh(_Symbol, tf, 0, barsNeeded, highArr);
   if(copied <= 0) return;
   CopyLow(_Symbol,  tf, 0, barsNeeded, lowArr);
   CopyTime(_Symbol, tf, 0, barsNeeded, timeArr);

   int totalBars = copied;
   int zonesDrawn = 0;
   int idx = 0;

   // --- Deteksi Swing HIGH (Resistance) — pink muda ---
   for(int i = SwingLookback; i < totalBars - SwingLookback && zonesDrawn < MaxZones; i++)
   {
      bool isSwingHigh = true;
      for(int k = 1; k <= SwingLookback; k++)
      {
         if(highArr[i] <= highArr[i - k] || highArr[i] <= highArr[i + k])
         {
            isSwingHigh = false;
            break;
         }
      }
      if(isSwingHigh)
      {
         double top    = highArr[i] + ZoneWidth;
         double bottom = highArr[i] - ZoneWidth;
         datetime t1   = timeArr[i + SwingLookback];
         datetime t2   = timeArr[0];

         string objName = PrefixName + tfLabel + "_R_" + IntegerToString(idx++);
         DrawRectZone(objName, t1, top, t2, bottom, ColorResistance);

         if(ShowZoneLabel)
            DrawLabel(objName + "_lbl", t1, top, tfLabel + " R", ColorResistance);

         zonesDrawn++;
      }
   }

   // --- Deteksi Swing LOW (Support) — pink tua ---
   idx = 1000;
   zonesDrawn = 0;

   for(int i = SwingLookback; i < totalBars - SwingLookback && zonesDrawn < MaxZones; i++)
   {
      bool isSwingLow = true;
      for(int k = 1; k <= SwingLookback; k++)
      {
         if(lowArr[i] >= lowArr[i - k] || lowArr[i] >= lowArr[i + k])
         {
            isSwingLow = false;
            break;
         }
      }
      if(isSwingLow)
      {
         double top    = lowArr[i] + ZoneWidth;
         double bottom = lowArr[i] - ZoneWidth;
         datetime t1   = timeArr[i + SwingLookback];
         datetime t2   = timeArr[0];

         string objName = PrefixName + tfLabel + "_S_" + IntegerToString(idx++);
         DrawRectZone(objName, t1, top, t2, bottom, ColorSupport);

         if(ShowZoneLabel)
            DrawLabel(objName + "_lbl", t1, bottom, tfLabel + " S", ColorSupport);

         zonesDrawn++;
      }
   }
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
void DrawLabel(string name, datetime t, double price, string text, color clr)
{
   if(ObjectFind(0, name) >= 0)
      ObjectDelete(0, name);

   ObjectCreate(0, name, OBJ_TEXT, 0, t, price);
   ObjectSetString(0,  name, OBJPROP_TEXT,       text);
   ObjectSetString(0,  name, OBJPROP_FONT,       "Arial Bold");
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   11);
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
