const crypto = require('crypto');
const appleSignin = require('apple-signin-auth');
const jwt = require('jsonwebtoken');
const { query } = require('./db');

const JWT_SECRET = process.env.JWT_SECRET || 'multiai-dev-secret-change-in-production';
/** アクセストークンの更新間隔。切れたら同じユーザーで発行し直す。 */
const ACCESS_TOKEN_DAYS = '30d';
/** 使っていれば更新される継続ログインの期限。この間操作が無い場合だけ入り直し。 */
const REFRESH_TOKEN_DAYS = 400;

async function verifyAppleToken(identityToken) {
  const appleUser = await appleSignin.verifyIdToken(identityToken, {
    audience: process.env.APPLE_BUNDLE_ID || 'com.multiai.app',
    ignoreExpiration: false,
  });
  return appleUser.sub;
}

function signToken(userId) {
  return jwt.sign({ userId }, JWT_SECRET, { expiresIn: ACCESS_TOKEN_DAYS });
}

function verifyToken(token) {
  try {
    const decoded = jwt.verify(token, JWT_SECRET);
    return decoded.userId;
  } catch (_) {
    return null;
  }
}

/** 署名が正しければ、期限切れでもユーザーIDを返す。秘密鍵が変わったトークンは拒否する。 */
function verifyTokenAllowExpired(token) {
  try {
    const decoded = jwt.verify(token, JWT_SECRET, { ignoreExpiration: true });
    return decoded.userId || null;
  } catch (_) {
    return null;
  }
}

function hashRefreshToken(token) {
  return crypto.createHash('sha256').update(token).digest('hex');
}

async function issueSession(userId) {
  const token = signToken(userId);
  const refreshToken = crypto.randomBytes(32).toString('hex');
  const expiresAt = new Date(Date.now() + REFRESH_TOKEN_DAYS * 24 * 60 * 60 * 1000);
  await query(
    `INSERT INTO refresh_tokens (user_id, token_hash, expires_at)
     VALUES ($1, $2, $3)`,
    [userId, hashRefreshToken(refreshToken), expiresAt.toISOString()]
  );
  return { token, refreshToken, userId: String(userId) };
}

async function rotateRefreshToken(refreshToken) {
  const hash = hashRefreshToken(refreshToken);
  const found = await query(
    `SELECT id, user_id FROM refresh_tokens
     WHERE token_hash = $1 AND expires_at > NOW()`,
    [hash]
  );
  if (found.rows.length === 0) return null;
  const userId = found.rows[0].user_id;
  await query('DELETE FROM refresh_tokens WHERE id = $1', [found.rows[0].id]);
  const user = await query('SELECT id FROM users WHERE id = $1', [userId]);
  if (user.rows.length === 0) return null;
  return issueSession(userId);
}

async function renewExpiredAccessToken(accessToken) {
  const userId = verifyTokenAllowExpired(accessToken);
  if (!userId) return null;
  const user = await query('SELECT id FROM users WHERE id = $1', [userId]);
  if (user.rows.length === 0) return null;
  return issueSession(userId);
}

async function revokeRefreshToken(refreshToken) {
  if (!refreshToken) return;
  await query('DELETE FROM refresh_tokens WHERE token_hash = $1', [hashRefreshToken(refreshToken)]);
}

async function findOrCreateUserByAppleId(appleUserId) {
  const existing = await query(
    'SELECT id FROM users WHERE apple_user_id = $1',
    [appleUserId]
  );
  if (existing.rows.length > 0) return existing.rows[0].id;
  const insert = await query(
    'INSERT INTO users (apple_user_id) VALUES ($1) RETURNING id',
    [appleUserId]
  );
  return insert.rows[0].id;
}

async function authWithApple(identityToken) {
  const appleUserId = await verifyAppleToken(identityToken);
  const userId = await findOrCreateUserByAppleId(appleUserId);
  return { userId };
}

function authMiddleware(req, res, next) {
  const authHeader = req.headers.authorization;
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  const token = authHeader.slice(7);
  const userId = verifyToken(token);
  if (!userId) return res.status(401).json({ error: 'Invalid or expired token' });
  req.userId = userId;
  next();
}

module.exports = {
  authWithApple,
  authMiddleware,
  verifyToken,
  findOrCreateUserByAppleId,
  signToken,
  issueSession,
  rotateRefreshToken,
  renewExpiredAccessToken,
  revokeRefreshToken,
};
