-- 無料5通は利用者ではなく端末ごとに数える
-- Run manually: psql $DATABASE_URL -f migrations/008_add_device_free_usage.sql

CREATE TABLE IF NOT EXISTS device_free_usage (
  device_id TEXT NOT NULL,
  period TEXT NOT NULL,
  count INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (device_id, period)
);
