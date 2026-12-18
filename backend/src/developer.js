const crypto = require('crypto');
const { query } = require('./db');

function configuredKey() {
  return (process.env.DEVELOPER_ACCESS_KEY || '').trim();
}

function headerKey(req) {
  const raw = req.get('X-Developer-Key');
  return typeof raw === 'string' ? raw.trim() : '';
}

function keysMatch(given, expected) {
  if (!given || !expected || expected.length < 16 || given.length !== expected.length) return false;
  return crypto.timingSafeEqual(Buffer.from(given), Buffer.from(expected));
}

/** 開発者の実行だけ回数と有料機能の制限を外す。一般利用者のヘッダ偽装では通さない。 */
async function isDeveloperRequest(req) {
  if (keysMatch(headerKey(req), configuredKey())) return true;
  if (!req.userId) return false;
  const r = await query('SELECT apple_user_id FROM users WHERE id = $1', [req.userId]);
  const appleId = String(r.rows[0]?.apple_user_id ?? '');
  if (appleId === 'dev-user') return true;
  const list = (process.env.DEVELOPER_APPLE_USER_IDS || '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  return list.includes(appleId);
}

module.exports = { isDeveloperRequest };
