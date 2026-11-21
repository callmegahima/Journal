//+------------------------------------------------------------------+
//| JournalSync.mq5                                                  |
//| Sends your CLOSED MT5 trades to My Trading Journal.              |
//|                                                                  |
//| READ-ONLY: this EA never opens, modifies or closes any trade.    |
//| It only reads your account history and posts closed positions    |
//| to your journal's mt5-sync function.                             |
//|                                                                  |
//| Setup:                                                           |
//|  1. Tools > Options > Expert Advisors: tick "Allow WebRequest    |
//|     for listed URL" and add:                                     |
//|       https://lhvlgwakyyguuhygmnzq.supabase.co                   |
//|  2. Attach this EA to ANY one chart (one chart is enough).       |
//|  3. Paste your sync key into the SyncKey input.                  |
//+------------------------------------------------------------------+
#property copyright   "My Trading Journal"
#property version     "1.10"
#property description "Read-only: sends closed trades to My Trading Journal. Never places, changes or closes trades."

input string SyncKey      = "";   // Sync key (from MT5-Sync-Key.txt)
input string SyncUrl      = "https://lhvlgwakyyguuhygmnzq.supabase.co/functions/v1/mt5-sync"; // Journal sync address
input int    BackfillDays = 30;   // First run: also send trades closed in the last N days
input int    CheckMinutes = 5;    // Re-check history every N minutes
input bool   SyncDemo     = false; // Also sync DEMO / contest accounts (off = real accounts only)

#define BATCH_SIZE 50

bool     g_pending   = true;   // a sync is due
datetime g_lastCheck = 0;      // local time of the last attempt
string   g_status    = "starting...";

//--- name of the terminal global variable that remembers the last good sync per account
string LastSyncName()
  {
   return "JournalSync_Last_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
  }

//--- broker server time minus UTC, rounded to 15 minutes
long ServerOffsetSeconds()
  {
   long diff = (long)(TimeTradeServer() - TimeGMT());
   return (long)MathRound(diff / 900.0) * 900;
  }

string ToUtcIso(datetime serverTime, long offset)
  {
   MqlDateTime s;
   TimeToStruct((datetime)((long)serverTime - offset), s);
   return StringFormat("%04d-%02d-%02dT%02d:%02d:%02d.000Z", s.year, s.mon, s.day, s.hour, s.min, s.sec);
  }

bool IsDemoAccount()
  {
   long mode = AccountInfoInteger(ACCOUNT_TRADE_MODE);
   return mode == ACCOUNT_TRADE_MODE_DEMO || mode == ACCOUNT_TRADE_MODE_CONTEST;
  }

string JsonEscape(string value)
  {
   StringReplace(value, "\\", "\\\\");
   StringReplace(value, "\"", "\\\"");
   return value;
  }

void ShowStatus()
  {
   Comment("Journal Sync (read-only)\n", g_status);
  }

//+------------------------------------------------------------------+
int OnInit()
  {
   if(MQLInfoInteger(MQL_TESTER))
      return INIT_SUCCEEDED;              // nothing to do in the strategy tester
   if(StringLen(SyncKey) < 32)
     {
      Alert("Journal Sync: paste your sync key into the EA's SyncKey input.");
      return INIT_PARAMETERS_INCORRECT;
     }
   EventSetTimer(20);
   g_pending = true;
   g_status  = "waiting for first sync...";
   ShowStatus();
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   EventKillTimer();
   Comment("");
  }

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
  {
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
      g_pending = true;                   // something closed or opened: sync on next timer tick
  }

void OnTimer()
  {
   if(MQLInfoInteger(MQL_TESTER))
      return;
   if(g_pending || TimeLocal() - g_lastCheck >= CheckMinutes * 60)
      Sync();
  }

