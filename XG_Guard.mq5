//+------------------------------------------------------------------+
//|                                                   XG_Guard.mq5   |
//|                     XG-Guard v1.0  -  XAUUSD cent-account EA     |
//+------------------------------------------------------------------+
/*
  XG-Guard v1.0
  Adaptive two-sided grid/basket EA for XAUUSD on a HEDGING cent account.
  Profile: low risk / low reward. Single file, plain functions + structs.

  !!! WARNING !!!
  This EA is UNTESTED. It has not been compiled against a live terminal
  nor run in the Strategy Tester by the author. A grid that wins small and
  often can lose big once. Before ANY live use (cent included) it must pass
  the Strategy Tester plan (real ticks, stress windows 2020-2025, judged on
  EQUITY drawdown, not balance drawdown), then >= 4 weeks forward on demo.

  The 10 logic modules
  --------------------
   1. Dual MA + ATR band      : EMA20 band +/- k*ATR on M15. Trend regime =
                                pullback entry on bias side; range regime =
                                mean-reversion entry at the outer band.
   2. ADX + Kaufman ER        : H1 regime classifier TREND / RANGE / CHAOS
                                (CHAOS = no new risk), with hysteresis.
   3. Adaptive geometric grid : step = max(min, ATR*mult) * growth^(n-1),
                                lots staged by growth^n (capped), max levels,
                                volatility throttle (ATR5/ATR50 + spread).
   4. Asymmetric DD brake     : equity-peak and daily DD tiers SOFT / HARD /
                                EMERGENCY; the side against the trend bias is
                                braked earlier (thresholds * factor < 1).
                                Worst-case check refuses unsafe lot/contract.
   5. Auto hedge + NY saver   : opposite hedge = ratio * net exposure when a
                                basket is deep and losing; unwind by combined
                                close, harvest, or hedge stop. Close-by used to
                                save spread. Rollover window (default 23:50-
                                00:15 server) blocks opens and defers non-
                                emergency closes while the spread is wide.
   6. Smart grid pruning      : close the worst position paired with enough
                                winners so the set nets >= a small positive.
   7. Virtual trailing        : hidden basket profit trailing + hidden
                                per-position ATR trailing (single-position
                                baskets and hedges). Broker only gets a far
                                catastrophe SL.
   8. "5h dynamic daily profit": INTERPRETATION CHOSEN (the name is ambiguous):
                                daily target = % of start-of-day balance scaled
                                by D1 ATR regime (frozen for the day). Hitting
                                it closes all and stops for the day. Plus a
                                ROLLING 5-HOUR window: if realized P/L in the
                                last 5h reaches a fraction of the target (or a
                                loss fraction), new baskets pause for a
                                cool-off. Option: fixed 5h trading session.
   9. News filter             : MQL5 Economic Calendar (USD, high impact),
                                blocks before/after, pre-news action. Calendar
                                does not work in the Tester -> manual list or
                                NFP rule fallback.
  10. Capital auto scaling    : base lot = InpBaseLot * stepped(capital /
                                base capital), clamped; locked per basket.

  Roles by MAGIC (comments are informational only):
    base+0 BUY basket | base+1 SELL basket | base+2 hedge of BUY basket (sell)
    base+3 hedge of SELL basket (buy).  Comment: "XG|B|L03".
*/
#property copyright   "XG-Guard"
#property version     "1.00"
#property description "XAUUSD cent-account adaptive grid/basket EA (10 modules). UNTESTED - run the tester plan before any live use."

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Enums                                                            |
//+------------------------------------------------------------------+
enum ENUM_XG_FRIDAY   { FM_NONE=0, FM_CLOSE_PROFITABLE=1, FM_CLOSE_ALL=2 };
enum ENUM_XG_WINDOW   { WIN_ROLLING_COOLOFF=0, WIN_FIXED_SESSION=1 };
enum ENUM_XG_EXIT     { EXIT_FIXED_TP=0, EXIT_TRAIL=1 };
enum ENUM_XG_NEWSIMP  { NI_HIGH_ONLY=0, NI_HIGH_MEDIUM=1 };
enum ENUM_XG_NEWSACT  { NA_NONE=0, NA_CLOSE_PROFITABLE=1, NA_CLOSE_ALL=2, NA_HEDGE_FLAT=3 };
enum ENUM_XG_FAILSAFE { FS_BLOCK_NEW=0, FS_IGNORE=1 };
enum ENUM_XG_TESTNEWS { TN_DISABLED=0, TN_MANUAL_LIST=1, TN_NFP_RULE=2 };
enum ENUM_XG_CAPSRC   { CAP_BALANCE=0, CAP_EQUITY=1, CAP_MIN=2 };

#define SIDE_BUY    0
#define SIDE_SELL   1
#define BIAS_NONE  -1
#define ROLE_B      0
#define ROLE_S      1
#define ROLE_HB     2
#define ROLE_HS     3
#define REG_CHAOS   0
#define REG_RANGE   1
#define REG_TREND   2
#define REG_UNDEF   3
#define TIER_NONE   0
#define TIER_SOFT   1
#define TIER_HARD   2

//+------------------------------------------------------------------+
//| Inputs                                                           |
//+------------------------------------------------------------------+
input group "=== General ==="
input long   InpMagicBase               = 7710000;
input string InpCommentPrefix           = "XG";
input double InpSlippagePrice           = 0.50;
input double InpMinMarginLevelAfterPct  = 600;
input bool   InpDebugLog                = false;

input group "=== Logic 1+2: Bias / Regime (ADX + Kaufman ER) / ATR band ==="
input ENUM_TIMEFRAMES InpRegimeTF       = PERIOD_H1;
input ENUM_TIMEFRAMES InpSignalTF       = PERIOD_M15;
input int    InpBiasFastEMA             = 20;
input int    InpBiasSlowEMA             = 50;
input int    InpBiasSlopeBars           = 3;
input double InpBiasMinSepATR           = 0.25;
input int    InpBandEMA                 = 20;
input int    InpBandATRPeriod           = 14;
input double InpBandKTrend              = 0.5;
input double InpBandKRange              = 1.5;
input bool   InpRequireRejectionClose   = true;
input bool   InpRangeAllowBothSides     = true;
input int    InpERPeriod                = 10;
input int    InpADXPeriod               = 14;
input double InpTrendADXMin             = 25;
input double InpTrendERMin              = 0.35;
input double InpRangeADXMax             = 20;
input double InpRangeERMax              = 0.25;
input double InpChaosVolRatio           = 1.8;
input double InpChaosVolRatioHard       = 2.3;
input double InpChaosERMax              = 0.30;
input int    InpRegimeConfirmBars       = 2;
input int    InpChaosConfirmBars        = 1;

input group "=== Logic 3: Adaptive geometric grid + volatility throttle ==="
input ENUM_TIMEFRAMES InpGridTF         = PERIOD_H1;
input int    InpGridATRPeriod           = 14;
input double InpGridStepATRMult         = 0.8;
input double InpGridMinStepPrice        = 4.0;
input double InpGridStepGrowth          = 1.3;
input int    InpGridMaxLevels           = 5;
input double InpLotGrowth               = 1.25;
input double InpMaxLevelLotMult         = 3.0;
input int    InpMaxBaskets              = 2;
input double InpMaxTotalLotsMult        = 12.0;
input int    InpMinSecondsBetweenAdds   = 300;
input double InpBasketTPATRMult         = 0.5;
input double InpBasketTPMinPrice        = 2.5;
input int    InpBasketMaxHours          = 72;
input double InpBreakevenBufferPct      = 0.01;
input int    InpThrottleFastATR         = 5;
input int    InpThrottleSlowATR         = 50;
input double InpThrottleRatio           = 1.5;
input double InpThrottleResumeRatio     = 1.3;
input double InpMaxSpreadPrice          = 0.40;
input double InpMaxSpreadATRFrac        = 0.08;

input group "=== Logic 4: Asymmetric DD brake + safety ==="
input double InpDDSoftPct               = 3.0;
input double InpDDHardPct               = 6.0;
input double InpDDEmergencyPct          = 10.0;
input double InpDailySoftPct            = 1.5;
input double InpDailyHardPct            = 3.0;
input double InpDailyEmergencyPct       = 4.0;
input double InpAgainstTrendFactor      = 0.6;
input double InpBasketMaxLossPctWith    = 4.0;
input double InpBasketMaxLossPctAgainst = 2.5;
input double InpMarginLevelHard         = 400;
input double InpMarginLevelEmergency    = 200;
input double InpMaxWorstCaseBasketPct   = 15.0;
input double InpCatSLD1ATRMult          = 1.5;
input double InpCatSLMinPrice           = 30.0;
input bool   InpUseCatSL                = true;
input bool   InpResetPeak               = false;
input bool   InpManualUnlock            = false;

input group "=== Logic 5a: Dynamic auto hedge ==="
input bool   InpUseHedge                = true;
input int    InpMaxHedgesPerBasket      = 1;
input int    InpHedgeTriggerLevels      = 5;
input double InpHedgeTriggerLossPct     = 2.0;
input double InpHedgeConfirmATR         = 0.3;
input double InpHedgeRatio              = 0.7;
input double InpHedgeTPATRMult          = 1.0;
input double InpHedgeSLATRMult          = 0.8;
input double InpHedgeUnwindNetPct       = 0.05;
input double InpHedgeMaxSpreadPrice     = 0.80;
input bool   InpUseCloseBy              = true;

input group "=== Logic 5b: Close-NY spread saver / weekend ==="
input string InpRolloverStart           = "23:50";
input string InpRolloverEnd             = "00:15";
input double InpRolloverMaxSpreadPrice  = 0.60;
input bool   InpPreRolloverCloseProfitable = true;
input int    InpPreRolloverCloseMin     = 10;
input double InpPreRolloverMinNetPct    = 0.01;
input int    InpFridayNoNewHour         = 20;
input ENUM_XG_FRIDAY InpFridayMode      = FM_CLOSE_ALL;
input string InpFridayCloseTime         = "21:30";
input int    InpMondayNoTradeMin        = 60;

input group "=== Logic 6: Smart grid pruning ==="
input bool   InpUsePruning              = true;
input int    InpPruneMinLevels          = 3;
input double InpPruneMinNetPct          = 0.02;
input double InpPruneMinNetPctHard      = 0.0;
input bool   InpPruneCrossBasket        = true;
input bool   InpPrunePartial            = true;
input int    InpPruneCooldownSec        = 60;
input bool   InpPruneUseHedgeProfit     = true;

input group "=== Logic 7: Virtual trailing ==="
input ENUM_XG_EXIT InpBasketExitMode    = EXIT_TRAIL;
input double InpBTrailGiveBackPct       = 30;
input double InpBTrailFloorPct          = 60;
input double InpPosTrailStartATR        = 0.5;
input double InpPosTrailDistATR         = 0.35;
input double InpPosTrailStepPrice       = 0.20;

input group "=== Logic 8: 5h dynamic daily profit ==="
input int    InpDayStartHourServer      = 0;
input double InpDailyTargetPct          = 0.6;
input bool   InpDailyScaleByATR         = true;
input double InpDailyScaleMin           = 0.6;
input double InpDailyScaleMax           = 1.5;
input int    InpATRScaleLookbackDays    = 50;
input bool   InpDailyTargetCloseAll     = true;
input ENUM_XG_WINDOW InpWindowMode      = WIN_ROLLING_COOLOFF;
input int    InpWindowHours             = 5;
input double InpWindowTargetFrac        = 0.4;
input double InpWindowLossFrac          = 0.5;
input int    InpCooloffMinutes          = 60;
input int    InpSessionStartHour        = 14;

input group "=== Logic 9: News filter ==="
input bool   InpUseNews                 = true;
input string InpNewsCurrency            = "USD";
input ENUM_XG_NEWSIMP InpNewsImportance = NI_HIGH_ONLY;
input int    InpNewsBeforeMin           = 30;
input int    InpNewsAfterMin            = 30;
input string InpNewsMajorKeywords       = "nonfarm;fomc;interest-rate-decision;cpi;powell";
input int    InpMajorBeforeMin          = 60;
input int    InpMajorAfterMin           = 60;
input ENUM_XG_NEWSACT InpNewsAction     = NA_CLOSE_PROFITABLE;
input int    InpNewsActionLeadMin       = 10;
input int    InpNewsRefreshMin          = 15;
input ENUM_XG_FAILSAFE InpNewsFailSafe  = FS_BLOCK_NEW;
input ENUM_XG_TESTNEWS InpTesterNewsMode = TN_MANUAL_LIST;
input string InpManualNewsTimes         = "";
input string InpNFPServerTime           = "15:30";

input group "=== Logic 10: Capital auto scaling ==="
input double InpBaseLot                 = 0.01;
input double InpBaseCapital             = 50000;
input ENUM_XG_CAPSRC InpCapitalSource   = CAP_MIN;
input double InpScaleStep               = 0.5;
input double InpMaxScaleFactor          = 3.0;
input double InpMaxBaseLot              = 0.05;
input double InpMinCapitalToTrade       = 40000;

//+------------------------------------------------------------------+
//| Structs                                                          |
//+------------------------------------------------------------------+
struct SPos
  {
   ulong    ticket;
   int      role;
   int      level;
   double   vol;
   double   open;
   datetime time;
   double   net;
   double   comm;
   double   sl;
   bool     parsed;
  };

struct SBasket
  {
   int      count;
   double   lots;
   double   net;
   double   deepest;
   int      maxLevel;
   datetime openTime;
   datetime lastAdd;
   double   minVol;
   double   l0Vol;
   int      hedgeCount;
   ulong    hedgeTicket;
   double   hedgeLots;
   double   hedgeNet;
   double   hedgeOpen;
  };

//+------------------------------------------------------------------+
//| Globals                                                          |
//+------------------------------------------------------------------+
CTrade   trade;
MqlTick  g_tick;
datetime g_now = 0, g_initTime = 0;
bool     g_isTester = false, g_isOptim = false, g_isVisual = false;
string   g_gvPrefix = "";

//--- symbol spec (CSym)
double   g_volMin = 0.01, g_volMax = 100, g_volStep = 0.01, g_tickSize = 0.01, g_vppl = 0;
int      g_lotDigits = 2, g_stopsLevel = 0, g_freezeLevel = 0, g_fillIdx = 0;
bool     g_closeByOK = false, g_vpplLogged = false;

//--- parsed times (minutes of day)
int      g_rollStartMin = 0, g_rollEndMin = 0, g_fridayCloseMin = 0, g_nfpMin = 0;

//--- indicator handles (CIndicators)
int hEmaBiasFast = INVALID_HANDLE, hEmaBiasSlow = INVALID_HANDLE, hAdx = INVALID_HANDLE;
int hAtrRegFast = INVALID_HANDLE, hAtrRegSlow = INVALID_HANDLE, hAtrReg = INVALID_HANDLE;
int hEmaBand = INVALID_HANDLE, hAtrBand = INVALID_HANDLE;
int hAtrThrFast = INVALID_HANDLE, hAtrThrSlow = INVALID_HANDLE;
int hAtrGrid = INVALID_HANDLE, hAtrD1 = INVALID_HANDLE;

//--- bars
datetime g_lastRegBar = 0, g_lastSigBar = 0, g_lastGridBar = 0, g_lastD1Bar = 0;
bool     g_warmDone = false, g_sigPending = false;

