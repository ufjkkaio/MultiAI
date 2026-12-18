const { pool, query } = require('./db');
const config = require('./config');
const { readDeviceId, isGuestUser } = require('./freeUsage');

const FREE_TOKENS = config.FREE_DISPLAY_TOKENS;

function utcDay() {
  const now = new Date();
  return `${now.getUTCFullYear()}-${String(now.getUTCMonth() + 1).padStart(2, '0')}-${String(now.getUTCDate()).padStart(2, '0')}`;
}

async function ensureTokenSchema() {
  await query(`
    CREATE TABLE IF NOT EXISTS account_tokens (
      user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
      balance INTEGER NOT NULL DEFAULT 0,
      has_purchased BOOLEAN NOT NULL DEFAULT false,
      daily_remaining INTEGER NOT NULL DEFAULT 0,
      daily_period TEXT NOT NULL DEFAULT ''
    )
  `);
  await query(`ALTER TABLE account_tokens ADD COLUMN IF NOT EXISTS ad_free BOOLEAN NOT NULL DEFAULT false`);
  await query(`
    CREATE TABLE IF NOT EXISTS device_tokens (
      device_id TEXT PRIMARY KEY,
      remaining INTEGER NOT NULL
    )
  `);
  await query(`
    CREATE TABLE IF NOT EXISTS token_purchases (
      transaction_id TEXT PRIMARY KEY,
      user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      product_id TEXT NOT NULL,
      display_tokens INTEGER NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `);
  await query(`ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary TEXT NOT NULL DEFAULT ''`);
  await query(`ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary_covered_count INTEGER NOT NULL DEFAULT 0`);
  await query(`ALTER TABLE rooms ADD COLUMN IF NOT EXISTS summary_updated_at TIMESTAMPTZ`);
  await query(`ALTER TABLE rooms ADD COLUMN IF NOT EXISTS selected_models TEXT NOT NULL DEFAULT ''`);
  await query(`
    CREATE TABLE IF NOT EXISTS refresh_tokens (
      id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
      user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      token_hash TEXT NOT NULL UNIQUE,
      expires_at TIMESTAMPTZ NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `);
  await query(`CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user ON refresh_tokens(user_id)`);
  await scaleStoredTokensToDisplay();
}

/** 以前の残高は表示の10分の1で保存されている。一度だけ10倍して、表示値そのものにする。 */
async function scaleStoredTokensToDisplay() {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(`CREATE TABLE IF NOT EXISTS schema_flags (key TEXT PRIMARY KEY)`);
    const inserted = await client.query(
      `INSERT INTO schema_flags (key) VALUES ('token_scale_1to1') ON CONFLICT DO NOTHING RETURNING key`
    );
    if (inserted.rowCount > 0) {
      await client.query(`UPDATE account_tokens SET balance = balance * 10, daily_remaining = daily_remaining * 10`);
      await client.query(`UPDATE device_tokens SET remaining = remaining * 10`);
    }
    await client.query('COMMIT');
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {}
    throw err;
  } finally {
    client.release();
  }
}

function normalizeProviderId(id) {
  if (id === 'xai') return 'grok';
  if (id === 'anthropic') return 'claude';
  return id;
}

/** 送信で使うモデル。未指定のプロバイダーIDだけ来たら、その下位モデルにする。 */
function resolveSelection(raw, { hasPurchased, developer }) {
  const items = [];
  const push = (providerId, modelId) => {
    const found = modelId
      ? config.modelById(providerId, modelId)
      : null;
    const provider = found?.provider || config.providerById(providerId);
    if (!provider) return;
    const model = found?.model || config.lowerModel(provider);
    if (!model) return;
    if (items.some((item) => item.providerId === provider.id)) return;
    if (model.paidOnly && !hasPurchased && !developer) {
      const error = new Error('This model requires a token purchase.');
      error.code = 'MODEL_REQUIRES_PURCHASE';
      throw error;
    }
    items.push({
      providerId: provider.id,
      modelId: model.id,
      modelName: model.name,
      displayTokens: model.tokens,
      tokens: model.tokens,
      paidOnly: model.paidOnly,
    });
  };

  if (Array.isArray(raw)) {
    for (const item of raw) {
      if (typeof item === 'string') push(normalizeProviderId(item), null);
      else if (item && typeof item === 'object') {
        push(normalizeProviderId(item.providerId || item.provider || item.id), item.modelId || item.model);
      }
    }
  } else if (raw && typeof raw === 'object') {
    for (const [providerId, modelId] of Object.entries(raw)) {
      if (!modelId) continue;
      push(providerId, modelId);
    }
  }
  return items.length > 0 ? items : config.defaultSelection().map((item) => {
    const found = config.modelById(item.providerId, item.modelId);
    return {
      providerId: item.providerId,
      modelId: item.modelId,
      modelName: found.model.name,
      displayTokens: found.model.tokens,
      tokens: found.model.tokens,
      paidOnly: found.model.paidOnly,
    };
  });
}

