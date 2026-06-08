//+------------------------------------------------------------------+
//| Complete Grid EA                                                 |
//+------------------------------------------------------------------+
#property strict

#include <Trade/Trade.mqh>
CTrade trade;

//===== INPUT =====
input double MinLot = 0.01;
input double MaxLot = 5.0;
input double LotStep = 0.03;
input int MaxOrders = 6;

input int ATR_Period = 14;
input double ATR_Multiplier = 2.5;

input int ADX_Period = 14;

input int FirstLimitDistance = 500;

const int StopLossPips = 0; // disabled
const int TakeProfitPips = 0; // disabled

input double LockStartProfit = 50.0; 
input double LockStep        = 30.0;  
input double StartTrailing = 60.0;   
input double TrailingStep  = 30.0;
input double BasketTP = 100.0;
input double RecoveryLevel = -10;
input bool AllWaysTrade = true;
input bool UseSessionFilter = true;

// Session Time (Thai Time)
input int AsiaStart   = 6;
input int AsiaEnd     = 14;

input int LondonStart = 14;
input int LondonEnd   = 20;

input int NYStart     = 19;
input int NYEnd       = 23;

input bool TradeAsia   = false;
input bool TradeLondon = true;
input bool TradeNY     = true;

// Time offset (Broker → Thai)
input int TimeOffset = 7;

// Spread Filter
input double MaxSpread = 400;

// Equity Protection
input double MaxDrawdownPercent = 30.0;

bool RecoveryBuyTriggered=false;
bool RecoverySellTriggered=false;

int ATR_Handle;
int ADX_Handle;

datetime LastTradeTime = 0;
//----- log---------
int logFileHandle = INVALID_HANDLE;
int logFileHandleEvent = INVALID_HANDLE;
datetime lastLogTime = 0;
double PeakProfit = 0;
double LockedProfit = 0;
// ===== MARKET MODE =====
enum MARKET_MODE
{
   MODE_SIDEWAY,
   MODE_TREND_UP,
   MODE_TREND_DOWN
};

int MA_Handle;

//-------- dash board ------
double maxDD = 0;

void UpdateMaxDD(double dd)
{
   if(dd > maxDD)
      maxDD = dd;
}

string GetRiskLevel(double dd)
{
   if(dd < 5) return "LOW";
   if(dd < 10) return "MEDIUM";
   if(dd < 20) return "HIGH";
   return "DANGER";
}

void ShowDashboard()
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);

   double dd = (balance - equity) / balance * 100.0;
   double floating = equity - balance;
   double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);

   UpdateMaxDD(dd);

   string risk = GetRiskLevel(dd);
   double lots = TotalLots(POSITION_TYPE_BUY) + TotalLots(POSITION_TYPE_SELL);

   string recovery = (dd <= -RecoveryLevel ? "ACTIVE" : "OFF");

   Comment(
   "===== EA RISK DASHBOARD =====\n",
   "Symbol: ", _Symbol, "\n",
   "Balance: ", DoubleToString(balance,2), "\n",
   "Equity: ", DoubleToString(equity,2), "\n",
   "Floating: ", DoubleToString(floating,2), "\n",
   "-----------------------------\n",
   "DD: ", DoubleToString(dd,2), "%\n",
   "Max DD: ", DoubleToString(maxDD,2), "%\n",
   "Risk: ", risk, "\n",
   "-----------------------------\n",
   "Total Lots: ", DoubleToString(lots,2), "\n",
   "Margin Level: ", DoubleToString(marginLevel,2), "%\n",
   "Recovery Mode: ", recovery, "\n",
   "============================="
   );
}

void OnTimer()
{
   ShowDashboard();
}

//--------------------------------------------------
bool SpreadOK()
{
   return(SymbolInfoInteger(_Symbol,SYMBOL_SPREAD) <= MaxSpread);
}
//----------- Fillter trade system --------------------
int GetThaiHour()
{
   datetime serverTime = TimeCurrent();
   datetime thaiTime   = serverTime + (TimeOffset * 3600);

   MqlDateTime timeStruct;
   TimeToStruct(thaiTime, timeStruct);

   return timeStruct.hour;
}


