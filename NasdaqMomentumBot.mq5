//+------------------------------------------------------------------+
//|                                            NasdaqMomentumBot.mq5 |
//|      Intraday momentum on USTEC / NAS100, flat every night       |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026"
#property version   "1.00"
#property description "Trades moves that leave the normal intraday range (noise area) of the US session."
#property description "One position at a time, volatility-sized, hard stop loss, closed before 16:00 New York."

#include <Trade\Trade.mqh>

// RULES (after Zarattini, Aziz & Barbon, "Beat the Market", SSRN 4824172)
//
//   normal move(t) = average of |price at time t / session open - 1| over the last 14 sessions
//   upper(t) = max(today's open, previous close) x (1 + normal move(t))
//   lower(t) = min(today's open, previous close) x (1 - normal move(t))
//
//   Checked every 30 minutes from 10:00 to 15:30 New York time:
//     buy  when price > upper and price > VWAP;  leave the buy  when price < max(upper, VWAP)
//     sell when price < lower and price < VWAP;  leave the sell when price > min(lower, VWAP)
//   Everything is closed at 15:55 New York time (some brokers stop quoting just before 16:00).
//
// Added on top of the paper: broker-side stop loss, daily loss limit, spread filter,
// US holiday calendar and a check that the server clock settings are right.

#define SESSION_OPEN_MIN  570   // 09:30 New York, in minutes
#define SESSION_MINUTES   390   // 09:30 to 16:00
#define CHECK_STEP        30
#define CHECKS            12    // 10:00, 10:30 ... 15:30
#define MIN_SESSION_BARS  300   // Fewer M1 bars than this = not a full session

enum ENUM_SERVER_DST
{
   DST_US   = 0, // US dates (most "GMT+2/+3" brokers)
   DST_EU   = 1, // European dates
   DST_NONE = 2  // Server clock never changes
};

input group "=== Server Clock (must match your broker) ==="
input double          InpServerGmtWinter = 2.0;    // Server GMT offset in WINTER (hours)
input ENUM_SERVER_DST InpServerDst       = DST_US; // When the server adds 1 hour in summer

input group "=== Strategy ==="
input int    InpNoiseDays      = 14;    // Sessions used for the normal move
input double InpBandMultiplier = 1.0;   // Noise area width (1.0 = paper)
input int    InpCloseBeforeMin = 5;     // Close this many minutes before 16:00 New York

input group "=== Position Size ==="
input double InpTargetVolPct   = 10.0;  // Target yearly volatility (% of equity)
input double InpMaxLeverage    = 4.0;   // Max position value / equity
input int    InpVolDays        = 60;    // Sessions used to measure volatility

input group "=== Protection ==="
input double InpStopDailyMoves = 2.0;   // Stop loss = this many typical daily moves
input double InpMaxDailyLossPct = 2.0;  // Close and stop for the day at this loss (% of equity, 0 = off)
input double InpMaxSpread      = 3.0;   // No new entry above this spread (price units, 0 = off)
input int    InpEntryWindowSec = 180;   // No new entry later than this after a check

input group "=== Execution ==="
input ulong  InpMagicNumber    = 300300; // Magic number
input ulong  InpDeviation      = 30;     // Max slippage (points)

//+------------------------------------------------------------------+
//| STATE (rebuilt from the broker and chart data after a restart)   |
//+------------------------------------------------------------------+
CTrade   g_trade;

datetime g_day        = 0;     // New York date being traded
bool     g_ready      = false; // Today's levels are loaded
bool     g_dayStopped = false; // Daily loss limit was hit
int      g_lastCheck  = 0;     // Last half-hour check processed today
double   g_noise[CHECKS + 1];  // Normal move at each check
double   g_open       = 0.0;   // Today's session open
double   g_prevClose  = 0.0;   // Previous session close
double   g_dailyVol   = 0.0;   // Typical open-to-close move, as a fraction
double   g_realized   = 0.0;   // Today's closed result