//+------------------------------------------------------------------+
//| Build the JSON for one fully closed position, or "" to skip it.  |
//+------------------------------------------------------------------+
string PositionJson(ulong positionId, long offset, long login)
  {
   if(PositionSelectByTicket(positionId))
      return "";                          // still (partly) open: wait until fully closed
   if(!HistorySelectByPosition(positionId))
      return "";

   double inVol = 0, inPV = 0, outVol = 0, outPV = 0;
   double profit = 0, commission = 0, swap = 0;
   double inSL = 0, inTP = 0, outSL = 0, outTP = 0;
   datetime openTime = 0, closeTime = 0;
   string symbol = "", direction = "";

   int deals = HistoryDealsTotal();
   for(int i = 0; i < deals; i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;
      long type  = HistoryDealGetInteger(ticket, DEAL_TYPE);
      if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL)
         continue;
      long   entry = HistoryDealGetInteger(ticket, DEAL_ENTRY);
      double vol   = HistoryDealGetDouble(ticket, DEAL_VOLUME);
      double price = HistoryDealGetDouble(ticket, DEAL_PRICE);
      datetime t   = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);

      profit     += HistoryDealGetDouble(ticket, DEAL_PROFIT);
      commission += HistoryDealGetDouble(ticket, DEAL_COMMISSION) + HistoryDealGetDouble(ticket, DEAL_FEE);
      swap       += HistoryDealGetDouble(ticket, DEAL_SWAP);

      if(entry == DEAL_ENTRY_IN)
        {
         inVol += vol;
         inPV  += price * vol;
         if(openTime == 0 || t < openTime)
            openTime = t;
         if(direction == "")
            direction = (type == DEAL_TYPE_BUY) ? "BUY" : "SELL";
         if(symbol == "")
            symbol = HistoryDealGetString(ticket, DEAL_SYMBOL);
         if(inSL == 0) inSL = HistoryDealGetDouble(ticket, DEAL_SL);
         if(inTP == 0) inTP = HistoryDealGetDouble(ticket, DEAL_TP);
        }
      else if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
        {
         outVol += vol;
         outPV  += price * vol;
         if(t > closeTime)
            closeTime = t;
         double sl = HistoryDealGetDouble(ticket, DEAL_SL);
         double tp = HistoryDealGetDouble(ticket, DEAL_TP);
         if(sl != 0) outSL = sl;
         if(tp != 0) outTP = tp;
        }
     }

   if(inVol <= 0 || outVol <= 0 || direction == "")
      return "";                          // reversal or incomplete history: skip

   int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
   if(digits <= 0)
      digits = 5;
   double sl = (inSL != 0) ? inSL : outSL;   // the stop you entered with, if set at entry
   double tp = (inTP != 0) ? inTP : outTP;

   string json = "{";
   json += "\"account\":" + IntegerToString(login);
   json += ",\"position\":" + IntegerToString((long)positionId);
   json += ",\"symbol\":\"" + JsonEscape(symbol) + "\"";
   json += ",\"type\":\"" + direction + "\"";
   json += ",\"volume\":" + DoubleToString(inVol, 2);
   json += ",\"openTime\":\"" + ToUtcIso(openTime, offset) + "\"";
   json += ",\"closeTime\":\"" + ToUtcIso(closeTime, offset) + "\"";
   json += ",\"openPrice\":" + DoubleToString(inPV / inVol, digits);
   json += ",\"closePrice\":" + DoubleToString(outPV / outVol, digits);
   json += ",\"sl\":" + (sl != 0 ? DoubleToString(sl, digits) : "null");
   json += ",\"tp\":" + (tp != 0 ? DoubleToString(tp, digits) : "null");
   json += ",\"profit\":" + DoubleToString(profit, 2);
   json += ",\"commission\":" + DoubleToString(commission, 2);
   json += ",\"swap\":" + DoubleToString(swap, 2);
   json += ",\"demo\":" + (IsDemoAccount() ? "true" : "false");
   json += "}";
   return json;
  }

