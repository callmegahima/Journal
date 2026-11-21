// My Trading Journal — receives closed trades from the JournalSync Expert Advisor in MT5.
//
// Deploy with "Verify JWT" OFF: MT5 has no Supabase login, so this function checks its own
// private sync key instead (header `x-sync-key`, hashed and looked up in mt5_sync_keys).
//
// Read-only towards the broker: the EA only reports trades that already closed.
// A trade is added once. If it already exists in the journal (including one the trader
// edited or deleted in the app), it is left alone, so the EA can safely resend history.

import { createClient } from 'npm:@supabase/supabase-js@2.49.4'

const MAX_TRADES = 200

interface Mt5Trade {
  account: number
  position: number
  symbol: string
  type: 'BUY' | 'SELL'
  volume: number
  openTime: string
  closeTime: string
  openPrice: number
  closePrice: number
  sl: number | null
  tp: number | null
  profit: number
  commission: number
  swap: number
  /** Sent by JournalSync 1.1+: true for demo/contest accounts. */
  demo?: boolean
}

interface Instrument {
  id: string
  symbol: string
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value))
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('')
}

const round = (value: number, digits = 2) => Math.round(value * 10 ** digits) / 10 ** digits
const finite = (value: unknown): value is number => typeof value === 'number' && Number.isFinite(value)
const isIso = (value: unknown): value is string =>
  typeof value === 'string' && !Number.isNaN(Date.parse(value))

function valid(t: Partial<Mt5Trade>): t is Mt5Trade {
  return (
    finite(t.account) &&
    finite(t.position) &&
    typeof t.symbol === 'string' &&
    t.symbol.length > 0 &&
    t.symbol.length <= 40 &&
    (t.type === 'BUY' || t.type === 'SELL') &&
    finite(t.volume) &&
    t.volume > 0 &&
    isIso(t.openTime) &&
    isIso(t.closeTime) &&
    finite(t.openPrice) &&
    finite(t.closePrice) &&
    finite(t.profit) &&
    finite(t.commission) &&
    finite(t.swap)
  )
}

/** Broker names that differ from the journal's symbols. */
const ALIASES: [string, string][] = [
  ['GOLD', 'XAUUSD'],
  ['SILVER', 'XAGUSD'],
  ['XAU', 'XAUUSD'],
  ['XAG', 'XAGUSD'],
]

/** Broker symbols often carry suffixes (XAUUSDm, XAUUSD.pro) — match the journal's instrument. */
function instrumentFor(symbol: string, instruments: Instrument[]): string {
  let clean = symbol.toUpperCase().replace(/[^A-Z0-9]/g, '')
  for (const [alias, real] of ALIASES) {
    if (clean.startsWith(alias) && !clean.startsWith(real)) {
      clean = real + clean.slice(alias.length)
      break
    }
  }
  let best: Instrument | null = null
  let bestLen = 0
  for (const inst of instruments) {
    const s = String(inst.symbol ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '')
    if (s && clean.startsWith(s) && s.length > bestLen) {
      best = inst
      bestLen = s.length
    }
  }
  if (best) return best.id
  if (clean.startsWith('XAUUSD')) return 'xauusd'
  return `inst-${clean.toLowerCase()}`
}

/** Rough session from the UTC open hour (London 07–12, New York 12–21, otherwise Asian). */
function sessionFor(iso: string): 'Asian' | 'London' | 'New York' {
  const hour = new Date(iso).getUTCHours()
  if (hour >= 7 && hour < 12) return 'London'
  if (hour >= 12 && hour < 21) return 'New York'
  return 'Asian'
}

