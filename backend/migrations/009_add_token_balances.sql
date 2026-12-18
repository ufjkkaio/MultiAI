-- トークン残高。端末の無料分は一度だけ。ログイン後の無料分はUTC日付で置き直す。
-- 起動時にも同じ CREATE を実行する。

CREATE TABLE IF NOT EXISTS account_tokens (
  user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  balance INTEGER NOT NULL DEFAULT 0,
  has_purchased BOOLEAN NOT NULL DEFAULT false,
  daily_remaining INTEGER NOT NULL DEFAULT 0,
  daily_period TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS device_tokens (
  device_id TEXT PRIMARY KEY,
  remaining INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS token_purchases (
  transaction_id TEXT PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  product_id TEXT NOT NULL,
  display_tokens INTEGER NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary TEXT NOT NULL DEFAULT '';
ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary_covered_count INTEGER NOT NULL DEFAULT 0;
ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary_updated_at TIMESTAMPTZ;
ALTER TABLE rooms ADD COLUMN IF NOT EXISTS selected_models TEXT NOT NULL DEFAULT '';
