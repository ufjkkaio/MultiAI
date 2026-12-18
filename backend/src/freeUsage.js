const { query } = require('./db');

function getFreePeriod() {
  const now = new Date();
  return `free-${now.getUTCFullYear()}-${String(now.getUTCMonth() + 1).padStart(2, '0')}-${String(now.getUTCDate()).padStart(2, '0')}`;
}

/** 端末のゲストID。ログインしても同じ値を送る。 */
function readDeviceId(req) {
  const raw = req.get('X-Device-Id');
  if (typeof raw !== 'string') return '';
  const id = raw.trim();
  if (id.length < 8 || id.length > 128) return '';
  if (!/^[A-Za-z0-9_-]+$/.test(id)) return '';
  return id;
}

async function getDeviceFreeCount(deviceId) {
  const r = await query(
    'SELECT count FROM device_free_usage WHERE device_id = $1 AND period = $2',
    [deviceId, getFreePeriod()]
  );
  return (r.rows[0]?.count ?? 0) | 0;
}

async function isGuestUser(userId) {
  const r = await query('SELECT apple_user_id FROM users WHERE id = $1', [userId]);
  return String(r.rows[0]?.apple_user_id ?? '').startsWith('guest-');
}

async function getAccountFreeCount(userId) {
  const r = await query(
    'SELECT count FROM usage_counts WHERE user_id = $1 AND period = $2',
    [userId, getFreePeriod()]
  );
  return (r.rows[0]?.count ?? 0) | 0;
}

/** 上限未満のときだけ1増やす。増やせたら true。 */
async function incrementAccountFree(userId, allowance) {
  const r = await query(
    `INSERT INTO usage_counts (user_id, period, count)
     VALUES ($1, $2, 1)
     ON CONFLICT (user_id, period) DO UPDATE
     SET count = usage_counts.count + 1
     WHERE usage_counts.count < $3
     RETURNING count`,
    [userId, getFreePeriod(), allowance]
  );
  return r.rowCount > 0;
}

/**
 * ゲストの5通とログイン後の5通は別枠。
 * ゲストは端末、ログイン後はアカウント。混ぜない。
 */
async function consumeFreeMessage(userId, deviceId, allowance) {
  if (await isGuestUser(userId)) {
    if (deviceId) return incrementDeviceFree(deviceId, allowance);
    return incrementAccountFree(userId, allowance);
  }
  return incrementAccountFree(userId, allowance);
}

/** 残数表示用。ゲストは端末、ログイン後はアカウント。 */
async function freeUsageCount(userId, deviceId) {
  if ((await isGuestUser(userId)) && deviceId) return getDeviceFreeCount(deviceId);
  return getAccountFreeCount(userId);
}

/** 上限未満のときだけ1増やす。増やせたら true。 */
async function incrementDeviceFree(deviceId, allowance) {
  const r = await query(
    `INSERT INTO device_free_usage (device_id, period, count)
     VALUES ($1, $2, 1)
     ON CONFLICT (device_id, period) DO UPDATE
     SET count = device_free_usage.count + 1
     WHERE device_free_usage.count < $3
     RETURNING count`,
    [deviceId, getFreePeriod(), allowance]
  );
  return r.rowCount > 0;
}

module.exports = {
  getFreePeriod,
  readDeviceId,
  isGuestUser,
  getDeviceFreeCount,
  incrementDeviceFree,
  consumeFreeMessage,
  freeUsageCount,
};