//--- regime (CRegime) / signal (CSignal)
int      g_regime = REG_CHAOS, g_lastRaw = REG_UNDEF, g_rawCount = 0, g_rawNow = REG_UNDEF, g_bias = BIAS_NONE;
double   g_adx = 0, g_er = 0, g_vr = 0;
double   g_bandC = 0, g_bandA = 0;
bool     g_sigBuy = false, g_sigSell = false;

//--- ATR caches
double   g_atrGrid = 0, g_atrD1 = 0, g_atrD1Mean = 0, g_thrRatio = 0;
bool     g_throttle = false;

//--- positions
SPos     g_pos[];
int      g_posCount = 0;
SBasket  g_bk[2];
bool     g_dirty = true;
double   g_totalLots = 0;

//--- per side state
double   g_trPeak[2], g_trAct[2];
bool     g_trOn[2];
int      g_maxLvlEver[2];
double   g_bkBase[2], g_bkAtrOpen[2];
datetime g_lastPrune[2];
int      g_tier[2], g_tierPrev[2];

//--- caches: entry commission, virtual SL, realized ring buffer
ulong    g_cT[];
double   g_cV[];
ulong    g_vT[];
double   g_vS[];
datetime g_rT[];
double   g_rV[];

//--- risk (CRisk)
double   g_bal = 0, g_eq = 0, g_spread = 0, g_ml = 1e9, g_peakEq = 0, g_ddO = 0, g_ddD = 0;
datetime g_dayKey = 0;
double   g_dayStartBal = 0, g_dayStartEq = 0, g_dailyTarget = 0, g_dayScale = 1.0;
int      g_dayDone = 0, g_dayLock = 0, g_emergLock = 0;
bool     g_pendingCloseAll = false;
datetime g_cooloffUntil = 0, g_rollResetTime = 0;
int      g_catHitSide = -1;
datetime g_lastCatFix = 0;

//--- session (CSession)
bool     g_inRollover = false, g_preRollover = false, g_fridayNoNew = false, g_mondayBlock = false;
bool     g_sessionOK = true, g_spreadOK = true;
double   g_maxSpread = 0;
datetime g_lastTickTime = 0, g_weekStart = 0;

//--- news (CNews)
datetime g_nT[];
string   g_nName[];
bool     g_nMajor[];
int      g_nCount = 0, g_nextNews = -1;
datetime g_lastNewsOK = 0, g_lastNewsRefresh = 0, g_lastNewsActT = 0;
bool     g_newsBlock = false, g_newsStale = false;

//--- misc
string   g_lastErr = "--", g_lastAct = "--";
uint     g_lastDashMs = 0, g_lastTickMs = 0;
datetime g_lastFlush = 0;

//--- counters
int      g_cntSoft = 0, g_cntHard = 0, g_cntEmerg = 0, g_cntBasketStop = 0, g_cntCatHit = 0;
int      g_cntHedgeOpen = 0, g_cntHedgeClose = 0, g_cntPrune = 0, g_cntBaskets = 0;
int      g_cntCooloff = 0, g_cntDailyTarget = 0, g_maxLevelsReached = 0;
double   g_maxLotsSim = 0, g_maxBasketAgeH = 0, g_maxFloatLossPct = 0;

//+------------------------------------------------------------------+
//| CLog                                                             |
//+------------------------------------------------------------------+
void LogI(string s)  { Print("[XG] ", s); }
void LogD(string s)  { if(InpDebugLog) Print("[XG][D] ", s); }
void SetErr(string s)
  {
   g_lastErr = TimeToString(g_now, TIME_MINUTES | TIME_SECONDS) + " " + s;
   Print("[XG][E] ", s);
  }
void SetAct(string s)
  {
   g_lastAct = s + " " + TimeToString(g_now, TIME_MINUTES | TIME_SECONDS);
   LogI(s);
  }

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
void PushU(ulong &a[], ulong x)        { int n = ArraySize(a); ArrayResize(a, n + 1); a[n] = x; }
void PushD(double &a[], double x)      { int n = ArraySize(a); ArrayResize(a, n + 1); a[n] = x; }
void PushT(datetime &a[], datetime x)  { int n = ArraySize(a); ArrayResize(a, n + 1); a[n] = x; }

double Clamp(double v, double lo, double hi) { return MathMax(lo, MathMin(hi, v)); }
int    IMax(int a, int b) { return (a > b) ? a : b; }
int    IMin(int a, int b) { return (a < b) ? a : b; }

//--- insertion sort of (ticket, value) pairs
void SortPair(ulong &t[], double &v[], bool asc)
  {
   int n = ArraySize(t);
   for(int i = 1; i < n; i++)
     {
      ulong  kt = t[i];
      double kv = v[i];
      int j = i - 1;
      while(j >= 0 && (asc ? (v[j] > kv) : (v[j] < kv)))
        {
         t[j + 1] = t[j];
         v[j + 1] = v[j];
         j--;
        }
      t[j + 1] = kt;
      v[j + 1] = kv;
     }
  }

datetime DateOnly(datetime t)   { long x = (long)t; return (datetime)(x - (x % 86400)); }
int MinuteOfDay(datetime t)     { MqlDateTime d; TimeToStruct(t, d); return d.hour * 60 + d.min; }
int DayOfWeekOf(datetime t)     { MqlDateTime d; TimeToStruct(t, d); return d.day_of_week; }
int HourOf(datetime t)          { MqlDateTime d; TimeToStruct(t, d); return d.hour; }

int ParseHHMM(string s)
  {
   string p[];
   int n = StringSplit(s, StringGetCharacter(":", 0), p);
   if(n != 2)
      return -1;
   int h = (int)StringToInteger(p[0]);
   int m = (int)StringToInteger(p[1]);
   if(h < 0 || h > 23 || m < 0 || m > 59)
      return -1;
   return h * 60 + m;
  }

//--- window [a,b) in minutes of day, may cross midnight
bool InWin(int t, int a, int b)
  {
   if(a == b)
      return false;
   if(a < b)
      return (t >= a && t < b);
   return (t >= a || t < b);
  }

string RoleCode(int r)
  {
   if(r == ROLE_B)  return "B";
   if(r == ROLE_S)  return "S";
   if(r == ROLE_HB) return "HB";
   return "HS";
  }
bool RoleIsBuy(int r)  { return (r == ROLE_B || r == ROLE_HS); }
int  RoleSide(int r)   { return (r == ROLE_B || r == ROLE_HB) ? SIDE_BUY : SIDE_SELL; }
int  HedgeRoleOf(int s){ return (s == SIDE_BUY) ? ROLE_HB : ROLE_HS; }

string RegName(int r)
  {
   if(r == REG_TREND) return "TREND";
   if(r == REG_RANGE) return "RANGE";
   if(r == REG_CHAOS) return "CHAOS";
   return "UNDEF";
  }
string TierName(int t)
  {
   if(t == TIER_HARD) return "HARD";
   if(t == TIER_SOFT) return "SOFT";
   return "NONE";
  }
string BiasName(int b)
  {
   if(b == SIDE_BUY)  return "BUY";
   if(b == SIDE_SELL) return "SELL";
   return "NONE";
  }

//+------------------------------------------------------------------+
//| CPersist - GlobalVariables                                       |
//+------------------------------------------------------------------+
string GVN(string k) { return g_gvPrefix + k; }
void   GVSet(string k, double v) { GlobalVariableSet(GVN(k), v); }
double GVGet(string k, double def)
  {
   if(GlobalVariableCheck(GVN(k)))
      return GlobalVariableGet(GVN(k));
   return def;
  }

void SaveTrail(int s)
  {
   string x = (s == SIDE_BUY) ? "B" : "S";
   GVSet("TRAIL_ON_" + x, g_trOn[s] ? 1.0 : 0.0);
   GVSet("TRAIL_PEAK_" + x, g_trPeak[s]);
   GVSet("TRAIL_ACT_" + x, g_trAct[s]);
  }

void SaveSide(int s)
  {
   string x = (s == SIDE_BUY) ? "B" : "S";
   GVSet("MAXLVL_" + x, (double)g_maxLvlEver[s]);
   GVSet("BASE_" + x, g_bkBase[s]);
   SaveTrail(s);
  }

void SaveAll()
  {
   GVSet("PEAK_EQ", g_peakEq);
   GVSet("DAY_KEY", (double)g_dayKey);
   GVSet("DAY_START_BAL", g_dayStartBal);
   GVSet("DAY_START_EQ", g_dayStartEq);
   GVSet("DAY_TARGET", g_dailyTarget);
   GVSet("DAY_SCALE", g_dayScale);
   GVSet("DAY_DONE", (double)g_dayDone);
   GVSet("DAY_LOCK", (double)g_dayLock);
   GVSet("EMERG_LOCK", (double)g_emergLock);
   GVSet("COOLOFF_UNTIL", (double)g_cooloffUntil);
   GVSet("LAST_NEWS_ACTION_T", (double)g_lastNewsActT);
   SaveSide(SIDE_BUY);
   SaveSide(SIDE_SELL);
  }

void LoadAll()
  {
   g_peakEq       = GVGet("PEAK_EQ", 0);
   g_dayKey       = (datetime)(long)GVGet("DAY_KEY", 0);
   g_dayStartBal  = GVGet("DAY_START_BAL", 0);
   g_dayStartEq   = GVGet("DAY_START_EQ", 0);
   g_dailyTarget  = GVGet("DAY_TARGET", 0);
   g_dayScale     = GVGet("DAY_SCALE", 1.0);
   g_dayDone      = (int)GVGet("DAY_DONE", 0);
   g_dayLock      = (int)GVGet("DAY_LOCK", 0);
   g_emergLock    = (int)GVGet("EMERG_LOCK", 0);
   g_cooloffUntil = (datetime)(long)GVGet("COOLOFF_UNTIL", 0);
   g_lastNewsActT = (datetime)(long)GVGet("LAST_NEWS_ACTION_T", 0);
   g_rollResetTime = (g_cooloffUntil > 0) ? (datetime)((long)g_cooloffUntil - (long)InpCooloffMinutes * 60) : (datetime)0;
   for(int s = 0; s < 2; s++)
     {
      string x = (s == SIDE_BUY) ? "B" : "S";
      g_trOn[s]       = (GVGet("TRAIL_ON_" + x, 0) > 0.5);
      g_trPeak[s]     = GVGet("TRAIL_PEAK_" + x, 0);
      g_trAct[s]      = GVGet("TRAIL_ACT_" + x, 0);
      g_maxLvlEver[s] = (int)GVGet("MAXLVL_" + x, -1);
      g_bkBase[s]     = GVGet("BASE_" + x, 0);
      g_bkAtrOpen[s]  = 0;
      g_lastPrune[s]  = 0;
      g_tier[s]       = TIER_NONE;
      g_tierPrev[s]   = TIER_NONE;
     }
  }

//+------------------------------------------------------------------+
//| CSym - symbol spec, VPPL, lot normalisation, filling             |
//+------------------------------------------------------------------+
void SymInit()
  {
   g_volMin   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   g_volMax   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   g_volStep  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(g_volStep <= 0)
      g_volStep = 0.01;
   g_lotDigits = (int)MathMax(0, MathCeil(-MathLog10(g_volStep) - 1e-9));
   g_tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(g_tickSize <= 0)
      g_tickSize = _Point;
   g_stopsLevel  = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   g_freezeLevel = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   long om = SymbolInfoInteger(_Symbol, SYMBOL_ORDER_MODE);
   g_closeByOK = (InpUseCloseBy && ((om & SYMBOL_ORDER_CLOSEBY) != 0));
   long fm = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
   if((fm & SYMBOL_FILLING_FOK) != 0)
      g_fillIdx = 0;
   else if((fm & SYMBOL_FILLING_IOC) != 0)
      g_fillIdx = 1;
   else
      g_fillIdx = 2;
   ApplyFilling();
  }

void ApplyFilling()
  {
   if(g_fillIdx == 0)
      trade.SetTypeFilling(ORDER_FILLING_FOK);
   else if(g_fillIdx == 1)
      trade.SetTypeFilling(ORDER_FILLING_IOC);
   else
      trade.SetTypeFilling(ORDER_FILLING_RETURN);
  }

void RotateFilling()
  {
   g_fillIdx = (g_fillIdx + 1) % 3;
   ApplyFilling();
  }

void CalcVPPL()
  {
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double v = 0;
   if(bid > 0 && OrderCalcProfit(ORDER_TYPE_BUY, _Symbol, 1.0, bid, bid + 1.0, v) && v > 0)
      g_vppl = v;
   else
     {
      double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tv > 0 && ts > 0)
         g_vppl = tv / ts;
     }
   if(g_vppl > 0 && !g_vpplLogged)
     {
      g_vpplLogged = true;
      LogI(StringFormat("0.01 lot per $1.00 move = %.4f %s   (expect ~1 on a cent-scaled contract; ~100 means 100x more risk per lot)",
                        g_vppl * 0.01, AccountInfoString(ACCOUNT_CURRENCY)));
     }
  }

double NormalizeLotDown(double v)
  {
   if(g_volStep <= 0)
      return 0;
   double l = MathFloor(v / g_volStep + 1e-9) * g_volStep;
   l = MathMin(l, g_volMax);
   if(l < g_volMin - 1e-9)
      return 0;
   return NormalizeDouble(l, g_lotDigits);
  }

double NormPrice(double p)
  {
   return NormalizeDouble(MathRound(p / g_tickSize) * g_tickSize, _Digits);
  }

double MoneyForMove(double lots, double dist) { return lots * dist * g_vppl; }