bool IsInSession(int start,int end,int hour)
{
   if(start < end)
      return (hour >= start && hour < end);
   else
      return (hour >= start || hour < end);
}

bool AllowTradingNow()
{
   if(!UseSessionFilter)
      return true;

   int hour = GetThaiHour();

   if(TradeAsia && IsInSession(AsiaStart,AsiaEnd,hour))
      return true;

   if(TradeLondon && IsInSession(LondonStart,LondonEnd,hour))
      return true;

   if(TradeNY && IsInSession(NYStart,NYEnd,hour))
      return true;

   return false;
}

bool IsEquitySafe()
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);

   double dd = ((balance - equity) / balance) * 100.0;

   return dd < MaxDrawdownPercent;
}

//--------- Open New Candle---------------------
bool IsNewCandle()
{
   static datetime lastBarTime = 0;

   datetime currentBarTime = iTime(_Symbol, _Period, 0);

   if(currentBarTime <= 0)
      return false;

   if(currentBarTime != lastBarTime)
   {
      lastBarTime = currentBarTime;
      return true;
   }

   return false;
}
//--------------------------------------------------

double GetATR()
{
   double buffer[];

   if(CopyBuffer(ATR_Handle,0,0,1,buffer)<=0)
      return 0;

   return buffer[0];
}

double GetADX()
{
   double buffer[];

   if(CopyBuffer(ADX_Handle,0,0,1,buffer)<=0)
      return 0;

   return buffer[0];
}

double GetMA(int shift)
{
   double buffer[];

   if(CopyBuffer(MA_Handle,0,shift,1,buffer) <= 0)
      return 0;

   return buffer[0];
}

MARKET_MODE GetMarketMode()
{
   double adx = GetADX();

   double ma_current = GetMA(0);
   double ma_prev    = GetMA(5);

   // กัน error
   if(ma_current == 0 || ma_prev == 0)
      return MODE_SIDEWAY;

   double slope = (ma_current - ma_prev) / _Point;

   // ===== SIDEWAY =====
   if(adx < 20 && MathAbs(slope) < 50)
      return MODE_SIDEWAY;

   // ===== TREND UP =====
   if(slope > 50 && adx > 20)
      return MODE_TREND_UP;

   // ===== TREND DOWN =====
   if(slope < -50 && adx > 20)
      return MODE_TREND_DOWN;

   return MODE_SIDEWAY;
}

// mode string
string MarketModeToString(MARKET_MODE mode)
{
   switch(mode)
   {
      case MODE_SIDEWAY:   return "SIDEWAY";
      case MODE_TREND_UP:  return "TREND UP";
      case MODE_TREND_DOWN:return "TREND DOWN";
   }
   return "UNKNOWN";
}

//---- smooth grid v3.1-----
double AdaptiveGridStep()
{
   double atr = GetATR();
   double adx = GetADX();

   // --- Base Grid ---
   double baseGrid = (atr * ATR_Multiplier) / _Point;

   // --- ADX Scaling (0.8 → 1.5 แบบ smooth) ---
   double trendScale = 0.8 + (adx / 50.0);  
   // ADX 0 → 0.8
   // ADX 25 → 1.3
   // ADX 50 → 1.8

   // --- ATR Scaling (normalize volatility) ---
   double volScale = 1.0;

   if(atr > 10)
      volScale *= 0.8;

   if(atr > 20)
      volScale *= 0.6;

   // --- Combine ---
   double grid = baseGrid * trendScale * volScale;

   return grid;
}

double GetSlPrice(bool isBuy, double entryPrice)
{
   if(StopLossPips <= 0)
      return 0;

   return (isBuy ? (entryPrice - StopLossPips * _Point) : (entryPrice + StopLossPips * _Point));
}

