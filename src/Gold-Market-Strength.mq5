//+------------------------------------------------------------------+
//|                                       Gold Market Strength.mq5   |
//|                                  Gold Market Strength Indicator   |
//|                                                                  |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026"
#property link      ""
#property version   "1.00"
#property description "Gold Market Strength Indicator - แสดงความแรงของตลาดทอง"

#property indicator_separate_window
#property indicator_buffers 4
#property indicator_plots   4

// Plot 1: Main Strength Index
#property indicator_label1  "Gold Strength"
#property indicator_type1   DRAW_LINE
#property indicator_color1  clrGold
#property indicator_width1  2

// Plot 2: Upper Band
#property indicator_label2  "Upper Band"
#property indicator_type2   DRAW_LINE
#property indicator_color2  clrGreenYellow
#property indicator_width2  1

// Plot 3: Lower Band
#property indicator_label3  "Lower Band"
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrRed
#property indicator_width3  1

// Plot 4: Signal Line
#property indicator_label4  "Signal"
#property indicator_type4   DRAW_LINE
#property indicator_color4  clrLimeGreen
#property indicator_width4  1

// Input Parameters
input int PERIOD_RSI = 14;           // RSI Period
input int PERIOD_ADX = 14;           // ADX Period
input int PERIOD_MA = 20;            // Moving Average Period
input int PERIOD_SIGNAL = 9;         // Signal Line Period
input double MOMENTUM_WEIGHT = 0.4;  // Weight for RSI/Momentum
input double TREND_WEIGHT = 0.6;     // Weight for ADX/Trend

// Indicator Buffers
double StrengthBuffer[];
double UpperBandBuffer[];
double LowerBandBuffer[];
double SignalBuffer[];

// Handles
int rsi_handle;
int adx_handle;
int ma_handle;

//+------------------------------------------------------------------+
//| Custom indicator initialization function                         |
//+------------------------------------------------------------------+
int OnInit()
{
    // Create RSI, ADX, and MA handles
    rsi_handle = iRSI(_Symbol, _Period, PERIOD_RSI, PRICE_CLOSE);
    adx_handle = iADX(_Symbol, _Period, PERIOD_ADX);
    ma_handle = iMA(_Symbol, _Period, PERIOD_MA, 0, MODE_SMA, PRICE_CLOSE);
    
    if(rsi_handle == INVALID_HANDLE || adx_handle == INVALID_HANDLE || ma_handle == INVALID_HANDLE)
    {
        Print("Error creating indicator handles");
        return INIT_FAILED;
    }
    
    // Set indicator buffers
    SetIndexBuffer(0, StrengthBuffer, INDICATOR_DATA);
    SetIndexBuffer(1, UpperBandBuffer, INDICATOR_DATA);
    SetIndexBuffer(2, LowerBandBuffer, INDICATOR_DATA);
    SetIndexBuffer(3, SignalBuffer, INDICATOR_DATA);
    
    // Set shift and line style
    PlotIndexSetInteger(0, PLOT_SHIFT, 0);
    PlotIndexSetInteger(1, PLOT_SHIFT, 0);
    PlotIndexSetInteger(1, PLOT_LINE_STYLE, STYLE_DASH);
    PlotIndexSetInteger(2, PLOT_SHIFT, 0);
    PlotIndexSetInteger(2, PLOT_LINE_STYLE, STYLE_DASH);
    PlotIndexSetInteger(3, PLOT_SHIFT, 0);
    
    // Set indicator name
    IndicatorSetString(INDICATOR_SHORTNAME, "Gold Strength [" + IntegerToString(PERIOD_RSI) + "," + IntegerToString(PERIOD_ADX) + "]");
    
    return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Custom indicator iteration function                              |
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
    if(rates_total < PERIOD_ADX + PERIOD_SIGNAL)
        return 0;
    
    // Copy data from indicator handles
    double rsi_values[1];
    double adx_values[1];
    double di_plus[1];
    double di_minus[1];
    double ma_value[1];
    
    int start_idx = prev_calculated - 1;
    if(start_idx < 0)
        start_idx = 0;
    
    // Calculate for new bars
    for(int i = start_idx; i < rates_total; i++)
    {
        // Copy RSI value
        if(CopyBuffer(rsi_handle, 0, i, 1, rsi_values) <= 0)
            continue;
        
        // Copy ADX values
        if(CopyBuffer(adx_handle, 0, i, 1, adx_values) <= 0)
            continue;
        
        // Copy DI+ and DI- values
        if(CopyBuffer(adx_handle, 1, i, 1, di_plus) <= 0)
            continue;
        if(CopyBuffer(adx_handle, 2, i, 1, di_minus) <= 0)
            continue;
        
        // Copy MA value
        if(CopyBuffer(ma_handle, 0, i, 1, ma_value) <= 0)
            continue;
        
        // Calculate momentum component (0-100 from RSI)
        double momentum_component = rsi_values[0];
        
        // Calculate trend component (ADX normalized to 0-100)
        double trend_component = (adx_values[0] / 100.0) * 100.0;
        if(trend_component > 100)
            trend_component = 100;
        
        // Calculate direction bias (DI+/DI- ratio)
        double direction_bias = 0;
        if(di_plus[0] > di_minus[0])
            direction_bias = (di_plus[0] / (di_plus[0] + di_minus[0])) * 100;
        else
            direction_bias = -(di_minus[0] / (di_plus[0] + di_minus[0])) * 100;
        
        // Calculate price position relative to MA
        double price_position = 0;
        if(close[i] > ma_value[0])
            price_position = 50 + ((close[i] - ma_value[0]) / close[i]) * 50;
        else
            price_position = 50 - ((ma_value[0] - close[i]) / close[i]) * 50;
        
        // Calculate final strength index
        double strength = (momentum_component * MOMENTUM_WEIGHT + trend_component * TREND_WEIGHT);
        
        // Apply direction bias
        strength = strength * (50 + direction_bias) / 100.0;
        
        // Store values
        StrengthBuffer[i] = strength;
        
        // Upper and lower bands
        UpperBandBuffer[i] = 70;
        LowerBandBuffer[i] = 30;
    }
    
    // Calculate Signal Line (EMA of Strength)
    for(int i = start_idx; i < rates_total; i++)
    {
        if(i == 0)
        {
            SignalBuffer[i] = StrengthBuffer[i];
        }
        else
        {
            double alpha = 2.0 / (PERIOD_SIGNAL + 1);
            SignalBuffer[i] = SignalBuffer[i-1] * (1 - alpha) + StrengthBuffer[i] * alpha;
        }
    }
    
    return rates_total;
}

//+------------------------------------------------------------------+
//| Timer function                                                   |
//+------------------------------------------------------------------+
void OnTimer()
{
}

//+------------------------------------------------------------------+
//| Deinitialization function                                       |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
    // Release handles
    if(rsi_handle != INVALID_HANDLE)
        IndicatorRelease(rsi_handle);
    if(adx_handle != INVALID_HANDLE)
        IndicatorRelease(adx_handle);
    if(ma_handle != INVALID_HANDLE)
        IndicatorRelease(ma_handle);
}
//+------------------------------------------------------------------+
