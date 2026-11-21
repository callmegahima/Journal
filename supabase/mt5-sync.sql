-- My Trading Journal — MT5 automatic trade sync
-- Run once (Dashboard → SQL Editor), after schema.sql.
--
-- The JournalSync Expert Advisor in MT5 sends closed trades to the `mt5-sync` Edge Function
-- with a private sync key. Only a SHA-256 hash of each key is stored here, so a database
-- leak does not reveal usable keys. Nobody using the app or the public API can read this
-- table: only the Edge Function (service role) can.
--
-- Create a key for a user (replace both values; generate the key with a password generator,
-- 40+ random characters):
--   insert into public.mt5_sync_keys (key_hash, user_id, label)
--   values (encode(extensions.digest('THE-KEY', 'sha256'), 'hex'), 'USER-UUID', 'My MT5');
-- Revoke a key:
--   delete from public.mt5_sync_keys where label = 'My MT5';

create table if not exists public.mt5_sync_keys (
  key_hash     text        primary key,
  user_id      uuid        not null references auth.users (id) on delete cascade,
  label        text,
  created_at   timestamptz not null default now(),
  last_used_at timestamptz
);

alter table public.mt5_sync_keys enable row level security;
revoke all on public.mt5_sync_keys from public, anon, authenticated;