double GetTpPrice(bool isBuy, double entryPrice)
{
   if(TakeProfitPips <= 0)
      return 0;

   return (isBuy ? (entryPrice + TakeProfitPips * _Point) : (entryPrice - TakeProfitPips * _Point));
}

bool DeleteFirstPendingIfOutsideGrid(double gridStep)
{
   ulong firstTicket = 0;
   datetime firstTime = 0;
   double firstPrice = 0;

   for(int i = 0; i < OrdersTotal(); i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;

      if(!OrderSelect(ticket))
         continue;

      if(OrderGetString(ORDER_SYMBOL) != _Symbol)
         continue;

      int type = (int)OrderGetInteger(ORDER_TYPE);
      if(type != ORDER_TYPE_BUY_LIMIT && type != ORDER_TYPE_SELL_LIMIT && type != ORDER_TYPE_BUY_STOP && type != ORDER_TYPE_SELL_STOP)
         continue;

      datetime setupTime = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      double price = OrderGetDouble(ORDER_PRICE_OPEN);

      if(firstTicket == 0 || setupTime < firstTime)
      {
         firstTicket = ticket;
         firstTime = setupTime;
         firstPrice = price;
      }
   }

   if(firstTicket == 0)
      return false;

   double currentPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double distance = MathAbs(firstPrice - currentPrice) / _Point;

   if(distance >= gridStep)
   {
      trade.OrderDelete(firstTicket);
      return true;
   }
   return false;
}

bool CanOpenTrade()
{
   datetime now = TimeCurrent();

   if(now == LastTradeTime)
      return false;

   LastTradeTime = now;

   return true;
}

void GetPositionSummary(int &buyCount, int &sellCount, double &buyProfit, double &sellProfit, double &allProfit)
{
   buyCount = 0;
   sellCount = 0;
   buyProfit = 0.0;
   sellProfit = 0.0;
   allProfit = 0.0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double profit = PositionGetDouble(POSITION_PROFIT);
      allProfit += profit;

      if(type == POSITION_TYPE_BUY)
      {
         buyCount++;
         buyProfit += profit;
      }
      else if(type == POSITION_TYPE_SELL)
      {
         sellCount++;
         sellProfit += profit;
      }
   }
}

//--------------------------------------------------
bool HasPending()
{
   for(int i=0; i<OrdersTotal(); i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;

      if(OrderSelect(ticket))
      {
         if(OrderGetString(ORDER_SYMBOL)==_Symbol)
            return true;
      }
   }

   return false;
}

//--------------------------------------------------
void PlaceFirstOrders()
{
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   double buyLimit  = bid - FirstLimitDistance * _Point;
   double sellLimit = ask + FirstLimitDistance * _Point;

   double buyStop   = ask + FirstLimitDistance * _Point;
   double sellStop  = bid - FirstLimitDistance * _Point;

   MARKET_MODE mode = GetMarketMode();

   // =========================
   // SIDEWAY → LIMIT
   // =========================
   if(mode == MODE_SIDEWAY)
   {
      double slBuy = GetSlPrice(true, buyLimit);
      double tpBuy = GetTpPrice(true, buyLimit);
      trade.BuyLimit(MinLot, buyLimit, _Symbol, slBuy, tpBuy);

      double slSell = GetSlPrice(false, sellLimit);
      double tpSell = GetTpPrice(false, sellLimit);
      trade.SellLimit(MinLot, sellLimit, _Symbol, slSell, tpSell);
   }

   // =========================
   // TREND UP → BUY STOP
   // =========================
   else if(mode == MODE_TREND_UP)
   {
      double slBuy = GetSlPrice(true, buyStop);
      double tpBuy = GetTpPrice(true, buyStop);
      trade.BuyStop(MinLot, buyStop, _Symbol, slBuy, tpBuy);
   }

   // =========================
   // TREND DOWN → SELL STOP
   // =========================
   else if(mode == MODE_TREND_DOWN)
   {
      double slSell = GetSlPrice(false, sellStop);
      double tpSell = GetTpPrice(false, sellStop);
      trade.SellStop(MinLot, sellStop, _Symbol, slSell, tpSell);
   }
}

