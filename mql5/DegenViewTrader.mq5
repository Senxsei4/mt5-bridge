//+------------------------------------------------------------------+
//| DegenViewTrader.mq5                                              |
//| Reports this terminal's account to Oasis and places the orders   |
//| Oasis queues for it. Keep it on one chart of the account.        |
//| GPL-3.0-only. https://github.com/degenview/mt5-bridge            |
//+------------------------------------------------------------------+
#property copyright "DegenView"
#property link      "https://github.com/degenview/mt5-bridge"
#property version   "1.30"
#property description "Reports the account and places the orders queued in Oasis. Lot sizes follow"
#property description "each symbol's step. Allow the Oasis address under Tools > Options > Expert"
#property description "Advisors > Allow WebRequest for listed URL, then attach the EA again."

#include <Trade/Trade.mqh>

input string InpTradeUrl   = "";     // Oasis address (blank: the DegenView bridge sets it up)
input string InpTradeKey   = "";     // Trade key ocx_... (blank: the DegenView bridge sets it up)
input int    InpPollMs     = 1000;   // Milliseconds between order checks
input int    InpReportSec  = 5;      // Seconds between account reports
input ulong  InpMagic      = 20260101; // Magic number on Oasis's orders

#define REQUEST_MS 15000
#define MAX_SYMBOLS 300
#define MAX_POSITIONS 500
#define EA_LEVEL 4            // what this build does: 2 = stop/target changes and partial closes, 3 = sends closed trades, 4 = reports pending orders
#define HISTORY_DAYS 30
#define MAX_TRADES 500

CTrade   trade;
string   g_url = "";
string   g_key = "";
datetime g_report_at = 0;
bool     g_refused   = false;   // the key was refused: nothing more to try until the EA is attached again
bool     g_told_allow = false;
int      g_sent_deals = -1;     // the history last sent: how many deals, the newest one, and whose
ulong    g_sent_last  = 0;
long     g_sent_login = 0;

//+------------------------------------------------------------------+
//| HTTP                                                             |
//+------------------------------------------------------------------+
bool Call(const string method, const string path, const string request, int &status, string &body)
  {
   char data[], result[];
   string result_headers;
   if(request != "")
     {
      int size = StringToCharArray(request, data, 0, WHOLE_ARRAY, CP_UTF8);
      if(size > 0)
         ArrayResize(data, size - 1);
     }
   string headers = "Authorization: Bearer " + g_key + "\r\nContent-Type: application/json\r\n";
   ResetLastError();
   status = WebRequest(method, g_url + path, headers, REQUEST_MS, data, result, result_headers);
   if(status == -1)
     {
      int error = GetLastError();
      if(error == 4014 && !g_told_allow)
        {
         g_told_allow = true;
         Print("DegenViewTrader: MetaTrader does not allow ", g_url, ". Add it under Tools > Options > ",
               "Expert Advisors > Allow WebRequest for listed URL, then attach the EA again.");
        }
      else if(error != 4014)
         Print("DegenViewTrader: ", g_url, " is not reachable (error ", error, ")");
      return false;
     }
   body = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   return true;
  }

//+------------------------------------------------------------------+
//| JSON text                                                        |
//+------------------------------------------------------------------+
string Quoted(const string text)
  {
   string out = text;
   StringReplace(out, "\\", "\\\\");
   StringReplace(out, "\"", "\\\"");
   return "\"" + out + "\"";
  }

string Num(const double v)
  {
   return DoubleToString(v, 8);
  }