//+------------------------------------------------------------------+
//| CIndicators                                                      |
//+------------------------------------------------------------------+
bool CreateHandles()
  {
   hEmaBiasFast = iMA(_Symbol, InpRegimeTF, InpBiasFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   hEmaBiasSlow = iMA(_Symbol, InpRegimeTF, InpBiasSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   hAdx         = iADX(_Symbol, InpRegimeTF, InpADXPeriod);
   hAtrRegFast  = iATR(_Symbol, InpRegimeTF, 5);
   hAtrRegSlow  = iATR(_Symbol, InpRegimeTF, 50);
   hAtrReg      = iATR(_Symbol, InpRegimeTF, 14);
   hEmaBand     = iMA(_Symbol, InpSignalTF, InpBandEMA, 0, MODE_EMA, PRICE_CLOSE);
   hAtrBand     = iATR(_Symbol, InpSignalTF, InpBandATRPeriod);
   hAtrThrFast  = iATR(_Symbol, InpSignalTF, InpThrottleFastATR);
   hAtrThrSlow  = iATR(_Symbol, InpSignalTF, InpThrottleSlowATR);
   hAtrGrid     = iATR(_Symbol, InpGridTF, InpGridATRPeriod);
   hAtrD1       = iATR(_Symbol, PERIOD_D1, 14);
   if(hEmaBiasFast == INVALID_HANDLE || hEmaBiasSlow == INVALID_HANDLE || hAdx == INVALID_HANDLE ||
      hAtrRegFast == INVALID_HANDLE || hAtrRegSlow == INVALID_HANDLE || hAtrReg == INVALID_HANDLE ||
      hEmaBand == INVALID_HANDLE || hAtrBand == INVALID_HANDLE || hAtrThrFast == INVALID_HANDLE ||
      hAtrThrSlow == INVALID_HANDLE || hAtrGrid == INVALID_HANDLE || hAtrD1 == INVALID_HANDLE)
     {
      Print("[XG][E] indicator handle creation failed, err=", GetLastError());
      return false;
     }
   return true;
  }

void ReleaseHandles()
  {
   if(hEmaBiasFast != INVALID_HANDLE) IndicatorRelease(hEmaBiasFast);
   if(hEmaBiasSlow != INVALID_HANDLE) IndicatorRelease(hEmaBiasSlow);
   if(hAdx != INVALID_HANDLE)         IndicatorRelease(hAdx);
   if(hAtrRegFast != INVALID_HANDLE)  IndicatorRelease(hAtrRegFast);
   if(hAtrRegSlow != INVALID_HANDLE)  IndicatorRelease(hAtrRegSlow);
   if(hAtrReg != INVALID_HANDLE)      IndicatorRelease(hAtrReg);
   if(hEmaBand != INVALID_HANDLE)     IndicatorRelease(hEmaBand);
   if(hAtrBand != INVALID_HANDLE)     IndicatorRelease(hAtrBand);
   if(hAtrThrFast != INVALID_HANDLE)  IndicatorRelease(hAtrThrFast);
   if(hAtrThrSlow != INVALID_HANDLE)  IndicatorRelease(hAtrThrSlow);
   if(hAtrGrid != INVALID_HANDLE)     IndicatorRelease(hAtrGrid);
   if(hAtrD1 != INVALID_HANDLE)       IndicatorRelease(hAtrD1);
  }

//--- one buffer value, guarded by BarsCalculated
double Buf(int h, int b, int shift)
  {
   if(h == INVALID_HANDLE)
      return EMPTY_VALUE;
   int bc = BarsCalculated(h);
   if(bc < shift + 2)
      return EMPTY_VALUE;
   double a[];
   if(CopyBuffer(h, b, shift, 1, a) != 1)
      return EMPTY_VALUE;
   return a[0];
  }

//+------------------------------------------------------------------+
//| LOGIC 1+2: CRegime - bias, Kaufman ER, ADX, chaos                |
//+------------------------------------------------------------------+
bool ComputeBias(int sh, int &biasOut)
  {
   double f    = Buf(hEmaBiasFast, 0, sh);
   double s    = Buf(hEmaBiasSlow, 0, sh);
   double sOld = Buf(hEmaBiasSlow, 0, sh + InpBiasSlopeBars);
   double a    = Buf(hAtrReg, 0, sh);
   if(f == EMPTY_VALUE || s == EMPTY_VALUE || sOld == EMPTY_VALUE || a == EMPTY_VALUE)
      return false;
   double sep = MathAbs(f - s);
   biasOut = BIAS_NONE;
   if(f > s && s > sOld && sep >= InpBiasMinSepATR * a)
      biasOut = SIDE_BUY;
   else if(f < s && s < sOld && sep >= InpBiasMinSepATR * a)
      biasOut = SIDE_SELL;
   return true;
  }

bool ComputeER(int sh, double &er)
  {
   int n = InpERPeriod;
   double c[];
   if(CopyClose(_Symbol, InpRegimeTF, sh, n + 1, c) != n + 1)
      return false;
   // c[0] = Close[sh+n] (oldest), c[n] = Close[sh]
   double change = MathAbs(c[n] - c[0]);
   double vol = 0;
   for(int i = 1; i <= n; i++)
      vol += MathAbs(c[i] - c[i - 1]);
   er = (vol > 0) ? change / vol : 0.0;
   return true;
  }

bool ComputeRaw(int sh, int &raw, int &bias, double &adx, double &er, double &vr)
  {
   if(!ComputeBias(sh, bias))
      return false;
   if(!ComputeER(sh, er))
      return false;
   adx = Buf(hAdx, 0, sh);
   double af = Buf(hAtrRegFast, 0, sh);
   double as = Buf(hAtrRegSlow, 0, sh);
   if(adx == EMPTY_VALUE || af == EMPTY_VALUE || as == EMPTY_VALUE || as <= 0)
      return false;
   vr = af / as;
   if(vr >= InpChaosVolRatioHard || (vr >= InpChaosVolRatio && er < InpChaosERMax))
      raw = REG_CHAOS;
   else if(adx >= InpTrendADXMin && er >= InpTrendERMin && bias != BIAS_NONE)
      raw = REG_TREND;
   else if(adx <= InpRangeADXMax && er <= InpRangeERMax)
      raw = REG_RANGE;
   else
      raw = REG_UNDEF;
   return true;
  }

//--- hysteresis
void ApplyRaw(int raw)
  {
   if(raw == g_lastRaw)
      g_rawCount++;
   else
     {
      g_lastRaw  = raw;
      g_rawCount = 1;
     }
   if(raw == REG_UNDEF)
      return;
   int need = (raw == REG_CHAOS) ? InpChaosConfirmBars : InpRegimeConfirmBars;
   if(g_rawCount >= need)
      g_regime = raw;
  }

bool Warmup()
  {
   int raw, b;
   double adx, er, vr;
   for(int sh = InpRegimeConfirmBars + 3; sh >= 2; sh--)
     {
      if(!ComputeRaw(sh, raw, b, adx, er, vr))
         return false;
      ApplyRaw(raw);
     }
   return true;
  }

bool EvalRegime()
  {
   int raw, b;
   double adx, er, vr;
   if(!ComputeRaw(1, raw, b, adx, er, vr))
      return false;
   g_bias = b;
   g_adx = adx;
   g_er = er;
   g_vr = vr;
   g_rawNow = raw;
   ApplyRaw(raw);
   return true;
  }

//+------------------------------------------------------------------+
//| LOGIC 1: CSignal - EMA band +/- k*ATR triggers                   |
//+------------------------------------------------------------------+
bool EvalSignal()
  {
   double C    = Buf(hEmaBand, 0, 1);
   double A    = Buf(hAtrBand, 0, 1);
   double slow = Buf(hEmaBiasSlow, 0, 1);
   if(C == EMPTY_VALUE || A == EMPTY_VALUE || slow == EMPTY_VALUE)
      return false;
   double L  = iLow(_Symbol, InpSignalTF, 1);
   double H  = iHigh(_Symbol, InpSignalTF, 1);
   double Cl = iClose(_Symbol, InpSignalTF, 1);
   if(L <= 0 || H <= 0 || Cl <= 0)
      return false;
   g_bandC = C;
   g_bandA = A;
   g_sigBuy = false;
   g_sigSell = false;
   if(g_regime == REG_TREND)
     {
      double lo = C - InpBandKTrend * A;
      double hi = C + InpBandKTrend * A;
      if(g_bias == SIDE_BUY && L <= lo && (!InpRequireRejectionClose || Cl > lo) && Cl > slow)
         g_sigBuy = true;
      if(g_bias == SIDE_SELL && H >= hi && (!InpRequireRejectionClose || Cl < hi) && Cl < slow)
         g_sigSell = true;
     }
   else if(g_regime == REG_RANGE)
     {
      double lo = C - InpBandKRange * A;
      double hi = C + InpBandKRange * A;
      bool bOK = (InpRangeAllowBothSides || g_bias == SIDE_BUY);
      bool sOK = (InpRangeAllowBothSides || g_bias == SIDE_SELL);
      if(bOK && L <= lo && (!InpRequireRejectionClose || Cl > lo))
         g_sigBuy = true;
      if(sOK && H >= hi && (!InpRequireRejectionClose || Cl < hi))
         g_sigSell = true;
     }
   return true;
  }

bool EvalD1()
  {
   double a = Buf(hAtrD1, 0, 1);
   if(a == EMPTY_VALUE || a <= 0)
      return false;
   g_atrD1 = a;
   double arr[];
   int n = CopyBuffer(hAtrD1, 0, 1, InpATRScaleLookbackDays, arr);
   if(n > 0)
     {
      double sum = 0;
      for(int i = 0; i < n; i++)
         sum += arr[i];
      g_atrD1Mean = sum / n;
     }
   return true;
  }

//--- new-bar driven indicator refresh
void UpdateBars()
  {
   if(!g_warmDone)
      g_warmDone = Warmup();

   datetime t = iTime(_Symbol, InpRegimeTF, 0);
   if(t != 0 && t != g_lastRegBar && g_warmDone)
     {
      if(EvalRegime())
         g_lastRegBar = t;
     }

   t = iTime(_Symbol, InpGridTF, 0);
   if(t != 0 && (t != g_lastGridBar || g_atrGrid <= 0))
     {
      double a = Buf(hAtrGrid, 0, 1);
      if(a != EMPTY_VALUE && a > 0)
        {
         g_atrGrid = a;
         g_lastGridBar = t;
        }
     }

   t = iTime(_Symbol, PERIOD_D1, 0);
   if(t != 0 && t != g_lastD1Bar)
     {
      if(EvalD1())
         g_lastD1Bar = t;
      CalcVPPL();
     }

   t = iTime(_Symbol, InpSignalTF, 0);
   if(t != 0 && t != g_lastSigBar && g_lastRegBar != 0)
     {
      bool first = (g_lastSigBar == 0);
      if(EvalSignal())
        {
         g_lastSigBar = t;
         if(!first)              // never enter on stale bar right after attach
            g_sigPending = true;
        }
     }

   double f = Buf(hAtrThrFast, 0, 0);
   double s = Buf(hAtrThrSlow, 0, 0);
   if(f != EMPTY_VALUE && s != EMPTY_VALUE && s > 0)
      g_thrRatio = f / s;
  }

//+------------------------------------------------------------------+
//| Commission cache / virtual SL map / realized ring buffer         |
//+------------------------------------------------------------------+
double GetEntryComm(ulong tk)
  {
   int n = ArraySize(g_cT);
   for(int i = 0; i < n; i++)
      if(g_cT[i] == tk)
         return g_cV[i];
   double c = 0;
   bool found = false;
   if(HistorySelectByPosition(tk))
     {
      int d = HistoryDealsTotal();
      for(int j = 0; j < d; j++)
        {
         ulong dl = HistoryDealGetTicket(j);
         if(dl == 0)
            continue;
         if(HistoryDealGetInteger(dl, DEAL_ENTRY) == DEAL_ENTRY_IN)
           {
            c += HistoryDealGetDouble(dl, DEAL_COMMISSION) + HistoryDealGetDouble(dl, DEAL_FEE);
            found = true;
           }
        }
     }
   if(found)
     {
      PushU(g_cT, tk);
      PushD(g_cV, c);
     }
   return c;
  }

double GetVSL(ulong tk)
  {
   int n = ArraySize(g_vT);
   for(int i = 0; i < n; i++)
      if(g_vT[i] == tk)
         return g_vS[i];
   return 0;
  }

void SetVSL(ulong tk, double v)
  {
   int n = ArraySize(g_vT);
   for(int i = 0; i < n; i++)
      if(g_vT[i] == tk)
        {
         g_vS[i] = v;
         return;
        }
   PushU(g_vT, tk);
   PushD(g_vS, v);
  }

bool TicketInPos(ulong tk)
  {
   for(int i = 0; i < g_posCount; i++)
      if(g_pos[i].ticket == tk)
         return true;
   return false;
  }

void CleanCaches()
  {
   ulong nt[];
   double nv[];
   int n = ArraySize(g_cT);
   for(int i = 0; i < n; i++)
      if(TicketInPos(g_cT[i]))
        {
         PushU(nt, g_cT[i]);
         PushD(nv, g_cV[i]);
        }
   ArrayCopy(g_cT, nt);
   ArrayResize(g_cT, ArraySize(nt));
   ArrayCopy(g_cV, nv);
   ArrayResize(g_cV, ArraySize(nv));

   ulong vt[];
   double vs[];
   n = ArraySize(g_vT);
   for(int i = 0; i < n; i++)
      if(TicketInPos(g_vT[i]))
        {
         PushU(vt, g_vT[i]);
         PushD(vs, g_vS[i]);
        }
   ArrayCopy(g_vT, vt);
   ArrayResize(g_vT, ArraySize(vt));
   ArrayCopy(g_vS, vs);
   ArrayResize(g_vS, ArraySize(vs));
  }

bool OwnMagic(long mg) { return (mg >= InpMagicBase && mg <= InpMagicBase + 3); }

void RollAdd(datetime t, double v)
  {
   PushT(g_rT, t);
   PushD(g_rV, v);
  }

void RollPrune()
  {
   if(ArraySize(g_rT) < 200)
      return;
   datetime from = (datetime)((long)g_now - (long)InpWindowHours * 3600);
   datetime nt[];
   double nv[];
   int n = ArraySize(g_rT);
   for(int i = 0; i < n; i++)
      if(g_rT[i] >= from)
        {
         PushT(nt, g_rT[i]);
         PushD(nv, g_rV[i]);
        }
   ArrayCopy(g_rT, nt);
   ArrayResize(g_rT, ArraySize(nt));
   ArrayCopy(g_rV, nv);
   ArrayResize(g_rV, ArraySize(nv));
  }

double RollingSum()
  {
   datetime from = (datetime)((long)g_now - (long)InpWindowHours * 3600);
   if(g_rollResetTime > from)
      from = g_rollResetTime;
   double s = 0;
   int n = ArraySize(g_rT);
   for(int i = 0; i < n; i++)
      if(g_rT[i] > from)
         s += g_rV[i];
   return s;
  }

void RefillRolling()
  {
   ArrayResize(g_rT, 0);
   ArrayResize(g_rV, 0);
   datetime nowT = TimeCurrent();
   datetime from = (datetime)((long)nowT - (long)InpWindowHours * 3600);
   if(!HistorySelect(from, nowT + 60))
      return;
   int d = HistoryDealsTotal();
   for(int i = 0; i < d; i++)
     {
      ulong dl = HistoryDealGetTicket(i);
      if(dl == 0)
         continue;
      if(HistoryDealGetString(dl, DEAL_SYMBOL) != _Symbol)
         continue;
      if(!OwnMagic(HistoryDealGetInteger(dl, DEAL_MAGIC)))
         continue;
      long en = HistoryDealGetInteger(dl, DEAL_ENTRY);
      if(en == DEAL_ENTRY_OUT || en == DEAL_ENTRY_OUT_BY || en == DEAL_ENTRY_INOUT)
        {
         double v = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_SWAP) +
                    HistoryDealGetDouble(dl, DEAL_COMMISSION) + HistoryDealGetDouble(dl, DEAL_FEE);
         RollAdd((datetime)HistoryDealGetInteger(dl, DEAL_TIME), v);
        }
     }
  }

//+------------------------------------------------------------------+
//| State rebuild (positions -> baskets)                             |
//+------------------------------------------------------------------+
int ParseLevel(string cm, int role)
  {
   string p[];
   int n = StringSplit(cm, StringGetCharacter("|", 0), p);
   if(n < 3)
      return -1;
   if(p[0] != InpCommentPrefix)
      return -1;
   if(p[1] != RoleCode(role))
      return -1;
   if(StringLen(p[2]) < 2 || StringGetCharacter(p[2], 0) != 'L')
      return -1;
   int lv = (int)StringToInteger(StringSubstr(p[2], 1));
   if(lv < 0 || lv > 99)
      return -1;
   return lv;
  }

void AggregateBaskets()
  {
   ZeroMemory(g_bk[0]);
   ZeroMemory(g_bk[1]);
   g_bk[0].maxLevel = -1;
   g_bk[1].maxLevel = -1;
   g_totalLots = 0;
   for(int i = 0; i < g_posCount; i++)
     {
      int r = g_pos[i].role;
      g_totalLots += g_pos[i].vol;
      if(r == ROLE_B || r == ROLE_S)
        {
         int s = r;
         g_bk[s].count++;
         g_bk[s].lots += g_pos[i].vol;
         g_bk[s].net  += g_pos[i].net;
         if(g_bk[s].count == 1)
           {
            g_bk[s].deepest  = g_pos[i].open;
            g_bk[s].openTime = g_pos[i].time;
            g_bk[s].lastAdd  = g_pos[i].time;
            g_bk[s].minVol   = g_pos[i].vol;
           }
         else
           {
            if(s == SIDE_BUY)
               g_bk[s].deepest = MathMin(g_bk[s].deepest, g_pos[i].open);
            else
               g_bk[s].deepest = MathMax(g_bk[s].deepest, g_pos[i].open);
            if(g_pos[i].time < g_bk[s].openTime) g_bk[s].openTime = g_pos[i].time;
            if(g_pos[i].time > g_bk[s].lastAdd)  g_bk[s].lastAdd  = g_pos[i].time;
            g_bk[s].minVol = MathMin(g_bk[s].minVol, g_pos[i].vol);
           }
         if(g_pos[i].level > g_bk[s].maxLevel)
            g_bk[s].maxLevel = g_pos[i].level;
         if(g_pos[i].level == 0)
            g_bk[s].l0Vol = g_pos[i].vol;
        }
      else
        {
         int s = RoleSide(r);
         g_bk[s].hedgeCount++;
         g_bk[s].hedgeLots += g_pos[i].vol;
         g_bk[s].hedgeNet  += g_pos[i].net;
         if(g_bk[s].hedgeTicket == 0)
           {
            g_bk[s].hedgeTicket = g_pos[i].ticket;
            g_bk[s].hedgeOpen   = g_pos[i].open;
           }
        }
     }
  }

void RebuildState()
  {
   ArrayResize(g_pos, 0);
   g_posCount = 0;
   int total = PositionsTotal();
   for(int i = total - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      long mg = PositionGetInteger(POSITION_MAGIC);
      if(!OwnMagic(mg))
         continue;
      SPos p;
      ZeroMemory(p);
      p.ticket = tk;
      p.role   = (int)(mg - InpMagicBase);
      p.vol    = PositionGetDouble(POSITION_VOLUME);
      p.open   = PositionGetDouble(POSITION_PRICE_OPEN);
      p.time   = (datetime)PositionGetInteger(POSITION_TIME);
      p.sl     = PositionGetDouble(POSITION_SL);
      double pr = PositionGetDouble(POSITION_PROFIT);
      double sw = PositionGetDouble(POSITION_SWAP);
      string cm = PositionGetString(POSITION_COMMENT);
      p.level  = ParseLevel(cm, p.role);
      p.parsed = (p.level >= 0);
      p.comm   = GetEntryComm(tk);
      p.net    = pr + sw + 2.0 * p.comm;
      int n = ArraySize(g_pos);
      ArrayResize(g_pos, n + 1);
      g_pos[n] = p;
     }
   g_posCount = ArraySize(g_pos);

   //--- level fallback: if any position of a role has an unparsable comment,
   //    re-index that whole role by open time.
   for(int r = 0; r < 4; r++)
     {
      bool bad = false;
      int idx[];
      for(int i = 0; i < g_posCount; i++)
         if(g_pos[i].role == r)
           {
            int n = ArraySize(idx);
            ArrayResize(idx, n + 1);
            idx[n] = i;
            if(!g_pos[i].parsed)
               bad = true;
           }
      if(!bad)
         continue;
      int m = ArraySize(idx);
      for(int a = 1; a < m; a++)
        {
         int key = idx[a];
         int b = a - 1;
         while(b >= 0 && (g_pos[idx[b]].time > g_pos[key].time ||
                          (g_pos[idx[b]].time == g_pos[key].time && g_pos[idx[b]].ticket > g_pos[key].ticket)))
           {
            idx[b + 1] = idx[b];
            b--;
           }
         idx[b + 1] = key;
        }
      for(int a = 0; a < m; a++)
         g_pos[idx[a]].level = a;
     }

   AggregateBaskets();

   //--- per-side bookkeeping
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count == 0)
        {
         if(g_trOn[s] || g_trPeak[s] != 0 || g_maxLvlEver[s] != -1 || g_bkBase[s] != 0)
           {
            g_trOn[s] = false;
            g_trPeak[s] = 0;
            g_trAct[s] = 0;
            g_maxLvlEver[s] = -1;
            g_bkBase[s] = 0;
            g_bkAtrOpen[s] = 0;
            SaveSide(s);
           }
        }
      else
        {
         if(g_bk[s].maxLevel > g_maxLvlEver[s])
           {
            g_maxLvlEver[s] = g_bk[s].maxLevel;
            SaveSide(s);
           }
         if(g_bkBase[s] <= 0)
           {
            g_bkBase[s] = (g_bk[s].l0Vol > 0) ? g_bk[s].l0Vol : g_bk[s].minVol;
            SaveSide(s);
           }
         if(g_bkAtrOpen[s] <= 0)
            g_bkAtrOpen[s] = g_atrGrid;
         if(g_maxLvlEver[s] + 1 > g_maxLevelsReached)
            g_maxLevelsReached = g_maxLvlEver[s] + 1;
        }
     }
   if(g_totalLots > g_maxLotsSim)
      g_maxLotsSim = g_totalLots;
   CleanCaches();
  }