int      g_target     = 0;     // Wanted direction: 1, 0, -1
bool     g_wantEntry  = false; // An entry is waiting to be sent
datetime g_entryUntil = 0;
ulong    g_nextSendMs = 0;
ulong    g_nextLoadMs = 0;
string   g_status     = "";

//+------------------------------------------------------------------+
//| INIT / EVENTS                                                    |
//+------------------------------------------------------------------+
int OnInit()
{
   if(InpNoiseDays < 2 || InpVolDays < InpNoiseDays || InpVolDays > 120 || InpBandMultiplier <= 0.0 ||
      InpTargetVolPct <= 0.0 || InpMaxLeverage <= 0.0 || InpStopDailyMoves <= 0.0 || InpStopDailyMoves > 10.0 ||
      InpMaxDailyLossPct < 0.0 || InpMaxSpread < 0.0 || InpEntryWindowSec < 5 || InpCloseBeforeMin < 1 || InpCloseBeforeMin > 25 ||
      InpServerGmtWinter < -12.0 || InpServerGmtWinter > 14.0)
   {
      Alert("[NMB] Invalid input. Volatility days must be between the noise days and 120, the stop at most 10 daily moves.");
      return INIT_PARAMETERS_INCORRECT;
   }

   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpDeviation);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   g_day        = 0;
   g_target     = PositionDirection(); // Keep managing a position opened before a restart
   g_wantEntry  = false;
   g_nextSendMs = 0;
   g_nextLoadMs = 0;
   EventSetTimer(1); // Closing must not depend on a tick arriving
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   Comment("");
}

void OnTick()  { Run(); }
void OnTimer() { Run(); }
void OnTrade() { g_realized = RealizedToday(); }

void Run()
{
   datetime server = TimeTradeServer();
   datetime ny     = ServerToNewYork(server);
   datetime day    = ny - ny % 86400;
   int      minute = (int)((ny - day) / 60) - SESSION_OPEN_MIN; // Minutes since 09:30

   if(day != g_day) StartDay(day);

   bool inSession = IsTradingDay(day) && minute >= 0 && minute < SESSION_MINUTES - InpCloseBeforeMin;
   if(!inSession)
   {
      g_target    = 0; // Never hold outside the session
      g_wantEntry = false;
      SetStatus("outside the US session");
   }
   else
   {
      if(!g_dayStopped && DailyLossReached())
      {
         g_dayStopped = true;
         Print("[NMB] Daily loss limit reached. No more trades today.");
      }
      if(g_dayStopped)
      {
         g_target    = 0;
         g_wantEntry = false;
         SetStatus("daily loss limit reached");
      }
      else
         ProcessCheck(ny, minute);
   }
   Execute(ny);
}

void StartDay(datetime day)
{
   g_day        = day;
   g_ready      = false;
   g_dayStopped = false;
   g_lastCheck  = 0;
   g_realized   = RealizedToday();
}

//+------------------------------------------------------------------+
//| SIGNAL                                                           |
//+------------------------------------------------------------------+
void ProcessCheck(datetime ny, int minute)
{
   int check = minute / CHECK_STEP; // 1 = 10:00 ... 12 = 15:30
   if(check < 1)            { SetStatus("waiting for the 10:00 check"); return; }
   if(check > CHECKS)       return;
   if(check == g_lastCheck) return;

   if(!g_ready)
   {
      if(GetTickCount64() < g_nextLoadMs) return;
      g_ready = LoadDay();
      if(!g_ready) { g_nextLoadMs = GetTickCount64() + 5000; return; }
   }

   double price = 0.0, vwap = 0.0;
   if(!SessionPrices(check, price, vwap)) return; // M1 data not complete yet: retry
   g_lastCheck = check;

   double upper = MathMax(g_open, g_prevClose) * (1.0 + g_noise[check]);
   double lower = MathMin(g_open, g_prevClose) * (1.0 - g_noise[check]);

   int held = PositionDirection();
   if(held > 0 && price < MathMax(upper, vwap)) held = 0;
   if(held < 0 && price > MathMin(lower, vwap)) held = 0;

   int signal = 0;
   if(price > upper && price > vwap) signal = 1;
   if(price < lower && price < vwap) signal = -1;

   datetime due = g_day + (SESSION_OPEN_MIN + check * CHECK_STEP) * 60;
   g_target     = (held != 0) ? held : signal;
   g_wantEntry  = (held == 0 && signal != 0);
   g_entryUntil = due + InpEntryWindowSec;

   SetStatus(StringFormat("price %.2f | upper %.2f | lower %.2f | VWAP %.2f", price, upper, lower, vwap));
   Print("[NMB] Check ", TimeToString(due, TIME_MINUTES), " NY: ", g_status, " -> ",
         (g_target > 0 ? "LONG" : g_target < 0 ? "SHORT" : "FLAT"));
}

