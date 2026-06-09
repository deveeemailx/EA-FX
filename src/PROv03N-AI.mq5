//+------------------------------------------------------------------+
//| PROv03N-AI Expert Advisor                                        |
//| Version: v3.21 — Duplicate Order Prevention                      |
//| Improvements:                                                    |
//|   1. Magic Number support                                        |
//|   2. Correct GetLastPrice / GetLastLot (sort by open time)       |
//|   3. Removed dead code IsSidewayMarket() memory leak             |
//|   4. Lot normalization per broker spec                           |
//|   5. Error handling after every trade.Buy/Sell/etc.              |
//|   6. Recovery flag auto-reset when positions are gone            |
//|   7. DeleteFirstPendingIfOutsideGrid threshold fixed (3x grid)   |
//|   8. Input validation in OnInit()                                |
//|   9. Dashboard shows Market Mode, Grid, ATR, ADX                 |
//|  10. Log filename uses safe date format (YYYYMMDD)               |
//|  11. CanOpenTrade() uses millisecond-based cooldown              |
//|  12. GetLocalHour() renamed from GetThaiHour()                   |
//|  13. [v3.21] OneOrderPerBar gate — at most 1 order per bar/dir  |
//|  14. [v3.21] MarkOrderPlaced() only after trade success          |
//|  15. [v3.21] CanOpenOnThisBar() prevents same-bar duplicates     |
//+------------------------------------------------------------------+
#property strict
#property copyright "PROv03N-AI"
#property version   "3.21"
#property description "Grid + Recovery + Trailing/Lock Profit EA (AI-Improved)"

#include <Trade/Trade.mqh>
CTrade trade;

//===== INPUT PARAMETERS =====

// --- Magic & Identity ---
input long   MagicNumber       = 20240001;   // Magic Number (unique per EA instance)

// --- Lot Settings ---
input double MinLot            = 0.01;       // Minimum Lot Size
input double MaxLot            = 5.0;        // Maximum Lot Size
input double LotStep           = 0.03;       // Lot increment per grid level

// --- Order Limits ---
input int    MaxOrders         = 6;          // Maximum open positions per side

// --- ATR Settings ---
input int    ATR_Period        = 14;         // ATR Period
input double ATR_Multiplier    = 2.5;        // ATR Multiplier for base grid

// --- ADX Settings ---
input int    ADX_Period        = 14;         // ADX Period

// --- Grid Settings ---
input int    FirstLimitDistance = 500;       // Distance (pts) for first pending order

// --- Profit Management ---
input double LockStartProfit   = 50.0;       // Profit ($) to start locking
input double LockStep          = 30.0;       // Lock step ($)
input double StartTrailing     = 60.0;       // Profit ($) to start trailing
input double TrailingStep      = 30.0;       // Trailing step ($)
input double BasketTP          = 100.0;      // Total basket take profit ($)
input double RecoveryLevel     = -10.0;      // Floating profit ($) threshold for recovery

// --- Trade Behavior ---
input bool   AllWaysTrade      = true;       // Trade every tick (false = new candle only)

// --- Session Filter ---
input bool   UseSessionFilter  = true;       // Enable session filter
input int    AsiaStart         = 6;          // Asia session start (local time)
input int    AsiaEnd           = 14;         // Asia session end (local time)
input int    LondonStart       = 14;         // London session start (local time)
input int    LondonEnd         = 20;         // London session end (local time)
input int    NYStart           = 19;         // NY session start (local time)
input int    NYEnd             = 23;         // NY session end (local time)
input bool   TradeAsia         = false;      // Trade during Asia session
input bool   TradeLondon       = true;       // Trade during London session
input bool   TradeNY           = true;       // Trade during NY session
input int    TimeOffset        = 7;          // Broker time → Local time offset (hours)

// --- Risk Filters ---
input double MaxSpread         = 400;        // Maximum allowed spread (points)
input double MaxDrawdownPercent = 30.0;      // Maximum allowed drawdown (%)

// --- Trade Cooldown ---
input int    TradeCooldownMs   = 500;        // Minimum ms between trades (anti-duplicate)
input bool   OneOrderPerBar    = true;       // Allow only 1 new order per bar (prevents duplicates)

//===== CONSTANTS (disabled individual SL/TP, use basket management instead) =====
const int StopLossPips   = 0;
const int TakeProfitPips = 0;

//===== GLOBAL STATE =====
bool     RecoveryBuyTriggered  = false;
bool     RecoverySellTriggered = false;

int      ATR_Handle = INVALID_HANDLE;
int      ADX_Handle = INVALID_HANDLE;
int      MA_Handle  = INVALID_HANDLE;