string AccountReport()
  {
   string positions = "";
   int total = MathMin(PositionsTotal(), MAX_POSITIONS);
   for(int i = 0; i < total; i++)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      string side = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? "buy" : "sell";
      positions += (positions == "" ? "" : ",") + "{\"ticket\":" + IntegerToString((long)ticket) +
                   ",\"symbol\":" + Quoted(PositionGetString(POSITION_SYMBOL)) +
                   ",\"side\":\"" + side + "\"" +
                   ",\"volume\":" + Num(PositionGetDouble(POSITION_VOLUME)) +
                   ",\"priceOpen\":" + Num(PositionGetDouble(POSITION_PRICE_OPEN)) +
                   ",\"sl\":" + Num(PositionGetDouble(POSITION_SL)) +
                   ",\"tp\":" + Num(PositionGetDouble(POSITION_TP)) +
                   ",\"profit\":" + Num(PositionGetDouble(POSITION_PROFIT)) + "}";
     }

   string pending = "";
   int waiting = MathMin(OrdersTotal(), MAX_POSITIONS);
   for(int i = 0; i < waiting; i++)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      ENUM_ORDER_TYPE type = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      bool limit = (type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_SELL_LIMIT);
      bool stop = (type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_SELL_STOP ||
                   type == ORDER_TYPE_BUY_STOP_LIMIT || type == ORDER_TYPE_SELL_STOP_LIMIT);
      if(!limit && !stop)
         continue;
      bool buy = (type == ORDER_TYPE_BUY_LIMIT || type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_BUY_STOP_LIMIT);
      pending += (pending == "" ? "" : ",") + "{\"ticket\":" + IntegerToString((long)ticket) +
                 ",\"symbol\":" + Quoted(OrderGetString(ORDER_SYMBOL)) +
                 ",\"side\":\"" + (buy ? "buy" : "sell") + "\"" +
                 ",\"type\":\"" + (limit ? "limit" : "stop") + "\"" +
                 ",\"volume\":" + Num(OrderGetDouble(ORDER_VOLUME_CURRENT)) +
                 ",\"price\":" + Num(OrderGetDouble(ORDER_PRICE_OPEN)) + "}";
     }

   string symbols = "";
   int count = MathMin(SymbolsTotal(true), MAX_SYMBOLS);
   for(int i = 0; i < count; i++)
     {
      string name = SymbolName(i, true);
      symbols += (symbols == "" ? "" : ",") + "{\"code\":" + Quoted(name) +
                 ",\"description\":" + Quoted(SymbolInfoString(name, SYMBOL_DESCRIPTION)) +
                 ",\"digits\":" + IntegerToString((int)SymbolInfoInteger(name, SYMBOL_DIGITS)) +
                 ",\"volumeMin\":" + Num(SymbolInfoDouble(name, SYMBOL_VOLUME_MIN)) +
                 ",\"volumeStep\":" + Num(SymbolInfoDouble(name, SYMBOL_VOLUME_STEP)) +
                 ",\"volumeMax\":" + Num(SymbolInfoDouble(name, SYMBOL_VOLUME_MAX)) +
                 ",\"contractSize\":" + Num(SymbolInfoDouble(name, SYMBOL_TRADE_CONTRACT_SIZE)) +
                 ",\"profitCurrency\":" + Quoted(SymbolInfoString(name, SYMBOL_CURRENCY_PROFIT)) + "}";
     }

   return "{\"ea\":" + IntegerToString(EA_LEVEL) +
          ",\"login\":" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) +
          ",\"name\":" + Quoted(AccountInfoString(ACCOUNT_NAME)) +
          ",\"server\":" + Quoted(AccountInfoString(ACCOUNT_SERVER)) +
          ",\"currency\":" + Quoted(AccountInfoString(ACCOUNT_CURRENCY)) +
          ",\"balance\":" + Num(AccountInfoDouble(ACCOUNT_BALANCE)) +
          ",\"equity\":" + Num(AccountInfoDouble(ACCOUNT_EQUITY)) +
          ",\"marginFree\":" + Num(AccountInfoDouble(ACCOUNT_MARGIN_FREE)) +
          ",\"openPnl\":" + Num(AccountInfoDouble(ACCOUNT_PROFIT)) +
          ",\"positions\":[" + positions + "],\"pending\":[" + pending + "],\"symbols\":[" + symbols + "]}";
  }

void Report()
  {
   int status;
   string body;
   if(!Call("POST", "/api/mt5/trade/v1/account", AccountReport(), status, body))
      return;
   if(status == 401)
     {
      g_refused = true;
      Alert("DegenViewTrader: Oasis refused the trade key. Check it in the EA's inputs.");
     }
   else if(status != 200)
      Print("DegenViewTrader: the account report was refused (", status, "): ", body);
  }