// Loads the normal moves, the volatility and the reference prices for today
bool LoadDay()
{
   double   moves[];
   MqlRates bars[];
   int      sessions = 0;
   ArrayResize(moves, InpVolDays);
   for(int k = 0; k <= CHECKS; k++) g_noise[k] = 0.0;
   g_prevClose = 0.0;

   for(int back = 1; back <= InpVolDays * 2 + 20 && sessions < InpVolDays; back++)
   {
      datetime day = g_day - back * 86400;
      if(!IsTradingDay(day)) continue;
      int n = SessionBars(day, SESSION_MINUTES, bars);
      if(n <= MIN_SESSION_BARS) continue;

      double open  = bars[0].open;
      double close = bars[n - 1].close;
      if(sessions == 0) g_prevClose = close;
      if(sessions < InpNoiseDays)
      {
         datetime start = NewYorkToServer(day, SESSION_OPEN_MIN);
         int      i     = 0;
         double   last  = open;
         for(int k = 1; k <= CHECKS; k++)
         {
            while(i < n && bars[i].time < start + k * CHECK_STEP * 60) { last = bars[i].close; i++; }
            g_noise[k] += MathAbs(last / open - 1.0) / InpNoiseDays;
         }
      }
      moves[sessions] = MathLog(close / open);
      sessions++;
   }

   if(sessions < InpNoiseDays)
   {
      SetStatus("not enough M1 history: " + IntegerToString(sessions) + " of " + IntegerToString(InpNoiseDays) + " sessions");
      return false;
   }

   double mean = 0.0, sum = 0.0;
   for(int i = 0; i < sessions; i++) mean += moves[i] / sessions;
   for(int i = 0; i < sessions; i++) sum  += (moves[i] - mean) * (moves[i] - mean);
   g_dailyVol = MathSqrt(sum / (sessions - 1));
   if(g_dailyVol <= 0.0) { SetStatus("volatility could not be measured"); return false; }

   for(int k = 1; k <= CHECKS; k++) g_noise[k] *= InpBandMultiplier;
   return true;
}

// Close of the last finished minute before the check, and VWAP up to it
bool SessionPrices(int check, double &price, double &vwap)
{
   MqlRates bars[];
   int n = SessionBars(g_day, check * CHECK_STEP, bars);
   if(n < 1) return false;

   datetime start = NewYorkToServer(g_day, SESSION_OPEN_MIN);
   datetime due   = start + check * CHECK_STEP * 60;
   if(bars[0].time > start + 300)    { SetStatus("session open is missing in M1 data"); return false; }
   if(bars[n - 1].time < due - 300)  { SetStatus("M1 data is behind");                  return false; }

   g_open = bars[0].open;
   double value = 0.0, volume = 0.0;
   for(int i = 0; i < n; i++)
   {
      double v = (double)bars[i].tick_volume;
      value  += (bars[i].high + bars[i].low + bars[i].close) / 3.0 * v;
      volume += v;
   }
   if(volume <= 0.0) return false;
   price = bars[n - 1].close;
   vwap  = value / volume;
   return true;
}