ulong    LastTradeTickCount = 0;

// [FIX v3.21] One-order-per-bar tracking to prevent duplicate orders
datetime lastBuyBarTime  = 0;
datetime lastSellBarTime = 0;

int      logFileHandle      = INVALID_HANDLE;
int      logFileHandleEvent = INVALID_HANDLE;

datetime lastLogTime  = 0;
double   PeakProfit   = 0;
double   LockedProfit = 0;
double   maxDD        = 0;

//===== MARKET MODE ENUM =====
enum MARKET_MODE
{
   MODE_SIDEWAY,
   MODE_TREND_UP,
   MODE_TREND_DOWN
};

//+------------------------------------------------------------------+
//| DASHBOARD                                                        |
//+------------------------------------------------------------------+
void UpdateMaxDD(double dd)
{
   if(dd > maxDD) maxDD = dd;
}

string GetRiskLevel(double dd)
{
   if(dd < 5)  return "✅ LOW";
   if(dd < 10) return "⚠️  MEDIUM";
   if(dd < 20) return "🔶 HIGH";
   return "🔴 DANGER";
}

void ShowDashboard()
{
   double balance     = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity      = AccountInfoDouble(ACCOUNT_EQUITY);
   double dd          = (balance > 0) ? ((balance - equity) / balance * 100.0) : 0;
   double floating    = equity - balance;
   double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);

   UpdateMaxDD(dd);

   string risk     = GetRiskLevel(dd);
   double lotsB    = TotalLots(POSITION_TYPE_BUY);
   double lotsS    = TotalLots(POSITION_TYPE_SELL);
   int    buyCnt   = CountPositions(POSITION_TYPE_BUY);
   int    sellCnt  = CountPositions(POSITION_TYPE_SELL);
   double profit   = BasketProfitAll();

   MARKET_MODE mode = GetMarketMode();
   double gridStep  = AdaptiveGridStep();
   double atr       = GetATR();
   double adx       = GetADX();

   string recoveryB = RecoveryBuyTriggered  ? "🔄 BUY"  : "—";
   string recoveryS = RecoverySellTriggered ? "🔄 SELL" : "—";

   Comment(
      "════════ PROv03N-AI DASHBOARD ════════\n",
      "Symbol   : ", _Symbol, "   Magic: ", IntegerToString(MagicNumber), "\n",
      "Mode     : ", MarketModeToString(mode), "\n",
      "Grid Step: ", DoubleToString(gridStep, 1), " pts  ATR: ", DoubleToString(atr / _Point, 1), " pts  ADX: ", DoubleToString(adx, 1), "\n",
      "──────────────────────────────────────\n",
      "Balance  : ", DoubleToString(balance, 2), "\n",
      "Equity   : ", DoubleToString(equity, 2), "\n",
      "Floating : ", DoubleToString(floating, 2), "\n",
      "Profit   : ", DoubleToString(profit, 2), "\n",
      "──────────────────────────────────────\n",
      "DD       : ", DoubleToString(dd, 2), "%   Max DD: ", DoubleToString(maxDD, 2), "%\n",
      "Risk     : ", risk, "\n",
      "Margin   : ", DoubleToString(marginLevel, 2), "%\n",
      "──────────────────────────────────────\n",
      "Buy  Pos : ", IntegerToString(buyCnt), "  Lots: ", DoubleToString(lotsB, 2), "\n",
      "Sell Pos : ", IntegerToString(sellCnt), "  Lots: ", DoubleToString(lotsS, 2), "\n",
      "Recovery : ", recoveryB, " / ", recoveryS, "\n",
      "══════════════════════════════════════"
   );
}

void OnTimer()
{
   ShowDashboard();
}

//+------------------------------------------------------------------+
//| FILTERS                                                          |
//+------------------------------------------------------------------+
bool SpreadOK()
{
   return (SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) <= (long)MaxSpread);
}

// [FIX #12] Renamed from GetThaiHour() → GetLocalHour() (generic)
int GetLocalHour()
{
   datetime serverTime = TimeCurrent();
   datetime localTime  = serverTime + (TimeOffset * 3600);

   MqlDateTime ts;
   TimeToStruct(localTime, ts);
   return ts.hour;
}

bool IsInSession(int start, int end, int hour)
{
   if(start < end) return (hour >= start && hour < end);
   return (hour >= start || hour < end);
}

bool AllowTradingNow()
{
   if(!UseSessionFilter) return true;

   int hour = GetLocalHour();

   if(TradeAsia   && IsInSession(AsiaStart,   AsiaEnd,   hour)) return true;
   if(TradeLondon && IsInSession(LondonStart, LondonEnd, hour)) return true;
   if(TradeNY     && IsInSession(NYStart,     NYEnd,     hour)) return true;

   return false;
}