//--------------------------------------------------
void DeletePending(ENUM_ORDER_TYPE type)
{
   for(int i=OrdersTotal()-1; i>=0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;

      if(OrderSelect(ticket))
      {
         if(OrderGetString(ORDER_SYMBOL)==_Symbol &&
            OrderGetInteger(ORDER_TYPE)==type)
         {
            trade.OrderDelete(ticket);
         }
      }
   }
}

//--------------------------------------------------
int CountPositions(ENUM_POSITION_TYPE type)
{
   int count=0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
            count++;
      }
   }

   return count;
}

//--------------------------------------------------
double BasketProfitType(ENUM_POSITION_TYPE type)
{
   double profit=0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
         {
            profit+=PositionGetDouble(POSITION_PROFIT);
         }
      }
   }

   return profit;
}

//--------------------------------------------------
void ClosePositions(ENUM_POSITION_TYPE type)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
         {
            trade.PositionClose(ticket);
         }
      }
   }
}

//--------------------------------------------------
double GetLastPrice(ENUM_POSITION_TYPE type)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
         {
            return PositionGetDouble(POSITION_PRICE_OPEN);
         }
      }
   }

   return 0;
}

//--------------------------------------------------
double GetLastLot(ENUM_POSITION_TYPE type)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
         {
            return PositionGetDouble(POSITION_VOLUME);
         }
      }
   }

   return MinLot;
}

//--------------------------------------------------
double NextLotNormal(ENUM_POSITION_TYPE type)
{
   double lot=GetLastLot(type)+LotStep;

   if(lot<MinLot)
     lot=MinLot;
   
   if(lot>MaxLot)
      lot=MaxLot;
   
    return lot;
}
//--------------------------------------------------
double NextLotRecovery(ENUM_POSITION_TYPE type)
{
   //double lot = TotalLots(type);
   double lot=GetLastLot(type)+LotStep;
   
   if(lot>MaxLot)
      lot=MaxLot;
      
   return lot;
}
//--------------------------------------------------
double BasketProfitAll()
{
   double profit=0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol)
         {
            profit+=PositionGetDouble(POSITION_PROFIT);
         }
      }
   }

   return profit;
}
//--------------------------------------------------
void CloseAllPositions()
{
   ClosePositionsBySymbol(_Symbol);
}

//--------------------------------------------------
void ClosePositionsBySymbol(string symbol)
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==symbol)
         {
            trade.PositionClose(ticket);
         }
      }
   }
}
//--------------------------------------------------

double TotalLots(ENUM_POSITION_TYPE type)
{
   double lots = 0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket = PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
            PositionGetInteger(POSITION_TYPE)==type)
         {
            lots += PositionGetDouble(POSITION_VOLUME);
         }
      }
   }

   return lots;
}
//-------- Trailing Profit
void TrailingProfit(double profit)
{
   // ยังไม่ถึงจุดเริ่ม
   if(profit < StartTrailing)
      return;

   // เก็บกำไรสูงสุด
   if(profit > PeakProfit)
      PeakProfit = profit;

   // ถ้ากำไรย่อลง
   if(PeakProfit - profit >= TrailingStep)
   {
      CloseAllPositions();

      // reset
      PeakProfit = 0;
      RecoveryBuyTriggered = false;
      RecoverySellTriggered = false;

      Print("Trailing Profit Hit → Close All");
   }
}
//------- Lock Profit ---------//
void LockProfit(double profit)
{
   // ยังไม่เริ่มล็อก
   if(profit < LockStartProfit)
      return;

   // ตั้งกำไรขั้นต่ำที่ต้องรักษา
   double newLock = profit - LockStep;

   if(newLock > LockedProfit)
      LockedProfit = newLock;

   // ถ้ากำไรหลุดจุดล็อก → ปิดทั้งหมด
   if(profit <= LockedProfit)
   {
      CloseAllPositions();

      Print("Lock Profit Hit → Close All");

      // reset
      LockedProfit = 0;
      PeakProfit = 0;
      RecoveryBuyTriggered = false;
      RecoverySellTriggered = false;
   }
}
//------- write log ---------//
void WriteLog()
{
   datetime now = TimeCurrent();

   // log every 5 minute
   if(now - lastLogTime < 300)
      return;

   lastLogTime = now;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double profit  = BasketProfitAll();

   int buyCount  = CountPositions(POSITION_TYPE_BUY);
   int sellCount = CountPositions(POSITION_TYPE_SELL);

   double atr  = GetATR();
   double adx  = GetADX();
   double grid = AdaptiveGridStep();

   FileWrite(logFileHandle,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),balance,equity,profit,buyCount,sellCount,atr,adx,grid);
   FileFlush(logFileHandle);
}