int SessionBars(datetime day, int minutes, MqlRates &bars[])
{
   datetime from = NewYorkToServer(day, SESSION_OPEN_MIN);
   ArraySetAsSeries(bars, false);
   return CopyRates(_Symbol, PERIOD_M1, from, from + minutes * 60 - 1, bars);
}

//+------------------------------------------------------------------+
//| EXECUTION                                                        |
//+------------------------------------------------------------------+
void Execute(datetime ny)
{
   int  count = 0;
   bool wrong = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0 || !IsOwnPosition()) continue;
      count++;
      if(SelectedDirection() != g_target) wrong = true;
   }

   // Closing is retried until it works; it is never filtered or timed out
   if(count > 0)
   {
      if(count > 1) { g_target = 0; g_wantEntry = false; } // Should never happen: get flat
      if((wrong || count > 1) && GetTickCount64() >= g_nextSendMs) CloseAll();
      return;
   }

   if(!g_wantEntry) return;
   if(ny >= g_entryUntil)
   {
      Print("[NMB] Entry skipped: too late after the check.");
      g_wantEntry = false;
      g_target    = 0;
      return;
   }
   if(GetTickCount64() >= g_nextSendMs) OpenPosition();
}

void OpenPosition()
{
   if(!ClockIsRight()) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(InpMaxSpread > 0.0 && ask - bid > InpMaxSpread + _Point / 2)
   {
      SetStatus("spread too high: " + DoubleToString(ask - bid, _Digits));
      return; // Keeps trying until the entry window ends
   }

   double price = (g_target > 0) ? ask : bid;
   double lots  = PositionLots(price);
   if(lots <= 0.0) { g_wantEntry = false; g_target = 0; return; }

   double distance = MathMax(price * g_dailyVol * InpStopDailyMoves,
                             (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point + (ask - bid) + _Point);
   double sl = NormalizePrice(g_target > 0 ? price - distance : price + distance);

   bool ok = (g_target > 0) ? g_trade.Buy(lots, _Symbol, 0.0, sl, 0.0, "NMB")
                            : g_trade.Sell(lots, _Symbol, 0.0, sl, 0.0, "NMB");
   if(ok && TradeAccepted())
   {
      g_wantEntry  = false;
      g_nextSendMs = GetTickCount64() + 2000; // Let the terminal show the new position
      Print("[NMB] Opened ", (g_target > 0 ? "BUY " : "SELL "), DoubleToString(lots, 2), " lots, SL ", DoubleToString(sl, _Digits));
      return;
   }
   LogTradeError("open");
   // After a lost reply the order may still have filled, so wait longer before retrying
   uint code    = g_trade.ResultRetcode();
   bool unclear = (code == TRADE_RETCODE_TIMEOUT || code == TRADE_RETCODE_CONNECTION);
   g_nextSendMs = GetTickCount64() + (unclear ? 15000 : 2000);
}

void CloseAll()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !IsOwnPosition()) continue;
      if(!g_trade.PositionClose(ticket) || !TradeAccepted())
      {
         LogTradeError("close");
         g_nextSendMs = GetTickCount64() + 1000;
      }
   }
}

// Quiet market = bigger position, wild market = smaller. Always rounded down.
double PositionLots(double price)
{
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double step      = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minLot    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(tickValue <= 0.0 || tickSize <= 0.0 || step <= 0.0 || g_dailyVol <= 0.0)
   {
      Print("[NMB] Entry skipped: symbol details are missing.");
      return 0.0;
   }

   double leverage = MathMin(InpMaxLeverage, InpTargetVolPct / 100.0 / (g_dailyVol * MathSqrt(260.0)));
   double lots     = AccountInfoDouble(ACCOUNT_EQUITY) * leverage / (price / tickSize * tickValue);

   // Never use more than half of the free margin
   double margin = 0.0;
   if(!OrderCalcMargin(g_target > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, 1.0, price, margin))
   {
      Print("[NMB] Entry skipped: margin could not be calculated.");
      return 0.0;
   }
   if(margin > 0.0) lots = MathMin(lots, AccountInfoDouble(ACCOUNT_MARGIN_FREE) * 0.5 / margin);

   lots = MathMin(MathFloor(lots / step + 1e-7) * step, maxLot);
   if(lots < minLot - 1e-9)
   {
      Print("[NMB] Entry skipped: the account is too small for the minimum lot of ", DoubleToString(minLot, 2), " at this risk.");
      return 0.0;
   }
   return NormalizeDouble(lots, 8);
}