bool IsEquitySafe()
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   if(balance <= 0) return true;
   double dd = ((balance - equity) / balance) * 100.0;
   return (dd < MaxDrawdownPercent);
}

bool IsNewCandle()
{
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(_Symbol, _Period, 0);
   if(currentBarTime <= 0) return false;
   if(currentBarTime != lastBarTime)
   {
      lastBarTime = currentBarTime;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| INDICATOR READERS                                                |
//+------------------------------------------------------------------+
double GetATR()
{
   double buf[];
   if(CopyBuffer(ATR_Handle, 0, 0, 1, buf) <= 0) return 0;
   return buf[0];
}

double GetADX()
{
   double buf[];
   if(CopyBuffer(ADX_Handle, 0, 0, 1, buf) <= 0) return 0;
   return buf[0];
}

double GetMA(int shift)
{
   double buf[];
   if(CopyBuffer(MA_Handle, 0, shift, 1, buf) <= 0) return 0;
   return buf[0];
}

//+------------------------------------------------------------------+
//| MARKET MODE                                                      |
//+------------------------------------------------------------------+
MARKET_MODE GetMarketMode()
{
   double adx       = GetADX();
   double ma_current = GetMA(0);
   double ma_prev    = GetMA(5);

   if(ma_current == 0 || ma_prev == 0) return MODE_SIDEWAY;

   double slope = (ma_current - ma_prev) / _Point;

   if(adx < 20 && MathAbs(slope) < 50)  return MODE_SIDEWAY;
   if(slope >  50 && adx > 20)           return MODE_TREND_UP;
   if(slope < -50 && adx > 20)           return MODE_TREND_DOWN;

   return MODE_SIDEWAY;
}

string MarketModeToString(MARKET_MODE mode)
{
   switch(mode)
   {
      case MODE_SIDEWAY:    return "↔ SIDEWAY";
      case MODE_TREND_UP:   return "↑ TREND UP";
      case MODE_TREND_DOWN: return "↓ TREND DOWN";
   }
   return "UNKNOWN";
}

//+------------------------------------------------------------------+
//| ADAPTIVE GRID                                                    |
//+------------------------------------------------------------------+
double AdaptiveGridStep()
{
   double atr = GetATR();
   double adx = GetADX();

   double baseGrid   = (atr * ATR_Multiplier) / _Point;
   double trendScale = 0.8 + (adx / 50.0);  // ADX 0→0.8, ADX 25→1.3, ADX 50→1.8
   double volScale   = 1.0;

   if(atr > 10) volScale *= 0.8;
   if(atr > 20) volScale *= 0.6;

   return baseGrid * trendScale * volScale;
}

//+------------------------------------------------------------------+
//| SL / TP HELPERS                                                  |
//+------------------------------------------------------------------+
double GetSlPrice(bool isBuy, double entryPrice)
{
   if(StopLossPips <= 0) return 0;
   return (isBuy ? (entryPrice - StopLossPips * _Point)
                 : (entryPrice + StopLossPips * _Point));
}

double GetTpPrice(bool isBuy, double entryPrice)
{
   if(TakeProfitPips <= 0) return 0;
   return (isBuy ? (entryPrice + TakeProfitPips * _Point)
                 : (entryPrice - TakeProfitPips * _Point));
}

//+------------------------------------------------------------------+
//| [FIX #5] LOT NORMALIZATION                                       |
//+------------------------------------------------------------------+
double NormalizeLot(double lot)
{
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double minVol = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxVol = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   if(step <= 0) step = 0.01;
   lot = MathFloor(lot / step) * step;
   lot = MathMax(lot, minVol);
   lot = MathMin(lot, maxVol);
   return NormalizeDouble(lot, 2);
}

//+------------------------------------------------------------------+
//| [FIX #7] DELETE FIRST PENDING IF TOO FAR (threshold = 3× grid)  |
//+------------------------------------------------------------------+
bool DeleteFirstPendingIfOutsideGrid(double gridStep)
{
   ulong    firstTicket = 0;
   datetime firstTime   = 0;
   double   firstPrice  = 0;

   for(int i = 0; i < OrdersTotal(); i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || !OrderSelect(ticket)) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != MagicNumber) continue;

      int type = (int)OrderGetInteger(ORDER_TYPE);
      if(type != ORDER_TYPE_BUY_LIMIT  && type != ORDER_TYPE_SELL_LIMIT &&
         type != ORDER_TYPE_BUY_STOP   && type != ORDER_TYPE_SELL_STOP)
         continue;

      datetime setupTime = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      double   price     = OrderGetDouble(ORDER_PRICE_OPEN);

      if(firstTicket == 0 || setupTime < firstTime)
      {
         firstTicket = ticket;
         firstTime   = setupTime;
         firstPrice  = price;
      }
   }

   if(firstTicket == 0) return false;

   double currentPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double distance     = MathAbs(firstPrice - currentPrice) / _Point;

   // [FIX #7] Was: >= gridStep (too aggressive). Now: >= 3× gridStep
   if(distance >= gridStep * 3.0)
   {
      if(trade.OrderDelete(firstTicket))
         Print("Deleted stale pending #", firstTicket, " distance=", DoubleToString(distance,1), " pts");
      else
         Print("OrderDelete failed #", firstTicket, " err=", trade.ResultRetcode());
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| [FIX #11] TRADE COOLDOWN (millisecond-based)                     |
//+------------------------------------------------------------------+
// [FIX v3.21] Timestamp now updated ONLY after successful trade
// Plus optional OneOrderPerBar gate to prevent duplicates
bool CanOpenTrade()
{
   ulong now = GetTickCount64();
   if((long)(now - LastTradeTickCount) < (ulong)TradeCooldownMs)
      return false;
   // OneOrderPerBar gate is checked per-direction in MarkOrderPlaced()
   return true;
}

// [FIX v3.21] Called AFTER trade.Buy()/Sell() succeeds
void MarkOrderPlaced(ENUM_POSITION_TYPE type)
{
   LastTradeTickCount = GetTickCount64();

   datetime currentBar = iTime(_Symbol, _Period, 0);
   if(currentBar <= 0) currentBar = TimeCurrent();

   if(type == POSITION_TYPE_BUY)
      lastBuyBarTime = currentBar;
   else
      lastSellBarTime = currentBar;
}

// [FIX v3.21] Gate: allow at most 1 new order per bar per direction
bool CanOpenOnThisBar(ENUM_POSITION_TYPE type)
{
   if(!OneOrderPerBar) return true;

   datetime currentBar = iTime(_Symbol, _Period, 0);
   if(currentBar <= 0) currentBar = TimeCurrent();

   if(type == POSITION_TYPE_BUY)
      return (lastBuyBarTime != currentBar);
   else
      return (lastSellBarTime != currentBar);
}

// [FIX v3.22] Anti-duplicate fingerprint guard by (Type + Price + Time)
bool IsFingerprintSafe(ENUM_ORDER_TYPE type, double price)
{
   if(!UseFingerprintFilter) return true;

   datetime now = TimeCurrent();
   int elapsed = (int)(now - lastPlacedFingerprintTime);

   // Check if we are within the time blockage window
   if(elapsed < FingerprintWindowSeconds)
   {
      // If the pending/market order type matches the previous one within this window
      if(type == lastPlacedFingerprintType)
      {
         // And the price distance is within the block buffer
         double pDiff = MathAbs(price - lastPlacedFingerprintPrice) / _Point;
         if(pDiff <= FingerprintPriceBufferPts)
         {
            Print("🛡️ Duplicate fingerprint blocked: Type=", EnumToString(type), 
                  " Price=", DoubleToString(price, _Digits), " (Matches within ", 
                  elapsed, "s, distance=", DoubleToString(pDiff, 1), " pts)");
            return false;
         }
      }
   }
   return true;
}

// [FIX v3.22] Register order parameters upon successful placement
void RegisterFingerprint(ENUM_ORDER_TYPE type, double price)
{
   lastPlacedFingerprintTime  = TimeCurrent();
   lastPlacedFingerprintType  = type;
   lastPlacedFingerprintPrice = price;
}

//+------------------------------------------------------------------+
//| POSITION SUMMARY                                                 |
//+------------------------------------------------------------------+
void GetPositionSummary(int &buyCount, int &sellCount,
                        double &buyProfit, double &sellProfit, double &allProfit)
{
   buyCount  = 0; sellCount  = 0;
   buyProfit = 0; sellProfit = 0; allProfit = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;  // [FIX #3]

      ENUM_POSITION_TYPE type   = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double             profit = PositionGetDouble(POSITION_PROFIT);
      allProfit += profit;

      if(type == POSITION_TYPE_BUY)  { buyCount++;  buyProfit  += profit; }
      else                           { sellCount++; sellProfit += profit; }
   }
}

//+------------------------------------------------------------------+
//| COUNT POSITIONS (magic-filtered)                                 |
//+------------------------------------------------------------------+
int CountPositions(ENUM_POSITION_TYPE type)
{
   int count = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;  // [FIX #3]
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type) count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| BASKET PROFIT                                                    |
//+------------------------------------------------------------------+
double BasketProfitAll()
{
   double profit = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      profit += PositionGetDouble(POSITION_PROFIT);
   }
   return profit;
}

double BasketProfitType(ENUM_POSITION_TYPE type)
{
   double profit = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type)
         profit += PositionGetDouble(POSITION_PROFIT);
   }
   return profit;
}