/** Money at risk from the stop, using the broker's own profit per price unit for this trade. */
function riskFor(t: Mt5Trade): number {
  if (t.sl === null || t.sl === 0) return 0
  const stopOnLossSide = t.type === 'BUY' ? t.sl < t.openPrice : t.sl > t.openPrice
  const move = t.closePrice - t.openPrice
  if (!stopOnLossSide || move === 0 || t.profit === 0) return 0
  const perPrice = Math.abs(t.profit / move)
  return round(Math.abs(t.openPrice - t.sl) * perPrice)
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'Use POST' }, 405)

  const key = req.headers.get('x-sync-key') ?? ''
  if (key.length < 32) return json({ error: 'Missing or invalid sync key' }, 401)

  const admin = createClient(
    Deno.env.get('SUPABASE_URL') as string,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') as string,
    { auth: { persistSession: false } },
  )

  const keyHash = await sha256Hex(key)
  const { data: keyRow, error: keyErr } = await admin
    .from('mt5_sync_keys')
    .select('user_id')
    .eq('key_hash', keyHash)
    .maybeSingle()
  if (keyErr) return json({ error: 'Lookup failed' }, 500)
  if (!keyRow) return json({ error: 'Missing or invalid sync key' }, 401)
  const userId = keyRow.user_id as string

  let body: { trades?: unknown }
  try {
    body = await req.json()
  } catch {
    return json({ error: 'Body must be JSON' }, 400)
  }
  const raw = Array.isArray(body.trades) ? body.trades : []
  if (raw.length > MAX_TRADES) return json({ error: `Send at most ${MAX_TRADES} trades per request` }, 413)
  const validTrades = raw.filter((t) => valid(t as Partial<Mt5Trade>)) as Mt5Trade[]
  const invalid = raw.length - validTrades.length
  // The journal only records real-money trades: demo/contest accounts are ignored.
  const trades = validTrades.filter((t) => t.demo !== true)
  const skippedDemo = validTrades.length - trades.length

  const touchKey = () =>
    admin.from('mt5_sync_keys').update({ last_used_at: new Date().toISOString() }).eq('key_hash', keyHash)

  if (trades.length === 0) {
    await touchKey()
    return json({ received: raw.length, added: 0, alreadyInJournal: 0, invalid, skippedDemo })
  }

  const idOf = (t: Mt5Trade) => `trade_mt5_${t.account}_${t.position}`
  const ids = [...new Set(trades.map(idOf))]

  const { data: existing, error: exErr } = await admin
    .from('journal_records')
    .select('id')
    .eq('user_id', userId)
    .eq('collection', 'trades')
    .in('id', ids)
  if (exErr) return json({ error: 'Lookup failed' }, 500)
  const have = new Set((existing ?? []).map((r) => r.id as string))

  const seen = new Set<string>()
  const fresh = trades
    .filter((t) => {
      const id = idOf(t)
      if (have.has(id) || seen.has(id)) return false
      seen.add(id)
      return true
    })
    .sort((a, b) => Date.parse(a.closeTime) - Date.parse(b.closeTime))

  if (fresh.length === 0) {
    await touchKey()
    return json({ received: raw.length, added: 0, alreadyInJournal: ids.length, invalid, skippedDemo })
  }

  const [{ data: seqRows }, { data: settingsRow }] = await Promise.all([
    admin.from('journal_records').select('seq:data->seq').eq('user_id', userId).eq('collection', 'trades'),
    admin.from('journal_settings').select('data').eq('user_id', userId).maybeSingle(),
  ])
  let seq = (seqRows ?? []).reduce((max, r) => Math.max(max, Number(r.seq) || 0), 0)
  const instruments: Instrument[] = Array.isArray(settingsRow?.data?.instruments)
    ? settingsRow.data.instruments
    : []

  const now = new Date().toISOString()
  const rows = fresh.map((t) => {
    seq += 1
    const pnl = round(t.profit + t.commission + t.swap)
    const riskAmount = riskFor(t)
    const trade = {
      id: idOf(t),
      seq,
      createdAt: now,
      updatedAt: now,
      date: new Date(t.openTime).toISOString(),
      closeDate: new Date(t.closeTime).toISOString(),
      instrumentId: instrumentFor(t.symbol, instruments),
      direction: t.type,
      entry: t.openPrice,
      exit: t.closePrice,
      sl: t.sl || null,
      tp: t.tp || null,
      lots: round(t.volume, 2),
      riskAmount,
      grossPnl: round(t.profit),
      commission: round(t.commission),
      swap: round(t.swap),
      pnl,
      result: round(pnl) > 0 ? 'Win' : round(pnl) < 0 ? 'Loss' : 'Breakeven',
      rMultiple: riskAmount > 0 ? pnl / riskAmount : 0,
      setup: '',
      timeframe: 'M15',
      session: sessionFor(t.openTime),
      reasonEntry: '',
      reasonExit: '',
      mistakes: [] as string[],
      lessons: `Imported from MT5 (${t.symbol}, position #${t.position}). Add your setup, timeframe and notes.`,
    }
    return { user_id: userId, collection: 'trades', id: trade.id, data: trade, deleted: false, updated_at: now }
  })

  const { error: insErr } = await admin
    .from('journal_records')
    .upsert(rows, { onConflict: 'user_id,collection,id', ignoreDuplicates: true })
  if (insErr) return json({ error: 'Saving failed', detail: insErr.message }, 500)

  await touchKey()
  return json({ received: raw.length, added: rows.length, alreadyInJournal: have.size, invalid, skippedDemo })
})