//--- cheap per-tick net refresh
void RefreshNets()
  {
   for(int i = 0; i < g_posCount; i++)
     {
      double c = GetEntryComm(g_pos[i].ticket);
      if(!PositionSelectByTicket(g_pos[i].ticket))
        {
         g_dirty = true;
         continue;
        }
      g_pos[i].net = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + 2.0 * c;
      g_pos[i].sl  = PositionGetDouble(POSITION_SL);
     }
   if(g_dirty)
     {
      RebuildState();
      g_dirty = false;
     }
   else
      AggregateBaskets();
  }

//--- live helpers (fresh, not from g_pos)
double LiveNet(ulong tk)
  {
   double c = GetEntryComm(tk);
   if(!PositionSelectByTicket(tk))
      return 0;
   return PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + 2.0 * c;
  }

void CollectAllOwn(ulong &buys[], ulong &sells[])
  {
   ArrayResize(buys, 0);
   ArrayResize(sells, 0);
   int total = PositionsTotal();
   for(int i = total - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      if(!OwnMagic(PositionGetInteger(POSITION_MAGIC)))
         continue;
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
         PushU(buys, tk);
      else
         PushU(sells, tk);
     }
  }

void CollectSide(int s, ulong &bt[], double &bn[], ulong &ht[], double &hn[])
  {
   ArrayResize(bt, 0);
   ArrayResize(bn, 0);
   ArrayResize(ht, 0);
   ArrayResize(hn, 0);
   ulong tks[];
   int roles[];
   int total = PositionsTotal();
   for(int i = total - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;
      long mg = PositionGetInteger(POSITION_MAGIC);
      if(!OwnMagic(mg))
         continue;
      int r = (int)(mg - InpMagicBase);
      if(r == s || r == HedgeRoleOf(s))
        {
         PushU(tks, tk);
         int n = ArraySize(roles);
         ArrayResize(roles, n + 1);
         roles[n] = r;
        }
     }
   int m = ArraySize(tks);
   for(int i = 0; i < m; i++)
     {
      double v = LiveNet(tks[i]);
      if(roles[i] == s)
        {
         PushU(bt, tks[i]);
         PushD(bn, v);
        }
      else
        {
         PushU(ht, tks[i]);
         PushD(hn, v);
        }
     }
  }

//+------------------------------------------------------------------+
//| CTradeX - open / close / partial / close-by with retries         |
//+------------------------------------------------------------------+
bool RcOK(uint rc)
  {
   return (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED);
  }

bool Retryable(uint rc)
  {
   return (rc == TRADE_RETCODE_REQUOTE || rc == TRADE_RETCODE_PRICE_CHANGED || rc == TRADE_RETCODE_PRICE_OFF ||
           rc == TRADE_RETCODE_TIMEOUT || rc == TRADE_RETCODE_TOO_MANY_REQUESTS || rc == TRADE_RETCODE_CONNECTION);
  }

double CatDist()
  {
   return MathMax(InpCatSLMinPrice, InpCatSLD1ATRMult * g_atrD1);
  }

//--- spread saver gate for every NON-emergency close (logic 5b)
bool CanCloseNE()
  {
   return !(g_inRollover && g_spread > InpRolloverMaxSpreadPrice);
  }

bool FreezeBlocked()
  {
   // assumes the position is selected
   if(g_freezeLevel <= 0)
      return false;
   double fz = g_freezeLevel * _Point;
   bool isBuy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
   double px = isBuy ? g_tick.bid : g_tick.ask;
   double sl = PositionGetDouble(POSITION_SL);
   double tp = PositionGetDouble(POSITION_TP);
   if(sl > 0 && MathAbs(px - sl) <= fz)
      return true;
   if(tp > 0 && MathAbs(px - tp) <= fz)
      return true;
   return false;
  }

bool SendOpen(int role, int level, double lots, string why)
  {
   if(lots < g_volMin - 1e-9)
      return false;
   bool isBuy = RoleIsBuy(role);
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t))
      return false;
   double price = isBuy ? t.ask : t.bid;
   ENUM_ORDER_TYPE ot = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

   //--- margin checks
   double m = 0;
   if(!OrderCalcMargin(ot, _Symbol, lots, price, m))
     {
      SetErr("OrderCalcMargin failed " + IntegerToString(GetLastError()));
      return false;
     }
   double freeM = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   if(freeM - m <= 0)
     {
      SetErr("No free margin for " + why);
      return false;
     }
   double curM = AccountInfoDouble(ACCOUNT_MARGIN);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   //--- [review fix] a hedge is risk-reducing and OrderCalcMargin over-states its
   //    margin on a hedging account: only refuse it near the emergency level
   bool isHedgeRole = (role == ROLE_HB || role == ROLE_HS);
   double mlFloor = isHedgeRole ? InpMarginLevelEmergency : InpMinMarginLevelAfterPct;
   if(curM + m > 0 && eq / (curM + m) * 100.0 < mlFloor)
     {
      SetErr("Projected margin level too low for " + why);
      return false;
     }

   string cm = InpCommentPrefix + "|" + RoleCode(role) + "|L" + StringFormat("%02d", level);
   double cd = CatDist();
   bool widened = false;
   trade.SetExpertMagicNumber((ulong)(InpMagicBase + role));

   for(int a = 0; a < 3; a++)
     {
      if(a > 0)
        {
         if(!SymbolInfoTick(_Symbol, t))
            break;
         price = isBuy ? t.ask : t.bid;
        }
      double sl = 0;
      if(InpUseCatSL)
        {
         double minD = (g_stopsLevel + 5) * _Point + (t.ask - t.bid);
         double d = MathMax(cd, minD);
         sl = NormPrice(isBuy ? price - d : price + d);
        }
      if(isBuy)
         trade.Buy(lots, _Symbol, price, sl, 0, cm);
      else
         trade.Sell(lots, _Symbol, price, sl, 0, cm);
      uint rc = trade.ResultRetcode();
      if(RcOK(rc))
        {
         g_dirty = true;
         LogD(StringFormat("OPEN %s %s L%02d %.2f @%.2f sl %.2f", why, RoleCode(role), level, lots, price, sl));
         return true;
        }
      if(rc == TRADE_RETCODE_INVALID_FILL)
        {
         RotateFilling();
         continue;
        }
      if(rc == TRADE_RETCODE_INVALID_STOPS && !widened)
        {
         cd = cd * 1.2 + g_stopsLevel * _Point;
         widened = true;
         continue;
        }
      if(Retryable(rc))
        {
         Sleep(300);
         continue;
        }
      SetErr(StringFormat("OPEN %s failed rc=%u %s", why, rc, trade.ResultRetcodeDescription()));
      g_dirty = true;
      return false;
     }
   SetErr("OPEN " + why + " failed after retries");
   g_dirty = true;
   return false;
  }

ulong Deviation() { return (ulong)MathMax(1, MathRound(InpSlippagePrice / _Point)); }

bool CloseTicket(ulong tk, bool emergency, string why)
  {
   int tries = emergency ? 5 : 3;
   for(int a = 0; a < tries; a++)
     {
      if(!PositionSelectByTicket(tk))
         return false;
      if(!emergency && FreezeBlocked())
         return false;
      trade.PositionClose(tk, Deviation());
      uint rc = trade.ResultRetcode();
      if(RcOK(rc))
        {
         g_dirty = true;
         return true;
        }
      if(rc == TRADE_RETCODE_INVALID_FILL)
        {
         RotateFilling();
         continue;
        }
      if(Retryable(rc) || emergency)
        {
         Sleep(300);
         SymbolInfoTick(_Symbol, g_tick);
         continue;
        }
      break;
     }
   SetErr(StringFormat("CLOSE %s #%I64u failed rc=%u", why, tk, trade.ResultRetcode()));
   g_dirty = true;
   return false;
  }

bool ClosePartialTicket(ulong tk, double vol, string why)
  {
   for(int a = 0; a < 3; a++)
     {
      if(!PositionSelectByTicket(tk))
         return false;
      if(FreezeBlocked())
         return false;
      trade.PositionClosePartial(tk, vol, Deviation());
      uint rc = trade.ResultRetcode();
      if(RcOK(rc))
        {
         g_dirty = true;
         return true;
        }
      if(rc == TRADE_RETCODE_INVALID_FILL)
        {
         RotateFilling();
         continue;
        }
      if(Retryable(rc))
        {
         Sleep(300);
         continue;
        }
      break;
     }
   SetErr(StringFormat("PARTIAL %s #%I64u failed rc=%u", why, tk, trade.ResultRetcode()));
   g_dirty = true;
   return false;
  }

bool CloseByT(ulong a, ulong b)
  {
   if(!g_closeByOK)
      return false;
   if(!PositionSelectByTicket(a) || !PositionSelectByTicket(b))
      return false;
   trade.PositionCloseBy(a, b);
   uint rc = trade.ResultRetcode();
   if(RcOK(rc))
     {
      g_dirty = true;
      return true;
     }
   LogD(StringFormat("CloseBy failed rc=%u", rc));
   return false;
  }

//--- close everything we own (used by emergency, daily target, Friday, news)
bool CloseAll(bool emergency, string why)
  {
   if(!emergency && !CanCloseNE())
      return false;
   bool sent = false;
   int passes = emergency ? 5 : 1;
   ulong buys[], sells[];
   for(int p = 0; p < passes; p++)
     {
      CollectAllOwn(buys, sells);
      if(ArraySize(buys) + ArraySize(sells) == 0)
         break;
      if(g_closeByOK)
        {
         int guard = 0;
         while(ArraySize(buys) > 0 && ArraySize(sells) > 0 && guard < 50)
           {
            guard++;
            if(CloseByT(buys[0], sells[0]))
               sent = true;
            else
               break;
            CollectAllOwn(buys, sells);
           }
        }
      CollectAllOwn(buys, sells);
      //--- [review fix] close best net first so a partial failure leaves
      //    realized profit rather than an unpaired realized loss
      ulong  at[];
      double av[];
      for(int i = 0; i < ArraySize(buys); i++)
        {
         PushU(at, buys[i]);
         PushD(av, LiveNet(buys[i]));
        }
      for(int i = 0; i < ArraySize(sells); i++)
        {
         PushU(at, sells[i]);
         PushD(av, LiveNet(sells[i]));
        }
      SortPair(at, av, false);
      for(int i = 0; i < ArraySize(at); i++)
         if(CloseTicket(at[i], emergency, why))
            sent = true;
     }
   if(sent)
      SetAct(why);
   return sent;
  }