//+------------------------------------------------------------------+
//| BROKER STATE                                                     |
//+------------------------------------------------------------------+
bool IsOwnPosition()
{
   return PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == (long)InpMagicNumber;
}

int SelectedDirection()
{
   return PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
}

int PositionDirection()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) > 0 && IsOwnPosition()) return SelectedDirection();
   return 0;
}

double RealizedToday()
{
   double result = 0.0;
   if(g_day == 0 || !HistorySelect(NewYorkToServer(g_day, 0), TimeTradeServer() + 86400)) return 0.0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol || HistoryDealGetInteger(deal, DEAL_MAGIC) != (long)InpMagicNumber) continue;
      result += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) +
                HistoryDealGetDouble(deal, DEAL_COMMISSION);
   }
   return result;
}

bool DailyLossReached()
{
   if(InpMaxDailyLossPct <= 0.0) return false;
   double result = g_realized;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(PositionGetTicket(i) > 0 && IsOwnPosition())
         result += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   double startBalance = AccountInfoDouble(ACCOUNT_BALANCE) - g_realized;
   return result <= -startBalance * InpMaxDailyLossPct / 100.0;
}

double NormalizePrice(double price)
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick > 0.0) price = MathRound(price / tick) * tick;
   return NormalizeDouble(price, _Digits);
}

bool TradeAccepted()
{
   uint code = g_trade.ResultRetcode();
   return code == TRADE_RETCODE_DONE || code == TRADE_RETCODE_PLACED || code == TRADE_RETCODE_DONE_PARTIAL;
}

void LogTradeError(string action)
{
   Print("[NMB] FAILED to ", action, ": ", g_trade.ResultRetcode(), " ", g_trade.ResultRetcodeDescription());
}

void SetStatus(string text)
{
   if(text == g_status) return;
   g_status = text;
   if(!MQLInfoInteger(MQL_TESTER) || MQLInfoInteger(MQL_VISUAL_MODE))
      Comment("Nasdaq Momentum Bot\n" + g_status);
}

//+------------------------------------------------------------------+
//| CLOCK: broker server time <-> New York time                      |
//+------------------------------------------------------------------+
datetime DateOf(int year, int month, int day)
{
   // Days since 1970-01-01, counting years from March so leap days fall at the end
   int y   = (month <= 2) ? year - 1 : year;
   int doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
   return (datetime)(y * 365 + y / 4 - y / 100 + y / 400 + doy - 719468) * 86400;
}

int WeekdayOf(datetime day) // 0 = Sunday
{
   return (int)((day / 86400 + 4) % 7);
}

// nth weekday of a month; nth = -1 means the last one
datetime NthWeekday(int year, int month, int weekday, int nth)
{
   if(nth > 0)
   {
      datetime first = DateOf(year, month, 1);
      return first + ((weekday - WeekdayOf(first) + 7) % 7 + (nth - 1) * 7) * 86400;
   }
   datetime last = (month == 12 ? DateOf(year + 1, 1, 1) : DateOf(year, month + 1, 1)) - 86400;
   return last - ((WeekdayOf(last) - weekday + 7) % 7) * 86400;
}

int YearOf(datetime time)
{
   MqlDateTime parts;
   TimeToStruct(time, parts);
   return parts.year;
}

