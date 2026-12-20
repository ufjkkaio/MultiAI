const express = require('express');
const { authMiddleware } = require('../auth');
const config = require('../config');
const { isDeveloperRequest } = require('../developer');
const {
  tokenStatus,
  creditPurchase,
  listPurchases,
  readDeviceId,
} = require('../tokens');
const { readSignedTransaction } = require('../appleTransaction');

const router = express.Router();
router.use(authMiddleware);

router.get('/packs', (_req, res) => {
  res.json({ packs: config.tokenPacks });
});

router.get('/status', async (req, res) => {
  try {
    const developer = await isDeveloperRequest(req);
    const status = await tokenStatus(req.userId, readDeviceId(req));
    const hasPurchased = developer || status.hasPurchased;
    res.json({
      isActive: hasPurchased,
      hasPurchased,
      adFree: status.adFree === true,
      freeTokens: status.freeTokens,
      purchasedTokens: status.purchasedTokens,
      totalTokens: status.totalTokens,
      guest: status.guest,
      packs: config.tokenPacks,
    });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to get status' });
  }
});

router.get('/purchases', async (req, res) => {
  try {
    const purchases = await listPurchases(req.userId);
    res.json({ purchases });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to get purchases' });
  }
});

router.post('/purchase', async (req, res) => {
  try {
    const parsed = await readSignedTransaction(req.body?.signedTransaction);
    const status = await creditPurchase({
      userId: req.userId,
      transactionId: parsed.transactionId,
      productId: parsed.productId,
    });
    res.json({
      ...status,
      isActive: status.hasPurchased,
    });
  } catch (err) {
    console.error(err);
    const code = err.code || 'PURCHASE_FAILED';
    const status = code === 'SIGN_IN_REQUIRED' ? 403 : 400;
    res.status(status).json({ error: err.message || 'Failed to credit tokens', code });
  }
});

module.exports = router;