//--- close one basket, optionally with its hedge (close-by first, logic 5a/10.4)
bool CloseBasket(int s, bool withHedge, bool emergency, string why)
  {
   if(!emergency && !CanCloseNE())
      return false;
   ulong bt[], ht[];
   double bn[], hn[];
   CollectSide(s, bt, bn, ht, hn);
   SortPair(bt, bn, true);       // worst first
   bool sent = false;
   if(withHedge && g_closeByOK && ArraySize(ht) > 0 && ArraySize(bt) > 0)
     {
      int bi = 0;
      for(int h = 0; h < ArraySize(ht); h++)
        {
         while(bi < ArraySize(bt) && PositionSelectByTicket(ht[h]))
           {
            if(!PositionSelectByTicket(bt[bi]))
              {
               bi++;
               continue;
              }
            if(CloseByT(ht[h], bt[bi]))
               sent = true;
            else
               break;
            if(!PositionSelectByTicket(bt[bi]))
               bi++;
           }
        }
     }
   //--- [review fix] bt is sorted worst-first for close-by pairing; close the
   //    rest best-first so an aborted sequence leaves realized profit, not loss
   for(int i = ArraySize(bt) - 1; i >= 0; i--)
      if(PositionSelectByTicket(bt[i]))
         if(CloseTicket(bt[i], emergency, why))
            sent = true;
   if(withHedge)
      for(int i = 0; i < ArraySize(ht); i++)
         if(PositionSelectByTicket(ht[i]))
            if(CloseTicket(ht[i], emergency, why))
               sent = true;
   if(sent)
      SetAct(why + (s == SIDE_BUY ? " BUY" : " SELL"));
   return sent;
  }

bool CloseHedges(int s, string why)
  {
   if(!CanCloseNE())
      return false;
   ulong bt[], ht[];
   double bn[], hn[];
   CollectSide(s, bt, bn, ht, hn);
   bool sent = false;
   for(int i = 0; i < ArraySize(ht); i++)
      if(CloseTicket(ht[i], false, why))
         sent = true;
   if(sent)
     {
      g_cntHedgeClose++;
      SetAct(why + (s == SIDE_BUY ? " (hedge of BUY)" : " (hedge of SELL)"));
     }
   return sent;
  }

//+------------------------------------------------------------------+
//| LOGIC 10: CScaler - capital auto scaling                         |
//+------------------------------------------------------------------+
double CalcBaseLot()
  {
   double cap = g_bal;
   if(InpCapitalSource == CAP_EQUITY)
      cap = g_eq;
   else if(InpCapitalSource == CAP_MIN)
      cap = MathMin(g_bal, g_eq);
   double factor = cap / InpBaseCapital;
   factor = MathFloor(factor / InpScaleStep + 1e-9) * InpScaleStep;
   factor = MathMin(factor, InpMaxScaleFactor);
   if(g_tier[0] >= TIER_SOFT || g_tier[1] >= TIER_SOFT)
      factor *= 0.5;
   double lot = MathMin(InpBaseLot * factor, InpMaxBaseLot);
   lot = MathFloor(lot / g_volStep + 1e-9) * g_volStep;
   lot = MathMin(lot, g_volMax);
   if(lot < g_volMin - 1e-9)
      lot = (cap >= InpMinCapitalToTrade) ? g_volMin : 0.0;
   return NormalizeDouble(lot, g_lotDigits);
  }

//+------------------------------------------------------------------+
//| LOGIC 3: grid lot staging + LOGIC 4 worst-case check             |
//+------------------------------------------------------------------+
double LotForLevel(double base, int n)
  {
   if(n < 0)
      n = 0;
   double v = MathMin(base * MathPow(InpLotGrowth, n), base * InpMaxLevelLotMult);
   double l = NormalizeLotDown(v);
   if(l < g_volMin)
      l = g_volMin;
   return l;
  }

int EffMaxLevels(double base)
  {
   if(g_vppl <= 0 || g_bal <= 0 || base <= 0)
      return 0;
   double cd = CatDist();
   for(int L = InpGridMaxLevels; L >= 1; L--)
     {
      double sum = 0;
      for(int n = 0; n < L; n++)
         sum += LotForLevel(base, n);
      double wc = cd * g_vppl * sum;
      if(wc / g_bal * 100.0 <= InpMaxWorstCaseBasketPct)
         return L;
     }
   return 0;
  }

double WorstCasePct(double base, int L)
  {
   if(g_vppl <= 0 || g_bal <= 0 || base <= 0 || L <= 0)
      return 0;
   double sum = 0;
   for(int n = 0; n < L; n++)
      sum += LotForLevel(base, n);
   return CatDist() * g_vppl * sum / g_bal * 100.0;
  }

double SideFactor(int s)
  {
   return (g_bias != BIAS_NONE && s != g_bias) ? InpAgainstTrendFactor : 1.0;
  }

int TierOf(double x, double a, double b)
  {
   if(x >= b) return TIER_HARD;
   if(x >= a) return TIER_SOFT;
   return TIER_NONE;
  }

double PruneMinNet(int s)
  {
   return g_bal * ((g_tier[s] == TIER_HARD) ? InpPruneMinNetPctHard : InpPruneMinNetPct) / 100.0;
  }

//+------------------------------------------------------------------+
//| LOGIC 8: day rollover + daily target scaling                     |
//+------------------------------------------------------------------+
void DayRolloverCheck()
  {
   datetime dk = DateOnly((datetime)((long)g_now - (long)InpDayStartHourServer * 3600));
   if(dk == g_dayKey)
      return;
   g_dayKey = dk;
   g_dayStartBal = g_bal;
   g_dayStartEq  = g_eq;
   g_dayDone = 0;
   g_dayLock = 0;
   g_pendingCloseAll = false;
   double sc = 1.0;
   if(InpDailyScaleByATR && g_atrD1 > 0 && g_atrD1Mean > 0)
      sc = Clamp(g_atrD1 / g_atrD1Mean, InpDailyScaleMin, InpDailyScaleMax);
   g_dayScale = sc;
   g_dailyTarget = g_dayStartBal * InpDailyTargetPct / 100.0 * sc;
   SaveAll();
   if(g_isTester && InpTesterNewsMode == TN_NFP_RULE)
      BuildTesterNews();
   CalcVPPL();
   LogD(StringFormat("New day: start bal %.2f target %.2f (x%.2f)", g_dayStartBal, g_dailyTarget, sc));
  }

//+------------------------------------------------------------------+
//| LOGIC 9: CNews                                                   |
//+------------------------------------------------------------------+
void NewsClear()
  {
   ArrayResize(g_nT, 0);
   ArrayResize(g_nName, 0);
   ArrayResize(g_nMajor, 0);
   g_nCount = 0;
  }

void NewsAdd(datetime t, string name, bool major)
  {
   int n = g_nCount;
   ArrayResize(g_nT, n + 1);
   ArrayResize(g_nName, n + 1);
   ArrayResize(g_nMajor, n + 1);
   g_nT[n] = t;
   g_nName[n] = name;
   g_nMajor[n] = major;
   g_nCount = n + 1;
  }

bool IsMajorCode(string code)
  {
   string c = code;
   StringToLower(c);
   string kw[];
   int n = StringSplit(InpNewsMajorKeywords, StringGetCharacter(";", 0), kw);
   for(int i = 0; i < n; i++)
     {
      string k = kw[i];
      StringTrimLeft(k);
      StringTrimRight(k);
      StringToLower(k);
      if(StringLen(k) > 0 && StringFind(c, k) >= 0)
         return true;
     }
   return false;
  }

void NewsRefreshLive()
  {
   g_lastNewsRefresh = TimeCurrent();
   if(!InpUseNews)
      return;
   MqlCalendarValue vals[];
   datetime nowT = TimeTradeServer();
   if(nowT == 0)
      nowT = TimeCurrent();
   int maxAfter = IMax(InpNewsAfterMin, InpMajorAfterMin);
   datetime from = (datetime)((long)nowT - (long)maxAfter * 60);
   datetime to   = (datetime)((long)nowT + 24 * 3600);
   ResetLastError();
   if(!CalendarValueHistory(vals, from, to, NULL, InpNewsCurrency))
     {
      LogD("CalendarValueHistory failed err=" + IntegerToString(GetLastError()));
      return;
     }
   NewsClear();
   int n = ArraySize(vals);
   for(int i = 0; i < n; i++)
     {
      MqlCalendarEvent ev;
      if(!CalendarEventById(vals[i].event_id, ev))
         continue;
      bool keep = (ev.importance == CALENDAR_IMPORTANCE_HIGH) ||
                  (InpNewsImportance == NI_HIGH_MEDIUM && ev.importance == CALENDAR_IMPORTANCE_MODERATE);
      if(!keep)
         continue;
      NewsAdd(vals[i].time, ev.name, IsMajorCode(ev.event_code));
     }
   g_lastNewsOK = TimeCurrent();
  }

datetime FirstFriday(int year, int mon, int minuteOfDay)
  {
   MqlDateTime d;
   ZeroMemory(d);
   d.year = year;
   d.mon = mon;
   d.day = 1;
   datetime t = StructToTime(d);
   MqlDateTime x;
   TimeToStruct(t, x);
   int add = (5 - x.day_of_week + 7) % 7;
   return (datetime)((long)t + (long)add * 86400 + (long)minuteOfDay * 60);
  }

void BuildTesterNews()
  {
   NewsClear();
   if(!InpUseNews || InpTesterNewsMode == TN_DISABLED)
      return;
   if(InpTesterNewsMode == TN_MANUAL_LIST)
     {
      string p[];
      int n = StringSplit(InpManualNewsTimes, StringGetCharacter(";", 0), p);
      for(int i = 0; i < n; i++)
        {
         string s = p[i];
         StringTrimLeft(s);
         StringTrimRight(s);
         if(StringLen(s) == 0)
            continue;
         datetime t = StringToTime(s);
         if(t > 0)
            NewsAdd(t, "Manual event", true);
        }
     }
   else if(InpTesterNewsMode == TN_NFP_RULE)
     {
      datetime base = (g_now > 0) ? g_now : TimeCurrent();
      MqlDateTime d;
      TimeToStruct(base, d);
      NewsAdd(FirstFriday(d.year, d.mon, g_nfpMin), "NFP (rule)", true);
      int ny = d.year, nm = d.mon + 1;
      if(nm > 12)
        {
         nm = 1;
         ny++;
        }
      NewsAdd(FirstFriday(ny, nm, g_nfpMin), "NFP (rule)", true);
     }
  }

void NewsEvaluate()
  {
   g_newsBlock = false;
   g_nextNews = -1;
   g_newsStale = false;
   if(!InpUseNews)
      return;
   if(g_isTester && InpTesterNewsMode == TN_DISABLED)
      return;
   datetime best = 0;
   for(int i = 0; i < g_nCount; i++)
     {
      datetime t = g_nT[i];
      int before = g_nMajor[i] ? InpMajorBeforeMin : InpNewsBeforeMin;
      int after  = g_nMajor[i] ? InpMajorAfterMin  : InpNewsAfterMin;
      if((long)g_now >= (long)t - (long)before * 60 && (long)g_now <= (long)t + (long)after * 60)
         g_newsBlock = true;
      if(t > g_now && (best == 0 || t < best))
        {
         best = t;
         g_nextNews = i;
        }
     }
   if(!g_isTester && (long)TimeCurrent() - (long)g_lastNewsOK > 6 * 3600)
      g_newsStale = true;
  }

//+------------------------------------------------------------------+
//| Snapshot (risk measures, session state, tiers, throttle)        |
//+------------------------------------------------------------------+
void WeekDetect()
  {
   int dow = DayOfWeekOf(g_now);
   if(g_lastTickTime > 0)
     {
      if((dow == 1 && DayOfWeekOf(g_lastTickTime) != 1) || (long)g_now - (long)g_lastTickTime >= 86400)
         g_weekStart = g_now;
     }
   g_lastTickTime = g_now;
  }

void Snapshot()
  {
   g_bal = AccountInfoDouble(ACCOUNT_BALANCE);
   g_eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   g_spread = g_tick.ask - g_tick.bid;
   g_ml = (AccountInfoDouble(ACCOUNT_MARGIN) > 0) ? AccountInfoDouble(ACCOUNT_MARGIN_LEVEL) : 1e9;

   DayRolloverCheck();

   //--- equity peak / drawdowns (logic 4)
   if(g_eq > g_peakEq)
     {
      g_peakEq = g_eq;
      GVSet("PEAK_EQ", g_peakEq);
     }
   g_ddO = (g_peakEq > 0) ? (g_peakEq - g_eq) / g_peakEq * 100.0 : 0.0;
   double dayRef = MathMax(g_dayStartBal, g_dayStartEq);
   g_ddD = (dayRef > 0) ? MathMax(0.0, (dayRef - g_eq) / dayRef * 100.0) : 0.0;

   //--- asymmetric tiers
   for(int s = 0; s < 2; s++)
     {
      double f = SideFactor(s);
      int t = IMax(TierOf(g_ddO, InpDDSoftPct * f, InpDDHardPct * f),
                      TierOf(g_ddD, InpDailySoftPct * f, InpDailyHardPct * f));
      if(AccountInfoDouble(ACCOUNT_MARGIN) > 0 && g_ml < InpMarginLevelHard)
         t = TIER_HARD;
      if(t > g_tierPrev[s])
        {
         if(t == TIER_SOFT) g_cntSoft++;
         if(t == TIER_HARD) g_cntHard++;
        }
      g_tierPrev[s] = t;
      g_tier[s] = t;
     }

   //--- spread / throttle (logic 3)
   g_maxSpread = InpMaxSpreadPrice;
   if(g_atrGrid > 0)
      g_maxSpread = MathMin(g_maxSpread, InpMaxSpreadATRFrac * g_atrGrid);
   g_spreadOK = (g_spread <= g_maxSpread);
   if(!g_throttle)
     {
      if(g_thrRatio >= InpThrottleRatio || !g_spreadOK)
         g_throttle = true;
     }
   else
     {
      if(g_thrRatio <= InpThrottleResumeRatio && g_spreadOK)
         g_throttle = false;
     }

   //--- session (logic 5b)
   int mod = MinuteOfDay(g_now);
   int dow = DayOfWeekOf(g_now);
   g_inRollover = InWin(mod, g_rollStartMin, g_rollEndMin);
   int preStart = (g_rollStartMin - InpPreRolloverCloseMin + 1440) % 1440;
   g_preRollover = (InpPreRolloverCloseMin > 0) && InWin(mod, preStart, g_rollStartMin);
   g_fridayNoNew = (dow == 5 && HourOf(g_now) >= InpFridayNoNewHour) || dow == 6 || dow == 0;
   g_mondayBlock = (g_weekStart > 0 && (long)g_now < (long)g_weekStart + (long)InpMondayNoTradeMin * 60);
   g_sessionOK = true;
   if(InpWindowMode == WIN_FIXED_SESSION && InpWindowHours < 24)
     {
      int ss = InpSessionStartHour * 60;
      int se = (ss + InpWindowHours * 60) % 1440;
      g_sessionOK = InWin(mod, ss, se);
     }

   //--- news (logic 9)
   NewsEvaluate();

   //--- rolling window cool-off (logic 8)
   RollPrune();
   if(InpWindowMode == WIN_ROLLING_COOLOFF && g_now >= g_cooloffUntil && g_dailyTarget > 0)
     {
      double r = RollingSum();
      if(r >= InpWindowTargetFrac * g_dailyTarget || r <= -InpWindowLossFrac * g_dailyTarget)
        {
         g_cooloffUntil = (datetime)((long)g_now + (long)InpCooloffMinutes * 60);
         g_rollResetTime = g_now;
         GVSet("COOLOFF_UNTIL", (double)g_cooloffUntil);
         g_cntCooloff++;
         SetAct(StringFormat("COOL-OFF (rolling %dh = %.2f)", InpWindowHours, r));
        }
     }

   //--- counters
   double fl = 0;
   for(int i = 0; i < g_posCount; i++)
      fl += g_pos[i].net;
   if(g_bal > 0 && -fl / g_bal * 100.0 > g_maxFloatLossPct)
      g_maxFloatLossPct = -fl / g_bal * 100.0;
   for(int s = 0; s < 2; s++)
      if(g_bk[s].count > 0)
        {
         double age = ((long)g_now - (long)g_bk[s].openTime) / 3600.0;
         if(age > g_maxBasketAgeH)
            g_maxBasketAgeH = age;
        }
  }