//+------------------------------------------------------------------+
bool Post(string trades, int count, int &added)
  {
   string body = "{\"trades\":[" + trades + "]}";
   char data[];
   int len = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   if(len > 0)
      ArrayResize(data, len - 1);         // drop the trailing zero byte

   string headers = "Content-Type: application/json\r\nx-sync-key: " + SyncKey + "\r\n";
   char   result[];
   string resultHeaders;
   ResetLastError();
   int code = WebRequest("POST", SyncUrl, headers, 15000, data, result, resultHeaders);
   if(code == -1)
     {
      int err = GetLastError();
      if(err == 4014)
         g_status = "BLOCKED: add https://lhvlgwakyyguuhygmnzq.supabase.co in Tools > Options > Expert Advisors > Allow WebRequest";
      else
         g_status = "network error " + IntegerToString(err) + " - will retry";
      Print("Journal Sync: ", g_status);
      return false;
     }
   string reply = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   if(code != 200)
     {
      g_status = "server said " + IntegerToString(code) + ": " + reply;
      Print("Journal Sync: ", g_status);
      return false;
     }
   int p = StringFind(reply, "\"added\":");
   if(p >= 0)
      added += (int)StringToInteger(StringSubstr(reply, p + 8, 6));
   return true;
  }

//+------------------------------------------------------------------+
void Sync()
  {
   g_lastCheck = TimeLocal();
   if(IsDemoAccount() && !SyncDemo)
     {
      g_pending = false;
      g_status  = "PAUSED: this is a demo account - only real accounts sync.\n" +
                  "Log in to your live account (File > Login to Trade Account) to start syncing.";
      ShowStatus();
      return;
     }
   long     login     = AccountInfoInteger(ACCOUNT_LOGIN);
   long     offset    = ServerOffsetSeconds();
   datetime startedAt = TimeCurrent();

   datetime last = GlobalVariableCheck(LastSyncName())
                   ? (datetime)GlobalVariableGet(LastSyncName())
                   : (datetime)(startedAt - BackfillDays * 86400);
   datetime from = (datetime)(last - 86400);   // 1 day overlap; the journal ignores duplicates

   if(!HistorySelect(from, startedAt + 86400))
     {
      g_status = "could not read history - will retry";
      ShowStatus();
      return;
     }

   //--- collect positions that had a closing deal in the window
   ulong ids[];
   int   n = 0;
   int   total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;
      long entry = HistoryDealGetInteger(ticket, DEAL_ENTRY);
      long type  = HistoryDealGetInteger(ticket, DEAL_TYPE);
      if((entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) || (type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL))
         continue;
      ulong pos = (ulong)HistoryDealGetInteger(ticket, DEAL_POSITION_ID);
      bool known = false;
      for(int k = 0; k < n; k++)
         if(ids[k] == pos) { known = true; break; }
      if(!known)
        {
         ArrayResize(ids, n + 1);
         ids[n++] = pos;
        }
     }

   //--- send in batches
   int    added = 0, sent = 0, inBatch = 0;
   string batch = "";
   bool   ok = true;
   for(int i = 0; i < n && ok; i++)
     {
      string one = PositionJson(ids[i], offset, login);
      if(one == "")
         continue;
      batch += (inBatch > 0 ? "," : "") + one;
      inBatch++;
      sent++;
      if(inBatch >= BATCH_SIZE)
        {
         ok = Post(batch, inBatch, added);
         batch = "";
         inBatch = 0;
        }
     }
   if(ok && inBatch > 0)
      ok = Post(batch, inBatch, added);

   if(ok)
     {
      GlobalVariableSet(LastSyncName(), (double)startedAt);
      g_pending = false;
      g_status  = "last sync " + TimeToString(TimeLocal(), TIME_DATE | TIME_MINUTES) +
                  " - checked " + IntegerToString(sent) + " closed trade(s), added " + IntegerToString(added) + " new";
      if(added > 0)
         Print("Journal Sync: added ", added, " trade(s) to your journal.");
     }
   ShowStatus();
  }
//+------------------------------------------------------------------+