//+------------------------------------------------------------------+
//| Closed trades                                                    |
//+------------------------------------------------------------------+
// One position's closed part as JSON, all its deals added up. Empty when nothing of it is closed.
// `ahead` is how many seconds the broker's clock is ahead of UTC.
string ClosedTrade(const long id, const long ahead)
  {
   if(!HistorySelectByPosition(id))
      return "";
   double in_lots = 0, in_value = 0, out_lots = 0, out_value = 0, pnl = 0;
   string side = "", symbol = "";
   long closed = 0;
   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      long type = HistoryDealGetInteger(deal, DEAL_TYPE);
      pnl += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) +
             HistoryDealGetDouble(deal, DEAL_COMMISSION) + HistoryDealGetDouble(deal, DEAL_FEE);
      if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL)
         continue;
      double lots = HistoryDealGetDouble(deal, DEAL_VOLUME);
      double value = lots * HistoryDealGetDouble(deal, DEAL_PRICE);
      symbol = HistoryDealGetString(deal, DEAL_SYMBOL);
      if(HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
        {
         if(side == "")
            side = (type == DEAL_TYPE_BUY) ? "buy" : "sell";
         in_lots += lots;
         in_value += value;
        }
      else
        {
         out_lots += lots;
         out_value += value;
         closed = (long)MathMax(closed, HistoryDealGetInteger(deal, DEAL_TIME));
        }
     }
   if(side == "" || in_lots <= 0 || out_lots <= 0)
      return "";
   return "{\"id\":" + IntegerToString(id) + ",\"symbol\":" + Quoted(symbol) + ",\"side\":\"" + side + "\"" +
          ",\"volume\":" + Num(out_lots) + ",\"entry\":" + Num(in_value / in_lots) + ",\"exit\":" + Num(out_value / out_lots) +
          ",\"pnl\":" + Num(pnl) + ",\"time\":" + IntegerToString(closed - ahead) + "}";
  }

// Sends the last days' closed trades, newest first, whenever the account's history has changed.
void SendHistory()
  {
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login == 0 || !HistorySelect(TimeCurrent() - HISTORY_DAYS * 86400, TimeCurrent() + 86400))
      return;
   int deals = HistoryDealsTotal();
   ulong last = (deals > 0) ? HistoryDealGetTicket(deals - 1) : 0;
   if(deals == g_sent_deals && last == g_sent_last && login == g_sent_login)
      return;
   long ids[];
   int count = 0;
   for(int i = deals - 1; i >= 0 && count < MAX_TRADES; i--)
     {
      ulong deal = HistoryDealGetTicket(i);
      long id = HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      if(deal == 0 || id == 0 || HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
         continue;
      bool had = false;
      for(int j = 0; j < count && !had; j++)
         had = (ids[j] == id);
      if(had)
         continue;
      ArrayResize(ids, count + 1, 100);
      ids[count++] = id;
     }
   // Brokers keep whole quarter hours from UTC; the two clocks may be read a moment apart.
   long ahead = (long)MathRound((double)(TimeTradeServer() - TimeGMT()) / 900.0) * 900;
   string trades = "";
   for(int i = 0; i < count; i++)
     {
      string one = ClosedTrade(ids[i], ahead);
      if(one != "")
         trades += (trades == "" ? "" : ",") + one;
     }
   int status;
   string body;
   if(!Call("POST", "/api/mt5/trade/v1/history", "{\"login\":" + IntegerToString(login) +
            ",\"currency\":" + Quoted(AccountInfoString(ACCOUNT_CURRENCY)) + ",\"trades\":[" + trades + "]}", status, body))
      return;
   if(status != 200)
     {
      Print("DegenViewTrader: the closed trades were refused (", status, "): ", body);
      return;
     }
   g_sent_deals = deals;
   g_sent_last = last;
   g_sent_login = login;
  }

