//+------------------------------------------------------------------+
//| Candle Countdown + Spread + Profit                               |
//+------------------------------------------------------------------+
#property indicator_chart_window
#property indicator_plots 0
#property strict

string textName="CandleTimerSpread";
string distText="OrderDistance";

// ===== MARKET MODE =====
enum MARKET_MODE
{
   MODE_SIDEWAY,
   MODE_TREND_UP,
   MODE_TREND_DOWN
};

int MA_Handle;
int ATR_Handle;
int ADX_Handle;
input int ATR_Period = 14;
input double ATR_Multiplier = 2.5;
input int ADX_Period = 14;
input string TargetSymbol = ""; // empty = current chart symbol

//--------------------------------------------------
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
   
   ObjectCreate(0,distText,OBJ_TEXT,0,0,0);
   ObjectSetInteger(0,distText,OBJPROP_COLOR,clrAqua);
   ObjectSetInteger(0,distText,OBJPROP_FONTSIZE,10);

   ObjectCreate(0,textName,OBJ_LABEL,0,0,0);
   ObjectSetInteger(0,textName,OBJPROP_CORNER,CORNER_RIGHT_UPPER);
   ObjectSetInteger(0,textName,OBJPROP_XDISTANCE,550);
   ObjectSetInteger(0,textName,OBJPROP_YDISTANCE,40);
   ObjectSetInteger(0,textName,OBJPROP_FONTSIZE,12);
   ObjectSetInteger(0,textName,OBJPROP_COLOR,clrYellow);

   EventSetTimer(1);

   return(INIT_SUCCEEDED);
}

//--------------------------------------------------
void OnDeinit(const int reason)
{
   EventKillTimer();
   ObjectDelete(0,textName);
}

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
//--------------------------------------------------
bool ArrayContainsSymbol(const string &symbols[], string sym)
{
   for(int i=0;i<ArraySize(symbols);i++)
      if(symbols[i] == sym)
         return true;
   return false;
}

double GetProfitBySymbol(string symbol)
{
   double profit = 0;
   int total = PositionsTotal();

   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) != symbol)
            continue;

         profit += PositionGetDouble(POSITION_PROFIT);
      }
   }

   return profit;
}

void GetActiveSymbolsInfo(double &totalProfit, int &activeSymbolCount)
{
   totalProfit = 0;
   activeSymbolCount = 0;

   string symbols[];
   int total = PositionsTotal();

   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(PositionSelectByTicket(ticket))
      {
         string sym = PositionGetString(POSITION_SYMBOL);
         double profit = PositionGetDouble(POSITION_PROFIT);

         totalProfit += profit;

         if(!ArrayContainsSymbol(symbols, sym))
         {
            ArrayResize(symbols, ArraySize(symbols) + 1);
            symbols[ArraySize(symbols) - 1] = sym;
         }
      }
   }

   activeSymbolCount = ArraySize(symbols);
}

void GetAllSymbolsProfitText(string &outText, double &totalProfit, int &symbolCount)
{
   outText = "";
   totalProfit = 0;
   symbolCount = 0;

   string symbols[];
   double profits[];

   int total = PositionsTotal();

   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(PositionSelectByTicket(ticket))
      {
         string sym = PositionGetString(POSITION_SYMBOL);
         double profit = PositionGetDouble(POSITION_PROFIT);

         int idx = -1;
         for(int j = 0; j < ArraySize(symbols); j++)
         {
            if(symbols[j] == sym)
            {
               idx = j;
               break;
            }
         }

         if(idx < 0)
         {
            ArrayResize(symbols, ArraySize(symbols) + 1);
            ArrayResize(profits, ArraySize(profits) + 1);
            idx = ArraySize(symbols) - 1;
            symbols[idx] = sym;
            profits[idx] = profit;
         }
         else
         {
            profits[idx] += profit;
         }

         totalProfit += profit;
      }
   }

   symbolCount = ArraySize(symbols);
   for(int i = 0; i < symbolCount; i++)
   {
      if(outText != "")
         outText += "; ";
      outText += symbols[i] + ": " + StringFormat("%.2f", profits[i]);
   }
}