//+------------------------------------------------------------------+
//| PIPELINE STEPS                                                   |
//+------------------------------------------------------------------+

//--- Step 1: catastrophe-SL hit cleanup
bool StepCatHit()
  {
   if(g_catHitSide < 0)
      return false;
   int s = g_catHitSide;
   g_catHitSide = -1;
   bool sent = CloseBasket(s, true, true, "CAT-SL CLEANUP");
   if(g_dayLock == 0)
     {
      g_dayLock = 1;
      GVSet("DAY_LOCK", 1);
     }
   return sent;
  }

//--- Step 2: account-level emergency (logic 4)
bool StepEmergency()
  {
   int kind = 0;
   if(g_ddO >= InpDDEmergencyPct)
      kind = 2;
   else if(AccountInfoDouble(ACCOUNT_MARGIN) > 0 && g_ml < InpMarginLevelEmergency)
      kind = 3;
   else if(g_ddD >= InpDailyEmergencyPct)
      kind = 1;
   if(kind == 0)
      return false;
   bool sent = false;
   if(g_posCount > 0)
      sent = CloseAll(true, "EMERGENCY " + (kind == 1 ? "daily DD" : (kind == 2 ? "overall DD" : "margin level")));
   if(kind == 1)
     {
      if(g_dayLock == 0)
        {
         g_dayLock = 1;
         g_cntEmerg++;
         GVSet("DAY_LOCK", 1);
        }
     }
   else
     {
      if(g_emergLock == 0)
        {
         g_emergLock = 1;
         g_cntEmerg++;
         GVSet("EMERG_LOCK", 1);
        }
      RebuildState();
      g_dirty = false;
      if(g_posCount == 0)
        {
         g_peakEq = AccountInfoDouble(ACCOUNT_EQUITY);
         GVSet("PEAK_EQ", g_peakEq);
        }
     }
   return sent;
  }

//--- Step 3: catastrophe SL maintenance (no return)
void StepCatSL()
  {
   if(!InpUseCatSL)
      return;
   if((long)g_now - (long)g_lastCatFix < 10)
      return;
   g_lastCatFix = g_now;
   double cd = CatDist();
   double minD = (g_stopsLevel + 2) * _Point;
   for(int i = 0; i < g_posCount; i++)
     {
      if(g_pos[i].sl > 0)
         continue;
      bool isBuy = RoleIsBuy(g_pos[i].role);
      double sl = NormPrice(isBuy ? g_pos[i].open - cd : g_pos[i].open + cd);
      //--- [review fix] SL missing and price already through the catastrophe
      //    level: treat as a catastrophe hit (emergency basket cleanup next tick)
      if((isBuy && g_tick.bid <= sl) || (!isBuy && g_tick.ask >= sl))
        {
         if(g_catHitSide < 0)
           {
            g_catHitSide = RoleSide(g_pos[i].role);
            g_cntCatHit++;
            SetErr(StringFormat("#%I64u has no SL and is beyond catastrophe distance - cleanup", g_pos[i].ticket));
           }
         continue;
        }
      if(isBuy && sl >= g_tick.bid - minD)
         continue;
      if(!isBuy && sl <= g_tick.ask + minD)
         continue;
      if(!PositionSelectByTicket(g_pos[i].ticket))
         continue;
      double tp = PositionGetDouble(POSITION_TP);
      if(trade.PositionModify(g_pos[i].ticket, sl, tp) && RcOK(trade.ResultRetcode()))
         g_pos[i].sl = sl;
      else
         SetErr(StringFormat("cat SL modify #%I64u rc=%u", g_pos[i].ticket, trade.ResultRetcode()));
     }
  }

//--- NA_HEDGE_FLAT helper
bool HedgeFlat()
  {
   if(!InpUseHedge || g_spread > InpHedgeMaxSpreadPrice)
      return false;
   double buyL = 0, sellL = 0;
   for(int i = 0; i < g_posCount; i++)
     {
      if(RoleIsBuy(g_pos[i].role))
         buyL += g_pos[i].vol;
      else
         sellL += g_pos[i].vol;
     }
   double net = buyL - sellL;
   if(MathAbs(net) < g_volMin - 1e-9)
      return false;
   int s = (net > 0) ? SIDE_BUY : SIDE_SELL;
   if(g_bk[s].count == 0 || g_bk[s].hedgeCount >= InpMaxHedgesPerBasket)
      return false;
   double hl = NormalizeLotDown(MathAbs(net));
   if(hl < g_volMin)
      return false;
   if(SendOpen(HedgeRoleOf(s), 0, hl, "PRE-NEWS HEDGE FLAT"))
     {
      g_cntHedgeOpen++;
      SetAct("PRE-NEWS HEDGE FLAT");
      return true;
     }
   return false;
  }

bool StepPreNews()
  {
   if(!InpUseNews || InpNewsAction == NA_NONE)
      return false;
   if(g_isTester && InpTesterNewsMode == TN_DISABLED)
      return false;
   for(int i = 0; i < g_nCount; i++)
     {
      datetime t = g_nT[i];
      if(t <= g_now || t <= g_lastNewsActT)
         continue;
      if((long)g_now < (long)t - (long)InpNewsActionLeadMin * 60)
         continue;
      bool sent = false;
      if(InpNewsAction == NA_CLOSE_ALL)
         sent = CloseAll(false, "PRE-NEWS CLOSE ALL");
      else if(InpNewsAction == NA_CLOSE_PROFITABLE)
        {
         for(int s = 0; s < 2; s++)
            if((g_bk[s].count > 0 || g_bk[s].hedgeCount > 0) && g_bk[s].net + g_bk[s].hedgeNet >= 0)
               if(CloseBasket(s, true, false, "PRE-NEWS CLOSE PROFITABLE"))
                  sent = true;
        }
      else if(InpNewsAction == NA_HEDGE_FLAT)
         sent = HedgeFlat();
      //--- [review fix] only consume the event once the action went through
      //    (or there is nothing left to act on); a close blocked by the
      //    rollover spread gate / a refused hedge is retried next tick
      if(sent || g_posCount == 0 ||
         (InpNewsAction == NA_HEDGE_FLAT && (g_bk[0].hedgeCount > 0 || g_bk[1].hedgeCount > 0)))
        {
         g_lastNewsActT = t;
         GVSet("LAST_NEWS_ACTION_T", (double)t);
        }
      return sent;
     }
   return false;
  }

//--- Step 4: daily target, Friday, pre-rollover, pre-news (logic 8/5b/9)
bool StepDailyAndSession()
  {
   double dayPL = g_eq - g_dayStartBal;
   if(g_dayDone == 0 && g_dailyTarget > 0 && dayPL >= g_dailyTarget)
     {
      g_dayDone = 1;
      GVSet("DAY_DONE", 1);
      g_cntDailyTarget++;
      SetAct(StringFormat("DAILY TARGET hit %.2f / %.2f", dayPL, g_dailyTarget));
      if(InpDailyTargetCloseAll)
         g_pendingCloseAll = true;
     }
   if(g_pendingCloseAll)
     {
      if(g_posCount == 0)
         g_pendingCloseAll = false;
      else if(CloseAll(false, "DAILY TARGET CLOSE ALL"))
         return true;
     }

   //--- Friday close
   int dow = DayOfWeekOf(g_now);
   if(dow == 5 && MinuteOfDay(g_now) >= g_fridayCloseMin && InpFridayMode != FM_NONE && g_posCount > 0)
     {
      if(InpFridayMode == FM_CLOSE_ALL)
        {
         if(CloseAll(false, "FRIDAY CLOSE ALL"))
            return true;
        }
      else
        {
         for(int s = 0; s < 2; s++)
            if((g_bk[s].count > 0 || g_bk[s].hedgeCount > 0) && g_bk[s].net + g_bk[s].hedgeNet >= 0)
               if(CloseBasket(s, true, false, "FRIDAY CLOSE PROFITABLE"))
                  return true;
        }
     }

   //--- pre-rollover profit close
   if(InpPreRolloverCloseProfitable && g_preRollover)
     {
      double thr = InpPreRolloverMinNetPct * g_bal / 100.0;
      for(int s = 0; s < 2; s++)
         if(g_bk[s].count > 0 && g_bk[s].net + g_bk[s].hedgeNet >= thr)
            if(CloseBasket(s, true, false, "PRE-ROLLOVER PROFIT CLOSE"))
               return true;
     }

   //--- pre-news action
   if(StepPreNews())
      return true;
   return false;
  }

//--- Step 5: basket stop-out (asymmetric)
bool StepBasketStop()
  {
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count == 0)
         continue;
      bool withT = (g_bias == BIAS_NONE || s == g_bias);
      double lim = g_bal * (withT ? InpBasketMaxLossPctWith : InpBasketMaxLossPctAgainst) / 100.0;
      if(g_bk[s].net + g_bk[s].hedgeNet <= -lim)
        {
         if(CloseBasket(s, true, true, "BASKET STOP-OUT"))
           {
            g_cntBasketStop++;
            return true;
           }
        }
     }
   return false;
  }

//--- basket TP money (logic 3/7)
double TpMoney(int s, bool &be)
  {
   double dist = MathMax(InpBasketTPMinPrice, InpBasketTPATRMult * g_atrGrid);
   double m = MoneyForMove(g_bk[s].lots, dist);
   double age = ((long)g_now - (long)g_bk[s].openTime) / 3600.0;
   be = false;
   if(g_tier[s] >= TIER_HARD || age > InpBasketMaxHours)
     {
      be = true;
      m = InpBreakevenBufferPct * g_bal / 100.0;
     }
   return m;
  }

bool CloseBasketExit(int s, string why)
  {
   bool withH = (g_bk[s].hedgeCount > 0);   // [review fix] exit nets include the hedge
   return CloseBasket(s, withH, false, why);
  }

//--- Step 6: exits - basket TP / virtual trailing + per-position VSL (logic 7)
bool StepExits()
  {
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count == 0)
         continue;
      bool be = false;
      double tp = TpMoney(s, be);
      bool fixed = (InpBasketExitMode == EXIT_FIXED_TP) || be;
      //--- [review fix] a hedged basket is judged on basket+hedge, and always
      //    closed together with its hedge (never leave a naked losing hedge)
      double net = g_bk[s].net + ((g_bk[s].hedgeCount > 0) ? g_bk[s].hedgeNet : 0.0);
      if(fixed)
        {
         if(net >= tp)
            if(CloseBasketExit(s, be ? "BASKET BREAKEVEN" : "BASKET TP"))
               return true;
        }
      else
        {
         if(!g_trOn[s] && net >= tp)
           {
            g_trOn[s] = true;
            g_trAct[s] = tp;
            g_trPeak[s] = net;
            SaveTrail(s);
           }
         if(g_trOn[s])
           {
            if(net > g_trPeak[s])
              {
               g_trPeak[s] = net;
               SaveTrail(s);
              }
            double ex = MathMax(g_trAct[s] * InpBTrailFloorPct / 100.0,
                                g_trPeak[s] * (1.0 - InpBTrailGiveBackPct / 100.0));
            if(net <= ex)
               if(CloseBasketExit(s, "BASKET TRAIL"))
                  return true;
           }
        }
     }

   //--- per-position virtual trailing (single-position baskets and hedges)
   double atr = g_atrGrid;
   if(atr <= 0)
      return false;
   for(int i = 0; i < g_posCount; i++)
     {
      int r = g_pos[i].role;
      bool hedge = (r >= ROLE_HB);
      int side = RoleSide(r);
      if(!hedge && g_bk[side].count != 1)
         continue;
      ulong tk = g_pos[i].ticket;
      double v = GetVSL(tk);
      if(RoleIsBuy(r))
        {
         if(g_tick.bid - g_pos[i].open >= InpPosTrailStartATR * atr)
           {
            double c = g_tick.bid - InpPosTrailDistATR * atr;
            if(v == 0 || c - v >= InpPosTrailStepPrice)
              {
               v = c;
               SetVSL(tk, v);
              }
           }
         if(v > 0 && g_tick.bid <= v && CanCloseNE())
            if(CloseTicket(tk, false, "VIRTUAL SL"))
              {
               if(hedge) g_cntHedgeClose++;
               SetAct("VIRTUAL SL " + RoleCode(r));
               return true;
              }
        }
      else
        {
         if(g_pos[i].open - g_tick.ask >= InpPosTrailStartATR * atr)
           {
            double c = g_tick.ask + InpPosTrailDistATR * atr;
            if(v == 0 || v - c >= InpPosTrailStepPrice)
              {
               v = c;
               SetVSL(tk, v);
              }
           }
         if(v > 0 && g_tick.ask >= v && CanCloseNE())
            if(CloseTicket(tk, false, "VIRTUAL SL"))
              {
               if(hedge) g_cntHedgeClose++;
               SetAct("VIRTUAL SL " + RoleCode(r));
               return true;
              }
        }
     }
   return false;
  }