//+------------------------------------------------------------------+
//| Orders                                                           |
//+------------------------------------------------------------------+
// Sends the result of one order back to Oasis.
void Answer(const string id, const bool ok, const uint retcode, const ulong ticket, const double price, const string comment)
  {
   string text = "{\"ok\":" + (ok ? "true" : "false") +
                 ",\"retcode\":" + IntegerToString((long)retcode) +
                 ",\"ticket\":" + IntegerToString((long)ticket) +
                 ",\"price\":" + Num(price) +
                 ",\"comment\":" + Quoted(comment) + "}";
   int status;
   string body;
   Call("POST", "/api/mt5/trade/v1/orders/" + id, text, status, body);
  }

// Whether the selected position is on this symbol and, when a side is given ("buy" or "sell"), on that side.
bool Matches(const string symbol, const string side)
  {
   if(PositionGetString(POSITION_SYMBOL) != symbol)
      return false;
   if(side == "")
      return true;
   bool buy = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
   return buy == (side == "buy");
  }

// Closes this symbol's positions (one side when given), all of them or the volume asked for.
// True when something matched and every close went through.
bool CloseSymbol(const string symbol, const string side, const double volume, uint &retcode, string &comment, double &price)
  {
   bool all = true, found = false;
   double left = volume;
   bool hedging = (AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket) || !Matches(symbol, side))
         continue;
      found = true;
      double size = PositionGetDouble(POSITION_VOLUME);
      bool done;
      if(volume <= 0 || left >= size - 0.0000001)
        {
         done = trade.PositionClose(ticket);
         if(volume > 0)
            left -= size;
        }
      else
        {
         // A netting account has one position a symbol: part of it is closed by trading against it.
         if(hedging)
            done = trade.PositionClosePartial(ticket, left);
         else if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
            done = trade.Sell(left, symbol);
         else
            done = trade.Buy(left, symbol);
         left = 0;
        }
      retcode = trade.ResultRetcode();
      comment = trade.ResultComment();
      price = trade.ResultPrice();
      if(!done || (retcode != TRADE_RETCODE_DONE && retcode != TRADE_RETCODE_DONE_PARTIAL && retcode != TRADE_RETCODE_PLACED))
         all = false;
      if(volume > 0 && left <= 0.0000001)
         break;
     }
   if(!found)
      comment = "No open position in " + symbol + ".";
   return all && found;
  }

// Sets the stop and target on this symbol's positions on one side. Blank leaves it, 0 removes it.
bool ModifySymbol(const string symbol, const string side, const string sl_text, const string tp_text, uint &retcode, string &comment)
  {
   bool all = true, found = false;
   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket) || !Matches(symbol, side))
         continue;
      found = true;
      double sl = StringLen(sl_text) > 0 ? NormalizeDouble(StringToDouble(sl_text), digits) : PositionGetDouble(POSITION_SL);
      double tp = StringLen(tp_text) > 0 ? NormalizeDouble(StringToDouble(tp_text), digits) : PositionGetDouble(POSITION_TP);
      bool done = trade.PositionModify(ticket, sl, tp);
      retcode = trade.ResultRetcode();
      comment = trade.ResultComment();
      if(retcode == TRADE_RETCODE_NO_CHANGES)
         continue;
      if(!done || retcode != TRADE_RETCODE_DONE)
         all = false;
     }
   if(!found)
      comment = "No open position in " + symbol + ".";
   return all && found;
  }

