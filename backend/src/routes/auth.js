const express = require('express');
const {
  authWithApple,
  findOrCreateUserByAppleId,
  issueSession,
  rotateRefreshToken,
  renewExpiredAccessToken,
  revokeRefreshToken,
} = require('../auth');
const { query } = require('../db');

const router = express.Router();

const DEV_USER_APPLE_ID = 'dev-user';

router.post('/apple', async (req, res) => {
  try {
    const { identityToken } = req.body;
    if (!identityToken) {
      return res.status(400).json({ error: 'identityToken required' });
    }
    const { userId } = await authWithApple(identityToken);
    const session = await issueSession(userId);
    res.json({ token: session.token, refreshToken: session.refreshToken, userId: session.userId });
  } catch (err) {
    console.error('Auth error:', err);
    res.status(401).json({ error: err.message || 'Authentication failed' });
  }
});

/**
 * ゲスト用: ログイン画面を出さずに利用するための簡易セッション発行。
 * `guestId` は端末ごとに Keychain で保持し、再インストールでも同一人物として扱うためのキー。
 */
router.post('/guest', async (req, res) => {
  try {
    const guestIdRaw = req.body?.guestId;
    const guestId = typeof guestIdRaw === 'string' ? guestIdRaw.trim() : '';
    if (!guestId || guestId.length < 8) {
      return res.status(400).json({ error: 'guestId required' });
    }

    // DB の users テーブルは apple_user_id を使う前提なので、ゲストIDを安定キーとして格納する
    const guestAppleUserId = `guest-${guestId}`;
    const userId = await findOrCreateUserByAppleId(guestAppleUserId);
    const session = await issueSession(userId);
    res.json(session);
  } catch (err) {
    console.error('Guest auth error:', err);
    res.status(500).json({ error: err.message || 'Failed to create guest session' });
  }
});

/** 開発用: Apple ログインをスキップしてトークンだけ発行。localhost や開発時のみ使用すること。 */
router.post('/dev', async (req, res) => {
  const allow = process.env.NODE_ENV !== 'production' || process.env.ALLOW_DEV_LOGIN === 'true';
  if (!allow) {
    return res.status(404).json({ error: 'Not available' });
  }
  try {
    const userId = await findOrCreateUserByAppleId(DEV_USER_APPLE_ID);
    await query(
      `INSERT INTO subscription_status (user_id, is_active, updated_at)
       VALUES ($1, true, NOW())
       ON CONFLICT (user_id) DO UPDATE SET is_active = true, updated_at = NOW()`,
      [userId]
    );
    const session = await issueSession(userId);
    res.json(session);
  } catch (err) {
    console.error('Dev auth error:', err);
    res.status(500).json({ error: err.message });
  }
});

/**
 * 期限が切れても同じユーザーのままセッションを延長する。
 * refreshToken があればそれを優先し、無い既存ユーザーは期限切れアクセストークンの署名で同じユーザーを引き戻す。
 */
router.post('/refresh', async (req, res) => {
  try {
    const refreshToken = typeof req.body?.refreshToken === 'string' ? req.body.refreshToken : '';
    const accessToken = typeof req.body?.accessToken === 'string' ? req.body.accessToken : '';
    const session = refreshToken
      ? await rotateRefreshToken(refreshToken)
      : await renewExpiredAccessToken(accessToken);
    if (!session) return res.status(401).json({ error: 'Invalid or expired token' });
    res.json(session);
  } catch (err) {
    console.error('Refresh error:', err);
    res.status(500).json({ error: 'Failed to refresh session' });
  }
});

router.post('/logout', async (req, res) => {
  try {
    const refreshToken = typeof req.body?.refreshToken === 'string' ? req.body.refreshToken : '';
    await revokeRefreshToken(refreshToken);
    res.status(204).send();
  } catch (err) {
    console.error('Logout error:', err);
    res.status(500).json({ error: 'Failed to logout' });
  }
});

module.exports = router;
