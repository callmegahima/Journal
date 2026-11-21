# MT5 → Journal automatic sync

`JournalSync.mq5` is a **read-only** Expert Advisor. It never opens, changes or closes trades.
When a position fully closes, it sends the trade to the `mt5-sync` Supabase Edge Function,
which adds it to your journal. Open or refresh the journal app to see it.

## Install (about 5 minutes)

1. **Copy the EA into MT5**
   MT5 → **File → Open Data Folder** → open `MQL5\Experts` → copy `JournalSync.mq5` there.
2. **Compile it**
   In MT5, open the **Navigator** (Ctrl+N) → right-click **Expert Advisors** → **Refresh**.
   Right-click **JournalSync** → **Modify** (opens MetaEditor) → press **F7 / Compile**.
   It should finish with `0 errors`. Close MetaEditor.
3. **Allow the journal address**
   MT5 → **Tools → Options → Expert Advisors** → tick **Allow WebRequest for listed URL** →
   add `https://lhvlgwakyyguuhygmnzq.supabase.co` → **OK**.
4. **Algo Trading is NOT needed.** The EA only reads history and sends it over the web, which
   MT5 allows with Algo Trading off. Leave it off if other trading bots are attached to charts,
   so they cannot place trades.
5. **Attach it to one chart**
   Drag **JournalSync** from the Navigator onto any one chart. In the **Inputs** tab, paste
   your sync key (from `MT5-Sync-Key.txt`) into **SyncKey**. Leave the other inputs as they
   are. On the **Common** tab, "Allow Algo Trading" can stay unticked. Click **OK**.
6. **Check it works**
   The top-left of the chart shows `Journal Sync (read-only)` and a status such as
   `last sync … – checked 3 closed trade(s), added 3 new`. The **Experts** tab at the bottom
   logs every sync.

On the first run it also sends trades closed in the last 30 days (`BackfillDays`).

## Good to know

- MT5 must be **running** for trades to sync. Anything that closed while MT5 was off syncs
  next time it starts.
- Only **fully closed** positions are sent. Partial closes wait until the rest closes.
- Each trade is added **once**. If you edit or delete it in the app, the EA won't overwrite it.
- Filled in automatically: pair, direction, lots, open/close time and price, SL/TP, profit,
  commission, swap, net P/L, risk and R (when you had a stop loss at entry), session (from the
  open hour). **You add:** setup, timeframe (set to M15 by default), reasons, mistakes, lessons
  and screenshots.
- If the chart says `BLOCKED`, step 3 is missing. If it says `server said 401`, the key is wrong.

## Revoke the key

If the key leaks, delete it in Supabase → SQL Editor:

```sql
delete from public.mt5_sync_keys where label = 'My MT5';
```

then ask for a new one (see `supabase/mt5-sync.sql`).