// Places one line of Oasis's queue: id|action|symbol|volume|type|price|sl|tp, then |side for one side's positions.
void Execute(const string line)
  {
   string f[];
   int fields = StringSplit(line, '|', f);
   if(fields != 8 && fields != 9)
      return;
   string id = f[0], action = f[1], symbol = f[2], type = f[4];
   string side = (fields == 9) ? f[8] : "";
   double volume = StringToDouble(f[3]), price = StringToDouble(f[5]), sl = StringToDouble(f[6]), tp = StringToDouble(f[7]);
   string comment = "dv:" + id;
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(20);
   if(!SymbolSelect(symbol, true))
     {
      Answer(id, false, 0, 0, 0, "The symbol is not on this terminal.");
      return;
     }

   bool ok = false;
   uint retcode = 0;
   string note = "";
   double done_price = 0;
   ulong ticket = 0;
   if(action == "close")
     {
      ok = CloseSymbol(symbol, side, volume, retcode, note, done_price);
     }
   else if(action == "modify")
     {
      ok = ModifySymbol(symbol, side, f[6], f[7], retcode, note);
     }
   else if(action == "buy" || action == "sell")
     {
      bool buy = (action == "buy");
      if(type == "market")
        {
         ok = buy ? trade.Buy(volume, symbol, 0, sl, tp, comment) : trade.Sell(volume, symbol, 0, sl, tp, comment);
        }
      else if(type == "limit")
        {
         ok = buy ? trade.BuyLimit(volume, price, symbol, sl, tp, ORDER_TIME_GTC, 0, comment)
                  : trade.SellLimit(volume, price, symbol, sl, tp, ORDER_TIME_GTC, 0, comment);
        }
      else // stop
        {
         ok = buy ? trade.BuyStop(volume, price, symbol, sl, tp, ORDER_TIME_GTC, 0, comment)
                  : trade.SellStop(volume, price, symbol, sl, tp, ORDER_TIME_GTC, 0, comment);
        }
      retcode = trade.ResultRetcode();
      note = trade.ResultComment();
      done_price = trade.ResultPrice();
      ticket = trade.ResultOrder();
      ok = ok && (retcode == TRADE_RETCODE_DONE || retcode == TRADE_RETCODE_PLACED);
     }
   else
      note = "This trader does not know that order. Update it.";
   Answer(id, ok, retcode, ticket, done_price, note);
  }

void Poll()
  {
   int status;
   string body;
   if(!Call("GET", "/api/mt5/trade/v1/orders", "", status, body))
      return;
   if(status == 401)
     {
      g_refused = true;
      Alert("DegenViewTrader: Oasis refused the trade key. Check it in the EA's inputs.");
      return;
     }
   if(status != 200)
      return;
   string lines[];
   int count = StringSplit(body, '\n', lines);
   for(int i = 0; i < count; i++)
     {
      if(StringLen(lines[i]) > 0)
         Execute(lines[i]);
     }
  }

//+------------------------------------------------------------------+
//| Events                                                           |
//+------------------------------------------------------------------+
// The address and key come from the inputs, or else from the file the DegenView bridge writes:
// MQL5\Files\DegenView\trader.txt, the address on the first line and the key on the second.
bool LoadConfig()
  {
   g_url = InpTradeUrl;
   g_key = InpTradeKey;
   if(g_url != "" && g_key != "")
      return true;
   int handle = FileOpen("DegenView\\trader.txt", FILE_READ | FILE_TXT | FILE_ANSI);
   if(handle == INVALID_HANDLE)
      return false;
   string url = FileIsEnding(handle) ? "" : FileReadString(handle);
   string key = FileIsEnding(handle) ? "" : FileReadString(handle);
   FileClose(handle);
   StringTrimLeft(url);
   StringTrimRight(url);
   StringTrimLeft(key);
   StringTrimRight(key);
   if(g_url == "")
      g_url = url;
   if(g_key == "")
      g_key = key;
   return true;
  }

int OnInit()
  {
   if(!LoadConfig() || g_url == "" || StringFind(g_key, "ocx_") != 0)
     {
      Alert("DegenViewTrader: no Oasis address and trade key. Use the DegenView bridge's Install trader button.");
      return INIT_PARAMETERS_INCORRECT;
     }
   EventSetMillisecondTimer(MathMax(InpPollMs, 250));
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   Comment("");
  }

void OnTimer()
  {
   if(g_refused)
      return;
   Poll();
   if(TimeCurrent() >= g_report_at)
     {
      Report();
      SendHistory();
      g_report_at = TimeCurrent() + InpReportSec;
     }
   Comment("DegenViewTrader\nReporting to " + g_url);
  }
//+------------------------------------------------------------------+