bool GetLastOrderPrice(double &lastPrice)
{
   datetime lastTime=0;
   lastPrice=0;

   int total=PositionsTotal();

   for(int i=0;i<total;i++)
   {
      ulong ticket=PositionGetTicket(i);

      if(ticket==0)
         continue;

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)!=_Symbol)
            continue;

         datetime opentime=(datetime)PositionGetInteger(POSITION_TIME);

         if(opentime>lastTime)
         {
            lastTime=opentime;
            lastPrice=PositionGetDouble(POSITION_PRICE_OPEN);
         }
      }
   }

   if(lastPrice==0)
      return(false);

   return(true);
}
// Function หา Last Order Price
double GetLastOrderPrice()
{
   double lastPrice = 0;
   datetime lastTime = 0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket = PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol)
         {
            datetime opentime = (datetime)PositionGetInteger(POSITION_TIME);

            if(opentime > lastTime)
            {
               lastTime = opentime;
               lastPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            }
         }
      }
   }

   return lastPrice;
}
// หา Distance จาก Bid → Last Order

double GetDistanceFromLast()
{
   double lastPrice = GetLastOrderPrice();

   if(lastPrice==0)
      return 0;

   double dist = MathAbs(SymbolInfoDouble(_Symbol,SYMBOL_BID) - lastPrice);

   return dist/_Point;
}
//หา Distance ระหว่าง Order ล่าสุด 2 ตัว

double GetLastTwoOrderDistance()
{
   double price1=0;
   double price2=0;

   datetime time1=0;
   datetime time2=0;

   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket=PositionGetTicket(i);

      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL)==_Symbol)
         {
            datetime opentime=(datetime)PositionGetInteger(POSITION_TIME);
            double price=PositionGetDouble(POSITION_PRICE_OPEN);

            if(opentime>time1)
            {
               time2=time1;
               price2=price1;

               time1=opentime;
               price1=price;
            }
            else if(opentime>time2)
            {
               time2=opentime;
               price2=price;
            }
         }
      }
   }

   if(price1==0 || price2==0)
      return 0;

   return MathAbs(price1-price2)/_Point;
}



// mode 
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
//--------------------------------------------------
void UpdateInfo()
{
   int period=PeriodSeconds(_Period);
   datetime openTime=iTime(_Symbol,_Period,0);

   int remain=period-(int)(TimeCurrent()-openTime);
   if(remain<0) remain=0;

   int spread=(int)SymbolInfoInteger(_Symbol,SYMBOL_SPREAD);

   string symbolToShow = (TargetSymbol == "" ? _Symbol : TargetSymbol);
   double totalProfit = GetProfitBySymbol(symbolToShow);

   double overallProfit;
   int activeSymbolCount;
   GetActiveSymbolsInfo(overallProfit, activeSymbolCount);

   string allProfitText;
   double allProfit;
   int allSymbolCount;
   GetAllSymbolsProfitText(allProfitText, allProfit, allSymbolCount);

   MARKET_MODE mode = GetMarketMode();
   string txt = "[" + MarketModeToString(mode) + "] Candle : " + IntegerToString(remain) + "s\n"
                + "Spread : " + IntegerToString(spread) + "\n"
                + "Profit (" + symbolToShow + ") : " + StringFormat("%.2f", totalProfit) + "\n"
                + "Active symbols: " + IntegerToString(activeSymbolCount) + " | Total: " + StringFormat("%.2f", overallProfit) + "\n"
                + "All: " + allProfitText + "\n";

   ObjectSetString(0,textName,OBJPROP_TEXT,txt);

   if(remain<=10)
      ObjectSetInteger(0,textName,OBJPROP_COLOR,clrRed);
   else
      ObjectSetInteger(0,textName,OBJPROP_COLOR,clrYellow);
      
      double lastPrice;
   //show distance on candle
   if(GetLastOrderPrice(lastPrice))
   {
      double price=SymbolInfoDouble(_Symbol,SYMBOL_BID);
   
      double distance=(price-lastPrice)/_Point;
   
      datetime time=iTime(_Symbol,_Period,0);
      double high=iHigh(_Symbol,_Period,0);
   
      string txt="Dist: "+DoubleToString(distance,0)+"/"+DoubleToString(AdaptiveGridStep(),0)+" pt";
   
      ObjectMove(0,distText,0,time,high+(_Point*80));
      ObjectSetString(0,distText,OBJPROP_TEXT,txt);
   }
}

//--------------------------------------------------
void OnTimer()
{
   UpdateInfo();
}

//--------------------------------------------------
int OnCalculate(
const int rates_total,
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
   return(rates_total);
}