//------------------Apply IND----------------------------
int OnInit()
{
   ATR_Handle = iATR(_Symbol,_Period,ATR_Period);
   ADX_Handle = iADX(_Symbol,_Period,ADX_Period);
   if(ATR_Handle==INVALID_HANDLE || ADX_Handle==INVALID_HANDLE)
   {
      Print("Indicator handle error");
      return(INIT_FAILED);
   }
   
   MA_Handle = iMA(_Symbol,_Period,50,0,MODE_EMA,PRICE_CLOSE);
   if(MA_Handle == INVALID_HANDLE)
   {
      Print("MA Handle error");
      return(INIT_FAILED);
   }

   string symbolFile = _Symbol;
   StringReplace(symbolFile, ":", "_"); // avoid invalid chars
   string filename = "EA_Log_" + symbolFile + "_" + TimeToString(TimeCurrent(),TIME_DATE) + ".csv";
   logFileHandle = FileOpen(filename, FILE_WRITE|FILE_CSV|FILE_SHARE_WRITE);

   string filenameEvent = "EA_Event_" + symbolFile + "_" + TimeToString(TimeCurrent(),TIME_DATE) + ".csv";
   logFileHandleEvent = FileOpen(filenameEvent, FILE_WRITE|FILE_CSV|FILE_SHARE_WRITE);

   if(logFileHandle == INVALID_HANDLE)
      Print("Error opening log file ", filename, ": ", GetLastError());
   if(logFileHandleEvent == INVALID_HANDLE)
      Print("Error opening log file ", filenameEvent, ": ", GetLastError());

   // ถ้า log file ไม่เปิดได้ ก็ไม่ต้องหยุด EA ทั้งหมด (fallback)
   if(logFileHandle != INVALID_HANDLE)
      FileWrite(logFileHandle,"Symbol","Time","Balance","Equity","Profit","BuyCount","SellCount","ATR","ADX","Grid");
   if(logFileHandleEvent != INVALID_HANDLE)
      FileWrite(logFileHandleEvent,"Symbol","Time","Event","lot","Profit");

   EventSetTimer(1); // set timer to call OnTimer every 1 second
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   if(logFileHandle != INVALID_HANDLE)
      FileClose(logFileHandle);
   if(logFileHandleEvent != INVALID_HANDLE)
      FileClose(logFileHandleEvent);
}
// --- side way check ----
bool IsSidewayMarket(string symbol, ENUM_TIMEFRAMES tf)
{
   // ===== CONFIG =====
   int adxPeriod = 14;
   int atrPeriod = 14;
   int rsiPeriod = 14;

   double adxThreshold = 20.0;
   double rsiLow = 45.0;
   double rsiHigh = 55.0;
   double rangeThreshold = 300; // XAU M5

   int rangeBars = 20;

   // ===== CREATE HANDLES =====
   int adxHandle = iADX(symbol, tf, adxPeriod);
   int atrHandle = iATR(symbol, tf, atrPeriod);
   int rsiHandle = iRSI(symbol, tf, rsiPeriod, PRICE_CLOSE);

   if(adxHandle == INVALID_HANDLE ||
      atrHandle == INVALID_HANDLE ||
      rsiHandle == INVALID_HANDLE)
      return false;

   // ===== COPY BUFFER =====
   double adx[], atr[], rsi[];

   CopyBuffer(adxHandle, 0, 0, 1, adx);
   CopyBuffer(atrHandle, 0, 0, 1, atr);
   CopyBuffer(rsiHandle, 0, 0, 1, rsi);

   double adxVal = adx[0];
   double atrVal = atr[0];
   double rsiVal = rsi[0];

   // ===== ATR MA =====
   double atrArray[];
   CopyBuffer(atrHandle, 0, 0, 50, atrArray);

   double atrMA = 0;
   for(int i=0;i<50;i++)
      atrMA += atrArray[i];
   atrMA /= 50;

   // ===== RANGE =====
   int highestIndex = iHighest(symbol, tf, MODE_HIGH, rangeBars, 0);
   int lowestIndex  = iLowest(symbol, tf, MODE_LOW, rangeBars, 0);

   double rangeHigh = iHigh(symbol, tf, highestIndex);
   double rangeLow  = iLow(symbol, tf, lowestIndex);

   double range = (rangeHigh - rangeLow) / _Point;

   // ===== CONDITIONS =====
   bool condADX   = (adxVal < adxThreshold);
   bool condATR   = (atrVal < atrMA);
   bool condRSI   = (rsiVal > rsiLow && rsiVal < rsiHigh);
   bool condRange = (range < rangeThreshold);

   // ===== RELEASE =====
   IndicatorRelease(adxHandle);
   IndicatorRelease(atrHandle);
   IndicatorRelease(rsiHandle);

   // ===== RESULT =====
   return (condADX && condATR && condRSI && condRange);
}
//--------------------------------------------------
void OnTick()
{
   WriteLog(); //--- log event //
   //MARKET_MODE mode = GetMarketMode();
   //Print("ATR=",GetATR()," ADX=",GetADX()," Mode="+MarketModeToString(mode)," Grid=",AdaptiveGridStep());
   if(!IsEquitySafe())
      return;

   if(!AllowTradingNow())
      return;
   
   if(!SpreadOK())
      return;
      
   double bid = SymbolInfoDouble(_Symbol,SYMBOL_BID);

   int buyCount, sellCount;
   double buyProfit, sellProfit, totalProfit;
   GetPositionSummary(buyCount, sellCount, buyProfit, sellProfit, totalProfit);

   double gridStep = AdaptiveGridStep();

   // ลบ pending order แรกหากอยู่ห่างเกิน grid step
   if(DeleteFirstPendingIfOutsideGrid(gridStep))
   {
      return;
   }

   //=== CLOSE BASKET ===
   LockProfit(totalProfit);
   TrailingProfit(totalProfit);
   
   if(totalProfit >= BasketTP)
   {
      CloseAllPositions();
      RecoveryBuyTriggered=false;
      RecoverySellTriggered=false;
      return;
   }

   //=== DELETE OPPOSITE PENDING ===
   if(buyCount>0)
      DeletePending(ORDER_TYPE_SELL_LIMIT);

   if(sellCount>0)
      DeletePending(ORDER_TYPE_BUY_LIMIT);
   //=== action on new candle
   if(!AllWaysTrade)
   {
      if(!IsNewCandle()) 
         return;
   }     
   //=== PLACE FIRST LIMIT ===
   if(buyCount==0 && sellCount==0 && !HasPending())
   {
         PlaceFirstOrders();
         return;
   }
   
   datetime now = TimeCurrent();
   
   //================ BUY LOGIC =================
   if(buyCount>0 && sellCount==0 && buyCount<MaxOrders)
   {
      double lastPrice = GetLastPrice(POSITION_TYPE_BUY);
   
      // ----- NORMAL GRID -----
      if(!RecoveryBuyTriggered && totalProfit > RecoveryLevel)
      {
         //if(bid >= lastPrice + GridStep*_Point)
         if(bid >= lastPrice + gridStep*_Point)
         {
            double lot = NextLotNormal(POSITION_TYPE_BUY);   
            //Alert("EA: BUY Normal Grid | Lot=",lot);     
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               trade.Buy(lot,_Symbol,0,sl,tp);
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"BUY Normal",lot,totalProfit);
            }
         }
      }
   
      // ----- RECOVERY TRIGGER -----
      else if(!RecoveryBuyTriggered && totalProfit <= RecoveryLevel )
      {
         double distance = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect < 0 )
         {
            double lot = NextLotNormal(POSITION_TYPE_BUY);  
            //Alert("EA: BUY Recovery Trigger | Lot=",lot," Profit=",totalProfit);
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               trade.Buy(lot,_Symbol,0,sl,tp);
               RecoveryBuyTriggered = true;
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"BUY Recovery Trigger",lot,totalProfit);
            }
         }         
   
      }
   
      // ----- RECOVERY GRID -----
      else if(RecoveryBuyTriggered)
      {
         double distance = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect < 0 )
         {
            double lot = NextLotRecovery(POSITION_TYPE_BUY);   
            //Alert("EA: BUY Recovery Grid | Lot=",lot);
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(true, bid);
               double tp = GetTpPrice(true, bid);
               trade.Buy(lot,_Symbol,0,sl,tp);
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"BUY Recovery Grid",lot,totalProfit);
            }               
         }
      }
   }
   //================ SELL LOGIC =================
   if(sellCount>0 && buyCount==0 && sellCount<MaxOrders)
   {
      double lastPrice = GetLastPrice(POSITION_TYPE_SELL);
   
      // ----- NORMAL GRID -----
      if(!RecoverySellTriggered && totalProfit > RecoveryLevel)
      {
         //if(bid <= lastPrice - GridStep*_Point)
         if(bid <= lastPrice - gridStep*_Point)
         {
            double lot = NextLotNormal(POSITION_TYPE_SELL);   
            //Alert("EA: SELL Normal Grid | Lot=",lot);  
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               trade.Sell(lot,_Symbol,0,sl,tp);
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"SELL Normal",lot,totalProfit);
            }
         }
      }
   
      // ----- RECOVERY TRIGGER -----
      else if(!RecoverySellTriggered && totalProfit <= RecoveryLevel)
      {
         double distance = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect > 0 )
         {
            double lot = NextLotNormal(POSITION_TYPE_SELL);   
            //Alert("EA: SELL Recovery Trigger | Lot=",lot," Profit=",totalProfit);   
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               trade.Sell(lot,_Symbol,0,sl,tp);
               RecoverySellTriggered = true;
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"SELL Recovery Trigger",lot,totalProfit);
            }   
         }
      }
   
      // ----- RECOVERY GRID -----
      else if(RecoverySellTriggered)
      {
         double distance = MathAbs(bid - lastPrice) / _Point;
         double priceDirect = (bid - lastPrice) / _Point;
         if(distance >= gridStep && priceDirect > 0 )
         {
            double lot = NextLotRecovery(POSITION_TYPE_SELL);   
            //Alert("EA: SELL Recovery Grid | Lot=",lot);   
            if(CanOpenTrade())
            {
               double sl = GetSlPrice(false, bid);
               double tp = GetTpPrice(false, bid);
               trade.Sell(lot,_Symbol,0,sl,tp);
               FileWrite(logFileHandleEvent,_Symbol,TimeToString(now,TIME_DATE|TIME_MINUTES),"SELL Recovery Grid",lot,totalProfit);
            }            
         }
      }
   }
   
}