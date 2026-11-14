-- 既存の rooms にルーム名が無いと作成 API が失敗する
-- Run manually: psql $DATABASE_URL -f migrations/006_add_room_name.sql

ALTER TABLE rooms
ADD COLUMN IF NOT EXISTS name TEXT DEFAULT '';