//+------------------------------------------------------------------+
//| TOTAL LOTS                                                       |
//+------------------------------------------------------------------+
double TotalLots(ENUM_POSITION_TYPE type)
{
   double lots = 0;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type)
         lots += PositionGetDouble(POSITION_VOLUME);
   }
   return lots;
}

//+------------------------------------------------------------------+
//| CLOSE POSITIONS                                                  |
//+------------------------------------------------------------------+
void ClosePositions(ENUM_POSITION_TYPE type)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type)
      {
         if(!trade.PositionClose(ticket))
            Print("ClosePositions failed #", ticket, " err=", trade.ResultRetcode());
      }
   }
}

void CloseAllPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if(!trade.PositionClose(ticket))
         Print("CloseAll failed #", ticket, " err=", trade.ResultRetcode());
   }
}

//+------------------------------------------------------------------+
//| DELETE PENDING                                                   |
//+------------------------------------------------------------------+
void DeletePending(ENUM_ORDER_TYPE type)
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || !OrderSelect(ticket)) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != MagicNumber) continue;  // [FIX #3]
      if((ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE) == type)
      {
         if(!trade.OrderDelete(ticket))
            Print("DeletePending failed #", ticket, " err=", trade.ResultRetcode());
      }
   }
}

bool HasPending()
{
   for(int i = 0; i < OrdersTotal(); i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || !OrderSelect(ticket)) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != MagicNumber) continue;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| [FIX #2] GET LAST PRICE / LOT (sorted by open time)             |
//+------------------------------------------------------------------+
double GetLastPrice(ENUM_POSITION_TYPE type)
{
   double   lastPrice  = 0;
   datetime latestTime = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != type) continue;

      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      if(openTime > latestTime)
      {
         latestTime = openTime;
         lastPrice  = PositionGetDouble(POSITION_PRICE_OPEN);
      }
   }
   return lastPrice;
}