//--- Step 7: hedge unwind (logic 5a)
bool StepHedgeUnwind()
  {
   double atr = g_atrGrid;
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].hedgeCount == 0)
         continue;
      if(g_bk[s].count > 0)
        {
         //--- 1. combined close
         if(g_bk[s].net + g_bk[s].hedgeNet >= InpHedgeUnwindNetPct * g_bal / 100.0)
            if(CloseBasket(s, true, false, "HEDGE UNWIND (combined)"))
              {
               g_cntHedgeClose++;
               return true;
              }
         //--- 2. harvest: hedge profit pays for the worst basket positions
         if(InpPruneUseHedgeProfit && atr > 0 && CanCloseNE() && !g_inRollover &&
            g_bk[s].hedgeNet >= MoneyForMove(g_bk[s].hedgeLots, InpHedgeTPATRMult * atr))
           {
            ulong bt[], ht[];
            double bn[], hn[];
            CollectSide(s, bt, bn, ht, hn);
            SortPair(bt, bn, true);
            double acc = 0;
            for(int h = 0; h < ArraySize(hn); h++)
               acc += hn[h];
            double minNet = PruneMinNet(s);
            ulong setT[];
            for(int i = 0; i < ArraySize(bt); i++)
              {
               if(bn[i] >= 0)
                  break;
               if(acc + bn[i] >= minNet)
                 {
                  PushU(setT, bt[i]);
                  acc += bn[i];
                 }
               else
                  break;
              }
            if(ArraySize(setT) > 0)
              {
               bool allOk = true;
               for(int h = 0; h < ArraySize(ht); h++)
                  if(!CloseTicket(ht[h], false, "HEDGE HARVEST"))
                     allOk = false;
               if(allOk)
                  for(int i = 0; i < ArraySize(setT); i++)
                     CloseTicket(setT[i], false, "HEDGE HARVEST");
               g_cntHedgeClose++;
               SetAct("HEDGE HARVEST" + (s == SIDE_BUY ? " BUY" : " SELL"));
               return true;
              }
           }
        }
      else
        {
         //--- orphan hedge in profit: take it
         if(g_bk[s].hedgeNet >= 0)
            if(CloseHedges(s, "ORPHAN HEDGE CLOSE"))
               return true;
        }
      //--- 3. hedge stop (price back through hedge open against the hedge)
      if(atr > 0)
        {
         bool hit;
         if(s == SIDE_BUY)    // hedge is a SELL
            hit = (g_tick.ask >= g_bk[s].hedgeOpen + InpHedgeSLATRMult * atr);
         else                 // hedge is a BUY
            hit = (g_tick.bid <= g_bk[s].hedgeOpen - InpHedgeSLATRMult * atr);
         if(hit)
            if(CloseHedges(s, "HEDGE STOP"))
               return true;
        }
     }
   return false;
  }

//--- Step 8: smart grid pruning (logic 6)
bool StepPrune()
  {
   if(!InpUsePruning)
      return false;
   if(g_inRollover || g_newsBlock || !g_spreadOK)
      return false;
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count < InpPruneMinLevels)
         continue;
      if((long)g_now - (long)g_lastPrune[s] < InpPruneCooldownSec)
         continue;
      g_lastPrune[s] = g_now;
      ulong bt[], ht[];
      double bn[], hn[];
      CollectSide(s, bt, bn, ht, hn);
      int nb = ArraySize(bt);
      if(nb < 2)
         continue;
      int wi = 0;
      for(int i = 1; i < nb; i++)
         if(bn[i] < bn[wi])
            wi = i;
      if(bn[wi] >= 0)
         continue;
      ulong worst = bt[wi];
      double wNet = bn[wi];
      double minNet = PruneMinNet(s);

      ulong wt[];
      double wv[];
      //--- group 1: same basket winners
      ulong g1t[];
      double g1v[];
      for(int i = 0; i < nb; i++)
         if(i != wi && bn[i] > 0)
           {
            PushU(g1t, bt[i]);
            PushD(g1v, bn[i]);
           }
      SortPair(g1t, g1v, false);
      for(int i = 0; i < ArraySize(g1t); i++)
        {
         PushU(wt, g1t[i]);
         PushD(wv, g1v[i]);
        }
      //--- group 2: opposite basket winners
      if(InpPruneCrossBasket)
        {
         ulong ot[], oh[];
         double on[], ohn[];
         CollectSide(1 - s, ot, on, oh, ohn);
         ulong g2t[];
         double g2v[];
         for(int i = 0; i < ArraySize(ot); i++)
            if(on[i] > 0)
              {
               PushU(g2t, ot[i]);
               PushD(g2v, on[i]);
              }
         SortPair(g2t, g2v, false);
         for(int i = 0; i < ArraySize(g2t); i++)
           {
            PushU(wt, g2t[i]);
            PushD(wv, g2v[i]);
           }
        }
      //--- group 3: this basket's hedge in profit
      if(InpPruneUseHedgeProfit)
        {
         ulong g3t[];
         double g3v[];
         for(int i = 0; i < ArraySize(ht); i++)
            if(hn[i] > 0)
              {
               PushU(g3t, ht[i]);
               PushD(g3v, hn[i]);
              }
         SortPair(g3t, g3v, false);
         for(int i = 0; i < ArraySize(g3t); i++)
           {
            PushU(wt, g3t[i]);
            PushD(wv, g3v[i]);
           }
        }

      int nW = ArraySize(wt);
      double acc = 0;
      int used = 0;
      bool ok = false;
      for(int k = 0; k < nW; k++)
        {
         acc += wv[k];
         used = k + 1;
         if(acc + wNet >= minNet)
           {
            ok = true;
            break;
           }
        }
      if(ok)
        {
         bool allOk = true;
         for(int k = 0; k < used; k++)
            if(!CloseTicket(wt[k], false, "PRUNE winner"))
              {
               allOk = false;
               break;
              }
         if(allOk)
           {
            int tries = 0;
            while(tries < 3 && PositionSelectByTicket(worst))
              {
               if(CloseTicket(worst, false, "PRUNE loser"))
                  break;
               tries++;
              }
           }
         g_cntPrune++;
         SetAct("PRUNE" + (s == SIDE_BUY ? " BUY" : " SELL"));
         return true;
        }
      else if(InpPrunePartial && nW > 0 && acc > minNet)
        {
         if(!PositionSelectByTicket(worst))
            continue;
         double wVol = PositionGetDouble(POSITION_VOLUME);
         double vol = NormalizeLotDown(wVol * (acc - minNet) / MathAbs(wNet));
         if(vol >= g_volMin && vol < wVol - 1e-9)
           {
            bool allOk = true;
            for(int k = 0; k < nW; k++)
               if(!CloseTicket(wt[k], false, "PRUNE winner"))
                 {
                  allOk = false;
                  break;
                 }
            if(allOk)
               ClosePartialTicket(worst, vol, "PRUNE partial");
            g_cntPrune++;
            SetAct("PRUNE PARTIAL" + (s == SIDE_BUY ? " BUY" : " SELL"));
            return true;
           }
        }
     }
   return false;
  }

//--- Step 9: hedge open (logic 5a)
bool StepHedgeOpen()
  {
   if(!InpUseHedge)
      return false;
   if(g_dayDone != 0 || g_dayLock != 0 || g_emergLock != 0)
      return false;
   if(g_inRollover || g_newsBlock)
      return false;
   if(g_spread > InpHedgeMaxSpreadPrice)
      return false;
   double atr = g_atrGrid;
   if(atr <= 0)
      return false;
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count == 0 || g_bk[s].hedgeCount >= InpMaxHedgesPerBasket)
         continue;
      double lossTrig = g_bal * InpHedgeTriggerLossPct / 100.0 * SideFactor(s) * ((g_tier[s] == TIER_HARD) ? 0.5 : 1.0);
      bool confirm = (s == SIDE_BUY) ? (g_tick.bid <= g_bk[s].deepest - InpHedgeConfirmATR * atr)
                                     : (g_tick.ask >= g_bk[s].deepest + InpHedgeConfirmATR * atr);
      if(!confirm)
         continue;
      int levels = IMax(g_bk[s].maxLevel, g_maxLvlEver[s]) + 1;
      int eff = EffMaxLevels(g_bkBase[s]);
      int trigLv = IMin(InpHedgeTriggerLevels, IMax(eff, 1));
      bool fire = (levels >= trigLv && g_bk[s].net <= -lossTrig) || (g_bk[s].net <= -1.5 * lossTrig);
      if(!fire)
         continue;
      double net = g_bk[s].lots - g_bk[1 - s].lots;
      if(net <= 0)
         continue;
      double hl = NormalizeLotDown(InpHedgeRatio * net);
      if(hl < g_volMin)
         continue;
      if(SendOpen(HedgeRoleOf(s), 0, hl, "AUTO HEDGE"))
        {
         g_cntHedgeOpen++;
         SetAct(StringFormat("AUTO HEDGE %.2f for %s basket", hl, s == SIDE_BUY ? "BUY" : "SELL"));
         return true;
        }
     }
   return false;
  }

//--- Step 10: grid adds (logic 3)
bool StepGridAdds()
  {
   if(g_dayDone != 0 || g_dayLock != 0 || g_emergLock != 0)
      return false;
   if(g_regime == REG_CHAOS || g_throttle || g_inRollover || g_newsBlock || !g_spreadOK || g_fridayNoNew)
      return false;
   double atr = g_atrGrid;
   if(atr <= 0)
      return false;
   for(int s = 0; s < 2; s++)
     {
      if(g_bk[s].count == 0 || g_bk[s].hedgeCount > 0)
         continue;
      if(g_tier[s] > TIER_SOFT)
         continue;
      if((long)g_now - (long)g_bk[s].lastAdd < InpMinSecondsBetweenAdds)
         continue;
      double base = (g_bkBase[s] > 0) ? g_bkBase[s] : g_volMin;
      int maxLv = IMax(g_bk[s].maxLevel, g_maxLvlEver[s]);
      int next = maxLv + 1;
      int eff = IMin(InpGridMaxLevels, EffMaxLevels(base));
      if(next >= eff)
         continue;
      double atrRef = MathMax(atr, g_bkAtrOpen[s]);
      double S0 = MathMax(InpGridMinStepPrice, InpGridStepATRMult * atrRef);
      double step = S0 * MathPow(InpGridStepGrowth, next - 1);
      bool trig = (s == SIDE_BUY) ? (g_tick.ask <= g_bk[s].deepest - step)
                                  : (g_tick.bid >= g_bk[s].deepest + step);
      if(!trig)
         continue;
      double lot = (g_tier[s] == TIER_SOFT) ? LotForLevel(base, next - 1) : LotForLevel(base, next);
      if(g_totalLots + lot > InpMaxTotalLotsMult * base + 1e-9)
         continue;
      if(SendOpen(s, next, lot, "GRID ADD"))
        {
         g_maxLvlEver[s] = next;
         SaveSide(s);
         if(next + 1 > g_maxLevelsReached)
            g_maxLevelsReached = next + 1;
         SetAct(StringFormat("GRID ADD %s L%02d %.2f", s == SIDE_BUY ? "BUY" : "SELL", next, lot));
         return true;
        }
     }
   return false;
  }

//--- Step 11: new baskets (logic 1/2 entries, gated by everything else)
bool StepNewBaskets()
  {
   if(!g_sigPending)
      return false;
   g_sigPending = false;
   if(g_dayDone != 0 || g_dayLock != 0 || g_emergLock != 0)
      return false;
   if(g_now < g_cooloffUntil)
      return false;
   if(g_regime == REG_CHAOS)
      return false;
   if(g_throttle || g_inRollover || g_preRollover || g_newsBlock || !g_spreadOK ||
      g_fridayNoNew || g_mondayBlock || !g_sessionOK)
      return false;
   if(g_newsStale && InpNewsFailSafe == FS_BLOCK_NEW)
      return false;
   if(g_atrGrid <= 0 || g_vppl <= 0)
      return false;
   int baskets = 0;
   if(g_bk[0].count > 0) baskets++;
   if(g_bk[1].count > 0) baskets++;
   bool sent = false;
   for(int s = 0; s < 2; s++)
     {
      if(baskets >= InpMaxBaskets)
         break;
      if(g_bk[s].count > 0 || g_bk[s].hedgeCount > 0)
         continue;
      if(g_tier[s] != TIER_NONE)
         continue;
      bool sig = (s == SIDE_BUY) ? g_sigBuy : g_sigSell;
      if(!sig)
         continue;
      if(g_regime == REG_TREND && s != g_bias)
         continue;
      double lot = CalcBaseLot();
      if(lot <= 0)
        {
         SetErr("Capital below InpMinCapitalToTrade - no new basket");
         continue;
        }
      int eff = EffMaxLevels(lot);
      if(eff < 1)
        {
         SetErr("Lot too large for this contract (check VPPL)");
         continue;
        }
      if(SendOpen(s, 0, lot, "NEW BASKET"))
        {
         g_bkBase[s] = lot;
         g_bkAtrOpen[s] = g_atrGrid;
         g_maxLvlEver[s] = 0;
         g_trOn[s] = false;
         g_trPeak[s] = 0;
         g_trAct[s] = 0;
         SaveSide(s);
         baskets++;
         g_cntBaskets++;
         sent = true;
         SetAct(StringFormat("NEW BASKET %s %.2f (%s, eff levels %d)", s == SIDE_BUY ? "BUY" : "SELL", lot, RegName(g_regime), eff));
        }
     }
   return sent;
  }

//+------------------------------------------------------------------+
//| CDashboard                                                       |
//+------------------------------------------------------------------+
string BasketLine(int s)
  {
   string nm = (s == SIDE_BUY) ? "BUY " : "SELL";
   if(g_bk[s].count == 0)
      return nm + " basket: --";
   double base = (g_bkBase[s] > 0) ? g_bkBase[s] : g_volMin;
   int eff = IMin(InpGridMaxLevels, EffMaxLevels(base));
   int maxLv = IMax(g_bk[s].maxLevel, g_maxLvlEver[s]);
   double atrRef = MathMax(g_atrGrid, g_bkAtrOpen[s]);
   double S0 = MathMax(InpGridMinStepPrice, InpGridStepATRMult * atrRef);
   double step = S0 * MathPow(InpGridStepGrowth, maxLv);
   double nextPx = (s == SIDE_BUY) ? g_bk[s].deepest - step : g_bk[s].deepest + step;
   bool be = false;
   double tp = TpMoney(s, be);
   string tr = g_trOn[s] ? StringFormat("peak %.1f", g_trPeak[s]) : "--";
   return StringFormat("%s basket: L %d/%d(eff %d) n=%d lots %.2f net %.1f TP %.1f%s trail %s next add %.2f hedged %s",
                       nm, maxLv + 1, InpGridMaxLevels, eff, g_bk[s].count, g_bk[s].lots, g_bk[s].net, tp,
                       be ? "(BE)" : "", tr, nextPx, g_bk[s].hedgeCount > 0 ? "yes" : "no");
  }