bool IsUsSummer(datetime time)
{
   int year = YearOf(time);
   return time >= NthWeekday(year, 3, 0, 2) && time < NthWeekday(year, 11, 0, 1);
}

int ServerOffset(datetime time) // Seconds ahead of GMT
{
   bool summer = false;
   if(InpServerDst == DST_US) summer = IsUsSummer(time);
   if(InpServerDst == DST_EU)
   {
      int year = YearOf(time);
      summer = time >= NthWeekday(year, 3, 0, -1) && time < NthWeekday(year, 10, 0, -1);
   }
   return (int)MathRound(InpServerGmtWinter * 3600.0) + (summer ? 3600 : 0);
}

datetime ServerToNewYork(datetime server)
{
   datetime winter = server - ServerOffset(server) - 5 * 3600;
   return winter + (IsUsSummer(winter) ? 3600 : 0);
}

datetime NewYorkToServer(datetime day, int minute)
{
   datetime gmt = day + minute * 60 + (IsUsSummer(day + 43200) ? 4 : 5) * 3600;
   return gmt + ServerOffset(gmt);
}

// A wrong clock setting would trade the wrong hours without any visible error
bool ClockIsRight()
{
   if(MQLInfoInteger(MQL_TESTER)) return true; // The tester has no real GMT clock
   double actual = MathRound((double)(TimeTradeServer() - TimeGMT()) / 1800.0) / 2.0;
   double wanted = ServerOffset(TimeTradeServer()) / 3600.0;
   if(MathAbs(actual - wanted) < 0.25) return true;
   Alert("[NMB] Entry skipped: the server is at GMT", (actual >= 0 ? "+" : ""), actual,
         " but the inputs say GMT", (wanted >= 0 ? "+" : ""), wanted, ". Fix the Server Clock inputs.");
   g_wantEntry = false;
   g_target    = 0;
   return false;
}

//+------------------------------------------------------------------+
//| US STOCK MARKET CALENDAR (closed days and early closes)          |
//+------------------------------------------------------------------+
datetime Observed(datetime day)
{
   if(WeekdayOf(day) == 6) return day - 86400;
   if(WeekdayOf(day) == 0) return day + 86400;
   return day;
}

datetime EasterSunday(int y)
{
   int a = y % 19, b = y / 100, c = y % 100;
   int h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
   int l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7;
   int m = (a + 11 * h + 22 * l) / 451;
   int n = h + l - 7 * m + 114;
   return DateOf(y, n / 31, n % 31 + 1);
}

bool IsTradingDay(datetime day)
{
   int weekday = WeekdayOf(day);
   if(weekday == 0 || weekday == 6) return false;

   int      y            = YearOf(day);
   datetime newYear      = DateOf(y, 1, 1);
   datetime thanksgiving = NthWeekday(y, 11, 4, 4);

   if(day == newYear || (WeekdayOf(newYear) == 0 && day == newYear + 86400)) return false;
   if(day == NthWeekday(y, 1, 1, 3))         return false; // Martin Luther King Day
   if(day == NthWeekday(y, 2, 1, 3))         return false; // Presidents Day
   if(day == EasterSunday(y) - 2 * 86400)    return false; // Good Friday
   if(day == NthWeekday(y, 5, 1, -1))        return false; // Memorial Day
   if(y >= 2022 && day == Observed(DateOf(y, 6, 19))) return false; // Juneteenth
   if(day == Observed(DateOf(y, 7, 4)))      return false; // Independence Day
   if(day == NthWeekday(y, 9, 1, 1))         return false; // Labor Day
   if(day == thanksgiving)                   return false;
   if(day == Observed(DateOf(y, 12, 25)))    return false; // Christmas

   // 13:00 closes: the half-hour checks do not fit, so these days are skipped
   if(day == thanksgiving + 86400)           return false;
   if(day == DateOf(y, 7, 3))                return false;
   if(day == DateOf(y, 12, 24))              return false;
   return true;
}
//+------------------------------------------------------------------+
