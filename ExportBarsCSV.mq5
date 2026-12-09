//+------------------------------------------------------------------+
//| ExportBarsCSV.mq5                                                |
//| Export bar OHLC + tick volume + spread ke CSV untuk backtest.    |
//| Cara pakai: compile (F7) di MetaEditor, lalu drag script ini ke  |
//| chart XAUUSD. File muncul di folder MQL5\Files.                  |
//+------------------------------------------------------------------+
#property copyright "snd backtest"
#property version   "1.00"
#property script_show_inputs

input ENUM_TIMEFRAMES InpTF     = PERIOD_M5; // Timeframe
input int             InpMonths = 3;         // Berapa bulan ke belakang
input string          InpSymbol = "";        // Kosong = simbol chart ini

void OnStart()
  {
   string sym = (InpSymbol == "" ? _Symbol : InpSymbol);
   if(!SymbolSelect(sym, true))
     {
      Alert("Simbol tidak ditemukan: ", sym);
      return;
     }

   datetime to   = TimeCurrent();
   datetime from = to - (datetime)(InpMonths * 31 * 86400);

   // History di-download dari server saat diminta. Ulangi sampai rentang
   // awal terpenuhi (toleransi 7 hari untuk weekend/libur) atau 60 detik.
   MqlRates rates[];
   ArraySetAsSeries(rates, false);
   int got = -1;
   for(int attempt = 1; attempt <= 60 && !IsStopped(); attempt++)
     {
      got = CopyRates(sym, InpTF, from, to, rates);
      if(got > 0 && rates[0].time <= from + 7 * 86400)
         break;
      Comment("Menunggu history dari server... ", attempt, "/60  bar=", got);
      Sleep(1000);
     }
   Comment("");

   if(got <= 0)
     {
      Alert("Gagal ambil data ", sym, " error ", GetLastError(),
            ". Coba naikkan Tools > Options > Charts > Max bars in chart, lalu ulangi.");
      return;
     }

   int    digits    = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double point     = SymbolInfoDouble(sym, SYMBOL_POINT);
   int    gmtOffset = (int)(TimeTradeServer() - TimeGMT());
   gmtOffset        = (int)MathRound(gmtOffset / 1800.0) * 1800; // bulatkan ke 30 menit

   string tf = EnumToString(InpTF);
   StringReplace(tf, "PERIOD_", "");
   string d1 = TimeToString(rates[0].time, TIME_DATE);
   string d2 = TimeToString(rates[got - 1].time, TIME_DATE);
   StringReplace(d1, ".", "-");
   StringReplace(d2, ".", "-");
   string fname = sym + "_" + tf + "_" + d1 + "_" + d2 + ".csv";

   int h = FileOpen(fname, FILE_WRITE | FILE_CSV | FILE_ANSI, ',');
   if(h == INVALID_HANDLE)
     {
      Alert("Gagal membuat file ", fname, " error ", GetLastError());
      return;
     }
   FileWrite(h, "time_server", "unix_utc", "open", "high", "low", "close",
             "tick_volume", "spread_price");
   for(int i = 0; i < got; i++)
     {
      FileWrite(h,
                TimeToString(rates[i].time, TIME_DATE | TIME_MINUTES),
                (long)rates[i].time - gmtOffset,
                DoubleToString(rates[i].open, digits),
                DoubleToString(rates[i].high, digits),
                DoubleToString(rates[i].low, digits),
                DoubleToString(rates[i].close, digits),
                (long)rates[i].tick_volume,
                DoubleToString(rates[i].spread * point, digits));
     }
   FileClose(h);

   Alert(StringFormat("Selesai: %d bar %s %s (%s s/d %s), GMT offset server %+d jam. File: MQL5\\Files\\%s",
                      got, sym, tf, d1, d2, gmtOffset / 3600, fname));
  }
//+------------------------------------------------------------------+