void DrawDash(bool force)
  {
   if(g_isOptim)
      return;
   if(g_isTester && !g_isVisual)
      return;
   uint ms = GetTickCount();
   if(!force && ms - g_lastDashMs < 1000)
      return;
   g_lastDashMs = ms;

   string sess = "NORMAL";
   if(g_inRollover)       sess = "ROLLOVER";
   else if(g_preRollover) sess = "PRE-ROLLOVER";
   else if(g_fridayNoNew) sess = "FRIDAY/WEEKEND";
   else if(g_mondayBlock) sess = "MONDAY";
   if(!g_sessionOK)       sess = sess + " (outside fixed session)";

   string nx = "--";
   if(g_nextNews >= 0 && g_nextNews < g_nCount)
     {
      long mins = ((long)g_nT[g_nextNews] - (long)g_now) / 60;
      nx = StringFormat("\"%s\" %s (in %dh%02dm)", g_nName[g_nextNews], TimeToString(g_nT[g_nextNews], TIME_MINUTES),
                        (int)(mins / 60), (int)(mins % 60));
     }
   string feed = g_isTester ? "TESTER" : (g_newsStale ? "STALE" : "OK");

   double dayPL = g_eq - g_dayStartBal;
   double pctT = (g_dailyTarget > 0) ? dayPL / g_dailyTarget * 100.0 : 0.0;
   string cool = (g_now < g_cooloffUntil) ? TimeToString(g_cooloffUntil, TIME_MINUTES) : "--";

   double base = CalcBaseLot();
   int effB = EffMaxLevels(base);
   string hedgeTxt = "--";
   if(g_bk[0].hedgeCount > 0 || g_bk[1].hedgeCount > 0)
      hedgeTxt = StringFormat("hedge(BUY) %.2f net %.1f | hedge(SELL) %.2f net %.1f",
                              g_bk[0].hedgeLots, g_bk[0].hedgeNet, g_bk[1].hedgeLots, g_bk[1].hedgeNet);

   string s = "";
   s += StringFormat("XG-Guard v1.0 | %s | HEDGING | %s | 0.01lot/$1 = %.2f %s\n",
                     g_isTester ? "TESTER" : "LIVE", _Symbol, g_vppl * 0.01, AccountInfoString(ACCOUNT_CURRENCY));
   s += StringFormat("Regime: %s (raw %s, ADX %.1f ER %.2f VR %.2f) | Bias: %s | Band C %.2f +/- %.2f\n",
                     RegName(g_regime), RegName(g_rawNow), g_adx, g_er, g_vr, BiasName(g_bias), g_bandC, g_bandA);
   s += StringFormat("Spread %.2f (max %.2f) | Throttle %s (%.2f) | Session %s\n",
                     g_spread, g_maxSpread, g_throttle ? "ON" : "OFF", g_thrRatio, sess);
   s += StringFormat("News: next %s | BLOCK %s | feed %s\n", nx, g_newsBlock ? "YES" : "no", feed);
   s += StringFormat("Bal %.2f | Eq %.2f | Peak %.2f | DD %.2f%% | Daily DD %.2f%% | ML %s\n",
                     g_bal, g_eq, g_peakEq, g_ddO, g_ddD, (g_ml >= 1e8) ? "--" : DoubleToString(g_ml, 0) + "%");
   s += StringFormat("Tier BUY: %s  SELL: %s | Locks: day %d emerg %d | Cool-off until %s\n",
                     TierName(g_tier[0]), TierName(g_tier[1]), g_dayLock, g_emergLock, cool);
   s += StringFormat("Day start %.2f | Target %.2f (x%.2f) | Day P/L %.2f (%.0f%%) | Roll%dh %.2f | DONE %s\n",
                     g_dayStartBal, g_dailyTarget, g_dayScale, dayPL, pctT, InpWindowHours, RollingSum(), g_dayDone ? "yes" : "no");
   s += BasketLine(SIDE_BUY) + "\n";
   s += BasketLine(SIDE_SELL) + "\n";
   s += "HEDGE: " + hedgeTxt + "\n";
   s += StringFormat("Lot: base %.2f | WorstCase %.2f%% (eff levels %d) | CatSL dist %.2f\n",
                     base, WorstCasePct(base, IMin(InpGridMaxLevels, IMax(effB, 1))), effB, CatDist());
   s += "Last: " + g_lastAct + " | Err: " + g_lastErr;
   Comment(s);
  }

void PrintCounters()
  {
   LogI(StringFormat("COUNTERS baskets=%d soft=%d hard=%d emergency=%d basketStop=%d catSL=%d hedgeOpen=%d hedgeClose=%d prune=%d cooloff=%d dailyTarget=%d maxLevels=%d maxLots=%.2f maxBasketAgeH=%.1f maxFloatLoss=%.2f%%",
                     g_cntBaskets, g_cntSoft, g_cntHard, g_cntEmerg, g_cntBasketStop, g_cntCatHit, g_cntHedgeOpen,
                     g_cntHedgeClose, g_cntPrune, g_cntCooloff, g_cntDailyTarget, g_maxLevelsReached, g_maxLotsSim,
                     g_maxBasketAgeH, g_maxFloatLossPct));
  }

//+------------------------------------------------------------------+
//| Input validation                                                 |
//+------------------------------------------------------------------+
bool ValidateInputs()
  {
   bool ok = true;
   if(InpGridStepGrowth < 1.0 || InpGridStepGrowth > 2.0)      { Print("[XG] InpGridStepGrowth must be 1.0..2.0"); ok = false; }
   if(InpLotGrowth < 1.0 || InpLotGrowth > 1.6)                { Print("[XG] InpLotGrowth must be 1.0..1.6"); ok = false; }
   if(InpGridMaxLevels < 1 || InpGridMaxLevels > 8)            { Print("[XG] InpGridMaxLevels must be 1..8"); ok = false; }
   if(InpAgainstTrendFactor <= 0 || InpAgainstTrendFactor > 1) { Print("[XG] InpAgainstTrendFactor must be (0,1]"); ok = false; }
   if(!(InpDDSoftPct < InpDDHardPct && InpDDHardPct < InpDDEmergencyPct))
     { Print("[XG] DD tiers must be Soft < Hard < Emergency"); ok = false; }
   if(!(InpDailySoftPct < InpDailyHardPct && InpDailyHardPct < InpDailyEmergencyPct))
     { Print("[XG] Daily tiers must be Soft < Hard < Emergency"); ok = false; }
   if(InpHedgeRatio <= 0 || InpHedgeRatio > 1)                 { Print("[XG] InpHedgeRatio must be (0,1]"); ok = false; }
   if(StringLen(InpCommentPrefix) < 1 || StringLen(InpCommentPrefix) > 4) { Print("[XG] InpCommentPrefix length 1..4"); ok = false; }
   if(ParseHHMM(InpRolloverStart) < 0 || ParseHHMM(InpRolloverEnd) < 0 ||
      ParseHHMM(InpFridayCloseTime) < 0 || ParseHHMM(InpNFPServerTime) < 0)
     { Print("[XG] a HH:MM time input does not parse"); ok = false; }
   if(InpBaseCapital <= 0 || InpBaseLot <= 0 || InpScaleStep <= 0)
     { Print("[XG] base capital / base lot / scale step must be > 0"); ok = false; }
   if(InpERPeriod < 2 || InpRegimeConfirmBars < 1 || InpChaosConfirmBars < 1 || InpBiasSlopeBars < 1)
     { Print("[XG] ER period >= 2, confirm bars >= 1, slope bars >= 1"); ok = false; }
   if(InpWindowHours < 1 || InpWindowHours > 24)               { Print("[XG] InpWindowHours must be 1..24"); ok = false; }
   if(InpThrottleResumeRatio > InpThrottleRatio)               { Print("[XG] throttle resume ratio must be <= throttle ratio"); ok = false; }
   if(InpMaxHedgesPerBasket < 1)                               { Print("[XG] InpMaxHedgesPerBasket >= 1"); ok = false; }
   if(InpDayStartHourServer < 0 || InpDayStartHourServer > 23) { Print("[XG] InpDayStartHourServer 0..23"); ok = false; }
   return ok;
  }

//+------------------------------------------------------------------+
//| OnInit                                                           |
//+------------------------------------------------------------------+
int OnInit()
  {
   g_isTester = (MQLInfoInteger(MQL_TESTER) != 0);
   g_isOptim  = (MQLInfoInteger(MQL_OPTIMIZATION) != 0);
   g_isVisual = (MQLInfoInteger(MQL_VISUAL_MODE) != 0);
   g_initTime = TimeCurrent();
   g_now = TimeTradeServer();
   if(g_now == 0)
      g_now = TimeCurrent();

   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;

   if((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
     {
      Print("[XG][E] Hedging account required (this account is netting/exchange). EA stopped.");
      return INIT_FAILED;
     }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
      Print("[XG] WARNING: symbol trade mode is not FULL - some orders may be rejected.");
   if(!g_isTester && (!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED)))
      Print("[XG] WARNING: Algo trading is not allowed in terminal or EA settings.");

   SymInit();
   trade.SetDeviationInPoints(Deviation());
   trade.SetAsyncMode(false);
   trade.LogLevel(LOG_LEVEL_ERRORS);

   g_gvPrefix = "XG_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "_" + _Symbol + "_" + IntegerToString(InpMagicBase) + "_";

   //--- instance lock
   if(!g_isTester)
     {
      double lk = GVGet("LOCK", 0);
      double hb = GVGet("HB", 0);
      if(lk != 0 && lk != (double)ChartID() && (long)TimeCurrent() - (long)hb < 60)
        {
         Print("[XG][E] Another XG-Guard instance is running on this account/symbol/magic. EA stopped.");
         return INIT_FAILED;
        }
      GVSet("LOCK", (double)ChartID());
      GVSet("HB", (double)TimeCurrent());
     }
   else
      GlobalVariablesDeleteAll(g_gvPrefix);

   if(!CreateHandles())
      return INIT_FAILED;

   g_rollStartMin   = ParseHHMM(InpRolloverStart);
   g_rollEndMin     = ParseHHMM(InpRolloverEnd);
   g_fridayCloseMin = ParseHHMM(InpFridayCloseTime);
   g_nfpMin         = ParseHHMM(InpNFPServerTime);

   LoadAll();
   if(InpManualUnlock)
     {
      g_emergLock = 0;
      g_dayLock = 0;
      g_peakEq = AccountInfoDouble(ACCOUNT_EQUITY);
      LogI("Manual unlock: emergency/day locks cleared, equity peak reset.");
     }
   if(InpResetPeak || g_peakEq <= 0)
      g_peakEq = AccountInfoDouble(ACCOUNT_EQUITY);
   //--- [review fix] a restart after DAILY TARGET must still flatten
   g_pendingCloseAll = (g_dayDone != 0 && InpDailyTargetCloseAll);
   SaveAll();

   RebuildState();
   g_dirty = false;
   RefillRolling();

   if(g_isTester)
      BuildTesterNews();
   else
      NewsRefreshLive();

   CalcVPPL();
   EventSetTimer(1);

   //--- init risk report
   g_bal = AccountInfoDouble(ACCOUNT_BALANCE);
   g_eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   double base = CalcBaseLot();
   int eff = EffMaxLevels(base);
   LogI(StringFormat("Init: %s %s | vol min %.2f step %.2f | stops %d freeze %d | close-by %s | base lot %.2f | eff max levels %d/%d | worst case %.2f%% of balance",
                     _Symbol, g_isTester ? "TESTER" : "LIVE", g_volMin, g_volStep, g_stopsLevel, g_freezeLevel,
                     g_closeByOK ? "yes" : "no", base, eff, InpGridMaxLevels, WorstCasePct(base, IMax(eff, 1))));
   if(g_vppl <= 0)
      LogI("VPPL not available yet - will be computed on first tick (check the '0.01 lot per $1.00 move' line).");
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| OnDeinit                                                         |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   ReleaseHandles();
   Comment("");
   SaveAll();
   GlobalVariablesFlush();
   PrintCounters();
   if(!g_isTester && GVGet("LOCK", 0) == (double)ChartID())
      GlobalVariableDel(GVN("LOCK"));
  }

//+------------------------------------------------------------------+
//| OnTick - strict pipeline (spec section 3)                        |
//+------------------------------------------------------------------+
void RunPipeline()
  {
   //--- 0. PRE
   if(g_dirty)
     {
      RebuildState();
      g_dirty = false;
     }
   else
      RefreshNets();
   if(g_vppl <= 0)
      CalcVPPL();
   UpdateBars();
   Snapshot();

   //--- 1. cat-SL hit cleanup
   if(StepCatHit())
      return;
   //--- 2. emergency
   if(StepEmergency())
      return;
   //--- 3. catastrophe SL maintenance (does not end the tick)
   StepCatSL();
   //--- 4. daily target / Friday / pre-rollover / pre-news
   if(StepDailyAndSession())
      return;
   //--- 5. basket stop-out
   if(StepBasketStop())
      return;
   //--- 6. exits
   if(StepExits())
      return;
   //--- 7. hedge unwind
   if(StepHedgeUnwind())
      return;
   //--- 8. pruning
   if(StepPrune())
      return;
   //--- 9. hedge open
   if(StepHedgeOpen())
      return;
   //--- 10. grid adds
   if(StepGridAdds())
      return;
   //--- 11. new baskets
   StepNewBaskets();
  }

void OnTick()
  {
   if(!SymbolInfoTick(_Symbol, g_tick) || g_tick.bid <= 0)
      return;
   g_now = TimeTradeServer();
   if(g_now == 0)
      g_now = TimeCurrent();
   g_lastTickMs = GetTickCount();
   WeekDetect();
   RunPipeline();
   //--- 12. dashboard
   DrawDash(false);
  }

//+------------------------------------------------------------------+
//| OnTimer - housekeeping only, never trades                        |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(!g_isTester)
     {
      GVSet("HB", (double)TimeCurrent());
      if(InpUseNews && (long)TimeCurrent() - (long)g_lastNewsRefresh >= (long)InpNewsRefreshMin * 60)
         NewsRefreshLive();
     }
   if(GetTickCount() - g_lastTickMs > 1000)
      DrawDash(false);
   if((long)TimeCurrent() - (long)g_lastFlush >= 60)
     {
      g_lastFlush = TimeCurrent();
      GlobalVariablesFlush();
     }
  }

//+------------------------------------------------------------------+
//| OnTradeTransaction                                               |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;
   ulong deal = trans.deal;
   if(deal == 0)
      return;
   //--- [review fix] rebuild even if the deal is not yet in the history cache
   if(trans.symbol == _Symbol)
      g_dirty = true;
   if(!HistoryDealSelect(deal))
      return;
   long dtype = HistoryDealGetInteger(deal, DEAL_TYPE);
   if(dtype == DEAL_TYPE_BALANCE)
     {
      datetime dt = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
      if(dt < g_initTime)
         return;
      double a = HistoryDealGetDouble(deal, DEAL_PROFIT);
      g_dayStartBal += a;
      g_dayStartEq  += a;
      g_peakEq      += a;
      SaveAll();
      LogI(StringFormat("Balance operation %.2f - day start and peak adjusted", a));
      return;
     }
   if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
      return;
   long mg = HistoryDealGetInteger(deal, DEAL_MAGIC);
   if(!OwnMagic(mg))
      return;
   g_dirty = true;
   long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
   if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY || entry == DEAL_ENTRY_INOUT)
     {
      double v = HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) +
                 HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);
      RollAdd((datetime)HistoryDealGetInteger(deal, DEAL_TIME), v);
     }
   long reason = HistoryDealGetInteger(deal, DEAL_REASON);
   if(reason == DEAL_REASON_SL)
     {
      int role = (int)(mg - InpMagicBase);
      g_catHitSide = RoleSide(role);
      g_cntCatHit++;
      LogI("Catastrophe SL hit on role " + RoleCode(role));
     }
   if(reason == DEAL_REASON_SO)
     {
      g_emergLock = 1;
      GVSet("EMERG_LOCK", 1);
      g_cntEmerg++;
      LogI("STOP-OUT detected - emergency lock set");
     }
  }

//+------------------------------------------------------------------+
//| OnTester - custom criterion (spec 13.5)                          |
//+------------------------------------------------------------------+
double OnTester()
  {
   PrintCounters();
   double ddrel = TesterStatistics(STAT_EQUITY_DDREL_PERCENT);
   if(ddrel > 15.0)
      return 0;
   double np = TesterStatistics(STAT_PROFIT);
   double dd = TesterStatistics(STAT_EQUITY_DD);
   return np / MathMax(dd, 1.0) * (1.0 - g_cntEmerg * 0.25);
  }
//+------------------------------------------------------------------+