double GetLastLot(ENUM_POSITION_TYPE type)
{
   double   lastLot    = MinLot;
   datetime latestTime = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)  continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != type) continue;

      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      if(openTime > latestTime)
      {
         latestTime = openTime;
         lastLot    = PositionGetDouble(POSITION_VOLUME);
      }
   }
   return lastLot;
}

//+------------------------------------------------------------------+
//| LOT PROGRESSION                                                  |
//+------------------------------------------------------------------+
double NextLotNormal(ENUM_POSITION_TYPE type)
{
   double lot = GetLastLot(type) + LotStep;
   return NormalizeLot(lot);  // [FIX #5]
}

double NextLotRecovery(ENUM_POSITION_TYPE type)
{
   double lot = GetLastLot(type) + LotStep;
   return NormalizeLot(lot);  // [FIX #5]
}

//+------------------------------------------------------------------+
//| PLACE FIRST ORDERS                                               |
//+------------------------------------------------------------------+
void PlaceFirstOrders()
{
   if(!CanOpenTrade()) return;

   bool canBuyBar  = CanOpenOnThisBar(POSITION_TYPE_BUY);
   bool canSellBar = CanOpenOnThisBar(POSITION_TYPE_SELL);
   if(!canBuyBar && !canSellBar) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   MARKET_MODE mode = GetMarketMode();
   bool placedAny = false;

   if(mode == MODE_SIDEWAY)
   {
      double buyLimit  = bid - FirstLimitDistance * _Point;
      double sellLimit = ask + FirstLimitDistance * _Point;

      if(canBuyBar)
      {
         if(trade.BuyLimit(NormalizeLot(MinLot), buyLimit, _Symbol,
                           GetSlPrice(true, buyLimit), GetTpPrice(true, buyLimit)))
         {
            MarkOrderPlaced(POSITION_TYPE_BUY);
            placedAny = true;
         }
         else
            Print("BuyLimit failed err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
      }

      if(canSellBar)
      {
         if(trade.SellLimit(NormalizeLot(MinLot), sellLimit, _Symbol,
                            GetSlPrice(false, sellLimit), GetTpPrice(false, sellLimit)))
         {
            MarkOrderPlaced(POSITION_TYPE_SELL);
            placedAny = true;
         }
         else
            Print("SellLimit failed err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
      }
   }
   else if(mode == MODE_TREND_UP)
   {
      double buyStop = ask + FirstLimitDistance * _Point;
      if(canBuyBar)
      {
         if(trade.BuyStop(NormalizeLot(MinLot), buyStop, _Symbol,
                          GetSlPrice(true, buyStop), GetTpPrice(true, buyStop)))
         {
            MarkOrderPlaced(POSITION_TYPE_BUY);
            placedAny = true;
         }
         else
            Print("BuyStop failed err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
      }
   }
   else if(mode == MODE_TREND_DOWN)
   {
      double sellStop = bid - FirstLimitDistance * _Point;
      if(canSellBar)
      {
         if(trade.SellStop(NormalizeLot(MinLot), sellStop, _Symbol,
                           GetSlPrice(false, sellStop), GetTpPrice(false, sellStop)))
         {
            MarkOrderPlaced(POSITION_TYPE_SELL);
            placedAny = true;
         }
         else
            Print("SellStop failed err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
      }
   }

   if(placedAny)
      LastTradeTickCount = GetTickCount64();
}

//+------------------------------------------------------------------+
//| PROFIT MANAGEMENT                                                |
//+------------------------------------------------------------------+
void TrailingProfit(double profit)
{
   if(profit < StartTrailing) return;

   if(profit > PeakProfit) PeakProfit = profit;

   if(PeakProfit - profit >= TrailingStep)
   {
      CloseAllPositions();
      PeakProfit             = 0;
      RecoveryBuyTriggered   = false;
      RecoverySellTriggered  = false;
      Print("✅ Trailing Profit Hit → Close All | Peak=", DoubleToString(PeakProfit,2),
            " Profit=", DoubleToString(profit,2));
   }
}

void LockProfit(double profit)
{
   if(profit < LockStartProfit) return;

   double newLock = profit - LockStep;
   if(newLock > LockedProfit) LockedProfit = newLock;

   if(profit <= LockedProfit)
   {
      CloseAllPositions();
      Print("✅ Lock Profit Hit → Close All | Locked=", DoubleToString(LockedProfit,2),
            " Profit=", DoubleToString(profit,2));
      LockedProfit          = 0;
      PeakProfit            = 0;
      RecoveryBuyTriggered  = false;
      RecoverySellTriggered = false;
   }
}

//+------------------------------------------------------------------+
//| [FIX #6] AUTO-RESET RECOVERY FLAGS                               |
//+------------------------------------------------------------------+
void CheckResetRecoveryFlags()
{
   if(CountPositions(POSITION_TYPE_BUY) == 0 && RecoveryBuyTriggered)
   {
      RecoveryBuyTriggered = false;
      Print("Recovery BUY flag reset (no buy positions)");
   }
   if(CountPositions(POSITION_TYPE_SELL) == 0 && RecoverySellTriggered)
   {
      RecoverySellTriggered = false;
      Print("Recovery SELL flag reset (no sell positions)");
   }
}

//+------------------------------------------------------------------+
//| LOG                                                              |
//+------------------------------------------------------------------+
void WriteLog()
{
   datetime now = TimeCurrent();
   if(now - lastLogTime < 300) return;  // every 5 minutes
   lastLogTime = now;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double profit  = BasketProfitAll();
   int    buyCnt  = CountPositions(POSITION_TYPE_BUY);
   int    sellCnt = CountPositions(POSITION_TYPE_SELL);
   double atr     = GetATR();
   double adx     = GetADX();
   double grid    = AdaptiveGridStep();

   if(logFileHandle != INVALID_HANDLE)
   {
      FileWrite(logFileHandle, _Symbol, TimeToString(now, TIME_DATE | TIME_MINUTES),
                balance, equity, profit, buyCnt, sellCnt,
                DoubleToString(atr, 5), DoubleToString(adx, 2), DoubleToString(grid, 1));
      FileFlush(logFileHandle);
   }
}

//+------------------------------------------------------------------+
//| OnInit                                                           |
//+------------------------------------------------------------------+
int OnInit()
{
   // [FIX #8] Input validation
   if(MinLot <= 0 || MaxLot < MinLot || LotStep <= 0)
   {
      Print("❌ Invalid Lot settings: MinLot=", MinLot, " MaxLot=", MaxLot, " LotStep=", LotStep);
      return INIT_PARAMETERS_INCORRECT;
   }
   if(MaxOrders <= 0)
   {
      Print("❌ Invalid MaxOrders: ", MaxOrders);
      return INIT_PARAMETERS_INCORRECT;
   }
   if(BasketTP <= 0 || LockStartProfit <= 0 || StartTrailing <= 0)
   {
      Print("❌ Invalid Profit settings");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(MaxDrawdownPercent <= 0 || MaxDrawdownPercent >= 100)
   {
      Print("❌ Invalid MaxDrawdownPercent: ", MaxDrawdownPercent);
      return INIT_PARAMETERS_INCORRECT;
   }

   // Indicator handles
   ATR_Handle = iATR(_Symbol, _Period, ATR_Period);
   ADX_Handle = iADX(_Symbol, _Period, ADX_Period);
   MA_Handle  = iMA(_Symbol, _Period, 50, 0, MODE_EMA, PRICE_CLOSE);

   if(ATR_Handle == INVALID_HANDLE || ADX_Handle == INVALID_HANDLE || MA_Handle == INVALID_HANDLE)
   {
      Print("❌ Indicator handle error");
      return INIT_FAILED;
   }

   // Magic number
   trade.SetExpertMagicNumber(MagicNumber);  // [FIX #3]

   // [FIX #10] Safe log filename: YYYYMMDD format (no slashes or spaces)
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   string dateStr = StringFormat("%04d%02d%02d", dt.year, dt.mon, dt.day);

   string symbolSafe = _Symbol;
   StringReplace(symbolSafe, ":", "_");
   StringReplace(symbolSafe, "/", "_");

   string filename      = "PROv03N_Log_"   + symbolSafe + "_" + dateStr + ".csv";
   string filenameEvent = "PROv03N_Event_" + symbolSafe + "_" + dateStr + ".csv";

   logFileHandle      = FileOpen(filename,      FILE_WRITE | FILE_CSV | FILE_SHARE_WRITE);
   logFileHandleEvent = FileOpen(filenameEvent, FILE_WRITE | FILE_CSV | FILE_SHARE_WRITE);

   if(logFileHandle == INVALID_HANDLE)
      Print("⚠️  Cannot open log file: ", filename, " err=", GetLastError());
   else
      FileWrite(logFileHandle, "Symbol","Time","Balance","Equity","Profit",
                "BuyCount","SellCount","ATR","ADX","Grid");

   if(logFileHandleEvent == INVALID_HANDLE)
      Print("⚠️  Cannot open event log file: ", filenameEvent, " err=", GetLastError());
   else
      FileWrite(logFileHandleEvent, "Symbol","Time","Event","Lot","Profit");

   EventSetTimer(1);

   Print("✅ PROv03N-AI initialized | Magic=", MagicNumber, " Symbol=", _Symbol);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   if(logFileHandle      != INVALID_HANDLE) FileClose(logFileHandle);
   if(logFileHandleEvent != INVALID_HANDLE) FileClose(logFileHandleEvent);
   Comment("");
}

//+------------------------------------------------------------------+
//| OnTick - Main Logic                                              |
//+------------------------------------------------------------------+
void OnTick()
{
   WriteLog();

   // --- Safety Filters ---
   if(!IsEquitySafe())     return;
   if(!AllowTradingNow())  return;
   if(!SpreadOK())         return;

   // [FIX #6] Auto-reset recovery flags if positions were manually closed
   CheckResetRecoveryFlags();

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   int    buyCount, sellCount;
   double buyProfit, sellProfit, totalProfit;
   GetPositionSummary(buyCount, sellCount, buyProfit, sellProfit, totalProfit);

   double gridStep = AdaptiveGridStep();
   datetime now    = TimeCurrent();

   // --- Delete stale pending orders ---
   if(DeleteFirstPendingIfOutsideGrid(gridStep)) return;

   // --- Profit Management ---
   LockProfit(totalProfit);
   TrailingProfit(totalProfit);

   if(totalProfit >= BasketTP)
   {
      CloseAllPositions();
      RecoveryBuyTriggered  = false;
      RecoverySellTriggered = false;
      PeakProfit            = 0;
      LockedProfit          = 0;
      Print("✅ BasketTP Hit → Close All | Profit=", DoubleToString(totalProfit,2));
      return;
   }

   // --- Delete opposite-side pending if already have position ---
   if(buyCount  > 0) DeletePending(ORDER_TYPE_SELL_LIMIT);
   if(sellCount > 0) DeletePending(ORDER_TYPE_BUY_LIMIT);

   // --- New candle gate (if AllWaysTrade = false) ---
   if(!AllWaysTrade && !IsNewCandle()) return;

   // --- Place first orders if market is flat ---
   if(buyCount == 0 && sellCount == 0 && !HasPending())
   {
      PlaceFirstOrders();
      return;
   }

   //================ BUY LOGIC =================
   if(buyCount > 0 && sellCount == 0 && buyCount < MaxOrders)
   {
      double lastPrice = GetLastPrice(POSITION_TYPE_BUY);

      // ----- NORMAL GRID -----
      if(!RecoveryBuyTriggered && totalProfit > RecoveryLevel)
      {
         if(bid >= lastPrice + gridStep * _Point)
         {
            double lot = NextLotNormal(POSITION_TYPE_BUY);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_BUY))
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               // [FIX #5] Error handling
               if(trade.Buy(lot, _Symbol, 0, sl, tp))
               {
                  MarkOrderPlaced(POSITION_TYPE_BUY);  // [FIX v3.21]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "BUY Normal", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("BUY Normal FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }

      // ----- RECOVERY TRIGGER -----
      else if(!RecoveryBuyTriggered && totalProfit <= RecoveryLevel)
      {
         double distance    = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect < 0)
         {
            double lot = NextLotNormal(POSITION_TYPE_BUY);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_BUY))
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               if(trade.Buy(lot, _Symbol, 0, sl, tp))
               {
                  RecoveryBuyTriggered = true;
                  MarkOrderPlaced(POSITION_TYPE_BUY);  // [FIX v3.21]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "BUY Recovery Trigger", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("BUY Recovery Trigger FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }

      // ----- RECOVERY GRID -----
      else if(RecoveryBuyTriggered)
      {
         double distance    = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect < 0)
         {
            double lot = NextLotRecovery(POSITION_TYPE_BUY);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_BUY))
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               if(trade.Buy(lot, _Symbol, 0, sl, tp))
               {
                  MarkOrderPlaced(POSITION_TYPE_BUY);  // [FIX v3.21]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "BUY Recovery Grid", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("BUY Recovery Grid FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }
   }

   //================ SELL LOGIC =================
   if(sellCount > 0 && buyCount == 0 && sellCount < MaxOrders)
   {
      double lastPrice = GetLastPrice(POSITION_TYPE_SELL);

      // ----- NORMAL GRID -----
      if(!RecoverySellTriggered && totalProfit > RecoveryLevel)
      {
         if(bid <= lastPrice - gridStep * _Point)
         {
            double lot = NextLotNormal(POSITION_TYPE_SELL);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_SELL) && IsFingerprintSafe(ORDER_TYPE_SELL, bid))
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               if(trade.Sell(lot, _Symbol, 0, sl, tp))
               {
                  MarkOrderPlaced(POSITION_TYPE_SELL);  // [FIX v3.21]
                  RegisterFingerprint(ORDER_TYPE_SELL, bid); // [FIX v3.22]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "SELL Normal", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("SELL Normal FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }

      // ----- RECOVERY TRIGGER -----
      else if(!RecoverySellTriggered && totalProfit <= RecoveryLevel)
      {
         double distance    = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect > 0)
         {
            double lot = NextLotNormal(POSITION_TYPE_SELL);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_SELL) && IsFingerprintSafe(ORDER_TYPE_SELL, bid))
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               if(trade.Sell(lot, _Symbol, 0, sl, tp))
               {
                  RecoverySellTriggered = true;
                  MarkOrderPlaced(POSITION_TYPE_SELL);  // [FIX v3.21]
                  RegisterFingerprint(ORDER_TYPE_SELL, bid); // [FIX v3.22]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "SELL Recovery Trigger", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("SELL Recovery Trigger FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }

      // ----- RECOVERY GRID -----
      else if(RecoverySellTriggered)
      {
         double distance    = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect > 0)
         {
            double lot = NextLotRecovery(POSITION_TYPE_SELL);
            if(CanOpenTrade() && CanOpenOnThisBar(POSITION_TYPE_SELL) && IsFingerprintSafe(ORDER_TYPE_SELL, bid))
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               if(trade.Sell(lot, _Symbol, 0, sl, tp))
               {
                  MarkOrderPlaced(POSITION_TYPE_SELL);  // [FIX v3.21]
                  RegisterFingerprint(ORDER_TYPE_SELL, bid); // [FIX v3.22]
                  if(logFileHandleEvent != INVALID_HANDLE)
                     FileWrite(logFileHandleEvent, _Symbol,
                               TimeToString(now, TIME_DATE | TIME_MINUTES),
                               "SELL Recovery Grid", DoubleToString(lot,2), DoubleToString(totalProfit,2));
               }
               else
                  Print("SELL Recovery Grid FAILED | err=", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
            }
         }
      }
   }
}
//+------------------------------------------------------------------+