async function readAccount(client, userId) {
  const period = utcDay();
  const existing = await client.query(
    'SELECT balance, has_purchased, daily_remaining, daily_period, ad_free FROM account_tokens WHERE user_id = $1 FOR UPDATE',
    [userId]
  );
  if (existing.rows.length === 0) {
    await client.query(
      `INSERT INTO account_tokens (user_id, balance, has_purchased, daily_remaining, daily_period)
       VALUES ($1, 0, false, $2, $3)`,
      [userId, FREE_TOKENS, period]
    );
    return { balance: 0, hasPurchased: false, dailyRemaining: FREE_TOKENS, dailyPeriod: period, adFree: false };
  }
  const row = existing.rows[0];
  if (row.daily_period !== period) {
    await client.query(
      'UPDATE account_tokens SET daily_remaining = $2, daily_period = $3 WHERE user_id = $1',
      [userId, FREE_TOKENS, period]
    );
    return {
      balance: row.balance,
      hasPurchased: row.has_purchased === true,
      dailyRemaining: FREE_TOKENS,
      dailyPeriod: period,
      adFree: row.ad_free === true,
    };
  }
  return {
    balance: row.balance,
    hasPurchased: row.has_purchased === true,
    dailyRemaining: row.daily_remaining,
    dailyPeriod: row.daily_period,
    adFree: row.ad_free === true,
  };
}

async function readDevice(client, deviceId) {
  const existing = await client.query(
    'SELECT remaining FROM device_tokens WHERE device_id = $1 FOR UPDATE',
    [deviceId]
  );
  if (existing.rows.length === 0) {
    await client.query(
      'INSERT INTO device_tokens (device_id, remaining) VALUES ($1, $2)',
      [deviceId, FREE_TOKENS]
    );
    return FREE_TOKENS;
  }
  return existing.rows[0].remaining;
}

async function tokenStatus(userId, deviceId) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const guest = await isGuestUser(userId);
    if (guest) {
      const remaining = deviceId ? await readDevice(client, deviceId) : 0;
      await client.query('COMMIT');
      return {
        guest: true,
        hasPurchased: false,
        adFree: false,
        freeTokens: remaining,
        purchasedTokens: 0,
        totalTokens: remaining,
      };
    }
    const account = await readAccount(client, userId);
    await client.query('COMMIT');
    const freeTokens = account.dailyRemaining;
    const purchasedTokens = account.balance;
    return {
      guest: false,
      hasPurchased: account.hasPurchased,
      adFree: account.adFree,
      freeTokens,
      purchasedTokens,
      totalTokens: freeTokens + purchasedTokens,
    };
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }
}

async function hasPurchased(userId) {
  const guest = await isGuestUser(userId);
  if (guest) return false;
  const row = await query('SELECT has_purchased FROM account_tokens WHERE user_id = $1', [userId]);
  return row.rows[0]?.has_purchased === true;
}

/**
 * ゲストは端末の100だけ。ログイン中は当日の無料を先に使い、足りなければ購入分。
 * 足りなければ何も引かない。
 */
