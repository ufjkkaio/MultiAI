const fs = require('fs');
const path = require('path');
const {
  Environment,
  SignedDataVerifier,
} = require('@apple/app-store-server-library');
const config = require('./config');

const BUNDLE_ID = process.env.APPLE_BUNDLE_ID || 'multiAI.MultiAI';
const APP_APPLE_ID = Number(process.env.APPLE_APP_ID || '6759716298');

function loadRootCertificates() {
  const dir = path.resolve(__dirname, '../certs');
  return ['AppleRootCA-G2.cer', 'AppleRootCA-G3.cer'].map((name) =>
    fs.readFileSync(path.join(dir, name))
  );
}

const roots = loadRootCertificates();

function verifierFor(environment) {
  return new SignedDataVerifier(
    roots,
    true,
    environment,
    BUNDLE_ID,
    environment === Environment.PRODUCTION ? APP_APPLE_ID : undefined
  );
}

const verifiers = {
  [Environment.SANDBOX]: verifierFor(Environment.SANDBOX),
  [Environment.PRODUCTION]: verifierFor(Environment.PRODUCTION),
};

function peekEnvironment(signedTransaction) {
  try {
    const payload = JSON.parse(
      Buffer.from(String(signedTransaction).split('.')[1], 'base64url').toString('utf8')
    );
    if (payload.environment === 'Sandbox') return Environment.SANDBOX;
    if (payload.environment === 'Production') return Environment.PRODUCTION;
  } catch (_) {}
  return null;
}

function invalidTransaction(message) {
  const error = new Error(message);
  error.code = 'INVALID_TRANSACTION';
  return error;
}

/** Apple の署名付き取引を検証し、加算に使う productId と transactionId だけを返す。 */
async function readSignedTransaction(signedTransaction) {
  if (typeof signedTransaction !== 'string' || signedTransaction.split('.').length !== 3) {
    throw invalidTransaction('Signed transaction required');
  }

  const hinted = peekEnvironment(signedTransaction);
  const order = hinted
    ? [hinted, hinted === Environment.SANDBOX ? Environment.PRODUCTION : Environment.SANDBOX]
    : [Environment.PRODUCTION, Environment.SANDBOX];

  let decoded = null;
  let lastError = null;
  for (const environment of order) {
    try {
      decoded = await verifiers[environment].verifyAndDecodeTransaction(signedTransaction);
      break;
    } catch (err) {
      lastError = err;
    }
  }
  if (!decoded) {
    console.error('apple jws:', lastError?.message || lastError);
    throw invalidTransaction('Transaction signature is invalid');
  }

  if (decoded.bundleId !== BUNDLE_ID) {
    throw invalidTransaction('Bundle mismatch');
  }
  if (decoded.revocationDate) {
    throw invalidTransaction('Transaction revoked');
  }
  const productId = decoded.productId;
  const transactionId = decoded.transactionId ? String(decoded.transactionId) : '';
  if (!productId || !transactionId || !config.packByProductId(productId)) {
    const error = new Error('Unknown product');
    error.code = 'UNKNOWN_PRODUCT';
    throw error;
  }
  return { productId, transactionId };
}

module.exports = { readSignedTransaction };