async function consumeTokens({ userId, deviceId, tokens }) {
  if (tokens <= 0) return tokenStatus(userId, deviceId);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const guest = await isGuestUser(userId);
    if (guest) {
      if (!deviceId) {
        await client.query('ROLLBACK');
        const error = new Error('Device id required');
        error.code = 'INSUFFICIENT_TOKENS';
        throw error;
      }
      const remaining = await readDevice(client, deviceId);
      if (remaining < tokens) {
        await client.query('ROLLBACK');
        const error = new Error('Not enough tokens');
        error.code = 'INSUFFICIENT_TOKENS';
        throw error;
      }
      await client.query(
        'UPDATE device_tokens SET remaining = remaining - $2 WHERE device_id = $1',
        [deviceId, tokens]
      );
      await client.query('COMMIT');
      return tokenStatus(userId, deviceId);
    }
    const account = await readAccount(client, userId);
    const fromFree = Math.min(account.dailyRemaining, tokens);
    const fromPaid = tokens - fromFree;
    if (account.balance < fromPaid) {
      await client.query('ROLLBACK');
      const error = new Error('Not enough tokens');
      error.code = 'INSUFFICIENT_TOKENS';
      throw error;
    }
    await client.query(
      'UPDATE account_tokens SET daily_remaining = daily_remaining - $2, balance = balance - $3 WHERE user_id = $1',
      [userId, fromFree, fromPaid]
    );
    await client.query('COMMIT');
    return tokenStatus(userId, deviceId);
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {}
    throw err;
  } finally {
    client.release();
  }
}

async function creditPurchase({ userId, transactionId, productId }) {
  const guest = await isGuestUser(userId);
  if (guest) {
    const error = new Error('Sign in with Apple before buying tokens.');
    error.code = 'SIGN_IN_REQUIRED';
    throw error;
  }
  const pack = config.packByProductId(productId);
  if (!pack || !transactionId) {
    const error = new Error('Unknown product');
    error.code = 'UNKNOWN_PRODUCT';
    throw error;
  }
  const credited = pack.displayTokens;
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const inserted = await client.query(
      `INSERT INTO token_purchases (transaction_id, user_id, product_id, display_tokens)
       VALUES ($1, $2, $3, $4)
       ON CONFLICT (transaction_id) DO NOTHING
       RETURNING transaction_id`,
      [String(transactionId), userId, productId, pack.displayTokens]
    );
    await readAccount(client, userId);
    if (inserted.rowCount > 0) {
      await client.query(
        'UPDATE account_tokens SET balance = balance + $2, has_purchased = true WHERE user_id = $1',
        [userId, credited]
      );
    }
    if (pack.adFree) {
      await client.query('UPDATE account_tokens SET ad_free = true WHERE user_id = $1', [userId]);
    }
    await client.query('COMMIT');
  } catch (err) {
    try { await client.query('ROLLBACK'); } catch (_) {}
    throw err;
  } finally {
    client.release();
  }
  return tokenStatus(userId, '');
}

/** Apple の署名トランザクションがあれば productId と transactionId をそちらに合わせる。署名の暗号検証はしない。 */
function readSignedTransaction(signedTransaction, fallbackProductId, fallbackTransactionId) {
  if (typeof signedTransaction !== 'string' || !signedTransaction.includes('.')) {
    return { productId: fallbackProductId, transactionId: fallbackTransactionId };
  }
  try {
    const payload = JSON.parse(Buffer.from(signedTransaction.split('.')[1], 'base64url').toString('utf8'));
    const bundle = process.env.APPLE_BUNDLE_ID;
    if (bundle && payload.bundleId && payload.bundleId !== bundle) {
      const error = new Error('Bundle mismatch');
      error.code = 'UNKNOWN_PRODUCT';
      throw error;
    }
    return {
      productId: payload.productId || fallbackProductId,
      transactionId: String(payload.transactionId || fallbackTransactionId || ''),
    };
  } catch (err) {
    if (err.code === 'UNKNOWN_PRODUCT') throw err;
    return { productId: fallbackProductId, transactionId: fallbackTransactionId };
  }
}

module.exports = {
  ensureTokenSchema,
  resolveSelection,
  tokenStatus,
  hasPurchased,
  consumeTokens,
  creditPurchase,
  readSignedTransaction,
  readDeviceId,
};
