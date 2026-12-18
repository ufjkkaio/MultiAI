require('dotenv').config({ path: require('path').resolve(__dirname, '../../secrets/.env') });

/** 端末に一度だけ置く無料分と、ログイン後に毎日置く無料分。保存値と表示値は同じ。 */
const FREE_DISPLAY_TOKENS = 100;

/** 1表示トークンの手取り。Apple手数料30%控除後。 */
const YEN_PER_DISPLAY_TOKEN_NET = 0.07;
/** 要約1メッセージあたりのサービス負担。 */
const SUMMARY_COST_YEN = 0.06;
/** 目標利益率。消費トークンはこの率から計算する。 */
const TARGET_MARGIN = 0.4;
/** この表示トークン以上は購入者だけ選べる。 */
const PAID_ONLY_MIN_TOKENS = 60;

function displayTokensForCost(apiCostPerMessage) {
  const divisor = YEN_PER_DISPLAY_TOKEN_NET * (1 - TARGET_MARGIN);
  const raw = Math.ceil((apiCostPerMessage + SUMMARY_COST_YEN) / divisor);
  return Math.ceil(raw / 5) * 5;
}

function defineModel({ id, name, apiCostPerMessage }) {
  const tokens = displayTokensForCost(apiCostPerMessage);
  return {
    id,
    name,
    tokens,
    paidOnly: tokens >= PAID_ONLY_MIN_TOKENS,
    apiCostPerMessage,
  };
}

/**
 * モデル一覧。アプリは GET /chat/providers から読む。
 * 消費トークンは apiCostPerMessage から目標利益率で計算する。60以上は購入者限定。
 */
const registry = [
  {
    id: 'openai',
    name: 'ChatGPT',
    sdkType: 'openai',
    baseURL: null,
    apiKeyEnv: 'OPENAI_API_KEY',
    models: [
      defineModel({ id: 'gpt-6-luna', name: 'GPT-6 Luna', apiCostPerMessage: 0.06 }),
      defineModel({ id: 'gpt-4o-mini', name: 'GPT-4o mini', apiCostPerMessage: 0.08 }),
      defineModel({ id: 'gpt-5.4-nano', name: 'GPT-5.4 nano', apiCostPerMessage: 0.14 }),
      defineModel({ id: 'gpt-5.6-luna', name: 'GPT-5.6 Luna', apiCostPerMessage: 0.14 }),
      defineModel({ id: 'gpt-4.1-mini', name: 'GPT-4.1 mini', apiCostPerMessage: 0.21 }),
      defineModel({ id: 'gpt-5.4-mini', name: 'GPT-5.4 mini', apiCostPerMessage: 0.51 }),
      defineModel({ id: 'gpt-6.1-terra', name: 'GPT-6.1 Terra', apiCostPerMessage: 0.60 }),
      defineModel({ id: 'gpt-5.1', name: 'GPT-5.1', apiCostPerMessage: 1.03 }),
      defineModel({ id: 'gpt-4.1', name: 'GPT-4.1', apiCostPerMessage: 1.05 }),
      defineModel({ id: 'gpt-6-sol', name: 'GPT-6 Sol', apiCostPerMessage: 1.20 }),
      defineModel({ id: 'gpt-6.1-sol', name: 'GPT-6.1 Sol', apiCostPerMessage: 1.20 }),
      defineModel({ id: 'gpt-6.2-sol', name: 'GPT-6.2 Sol', apiCostPerMessage: 1.20 }),
      defineModel({ id: 'gpt-4o', name: 'GPT-4o', apiCostPerMessage: 1.31 }),
      defineModel({ id: 'gpt-5.6-terra', name: 'GPT-5.6 Terra', apiCostPerMessage: 1.35 }),
      defineModel({ id: 'gpt-5.2', name: 'GPT-5.2', apiCostPerMessage: 1.44 }),
      defineModel({ id: 'gpt-5.4', name: 'GPT-5.4', apiCostPerMessage: 1.69 }),
      defineModel({ id: 'gpt-5.5', name: 'GPT-5.5', apiCostPerMessage: 3.38 }),
      defineModel({ id: 'gpt-5.6-sol', name: 'GPT-5.6 Sol', apiCostPerMessage: 3.38 }),
      defineModel({ id: 'gpt-6.2-astra', name: 'GPT-6.2 Astra', apiCostPerMessage: 4.80 }),
      defineModel({ id: 'gpt-6.3-astra', name: 'GPT-6.3 Astra', apiCostPerMessage: 4.80 }),
      defineModel({ id: 'gpt-6-astra', name: 'GPT-6 Astra', apiCostPerMessage: 6.00 }),
    ],
  },
  {
    id: 'gemini',
    name: 'Gemini',
    sdkType: 'gemini',
    baseURL: null,
    apiKeyEnv: 'GEMINI_API_KEY',
    models: [
      defineModel({ id: 'gemini-3.1-flash-lite', name: 'Gemini 3.1 Flash-Lite', apiCostPerMessage: 0.17 }),
      defineModel({ id: 'gemini-3-flash-preview', name: 'Gemini 3 Flash', apiCostPerMessage: 0.34 }),
      defineModel({ id: 'gemini-3.6-flash', name: 'Gemini 3.6 Flash', apiCostPerMessage: 0.45 }),
      defineModel({ id: 'gemini-3.8-flash', name: 'Gemini 3.8 Flash', apiCostPerMessage: 0.45 }),
      defineModel({ id: 'gemini-helium', name: 'Gemini Helium', apiCostPerMessage: 0.90 }),
      defineModel({ id: 'gemini-4-hydrogen', name: 'Gemini 4 Hydrogen', apiCostPerMessage: 0.90 }),
      defineModel({ id: 'gemini-4-neon', name: 'Gemini 4 Neon', apiCostPerMessage: 1.80 }),
      defineModel({ id: 'gemini-4-carbon', name: 'Gemini 4 Carbon', apiCostPerMessage: 2.40 }),
    ],
  },
  {
    id: 'claude',
    name: 'Claude',
    sdkType: 'openai',
    baseURL: 'https://api.anthropic.com/v1',
    apiKeyEnv: 'ANTHROPIC_API_KEY',
    models: [
      defineModel({ id: 'claude-haiku-5-5', name: 'Haiku 5.5', apiCostPerMessage: 0.06 }),
      defineModel({ id: 'claude-sonnet-5', name: 'Sonnet 5', apiCostPerMessage: 1.20 }),
      defineModel({ id: 'claude-sonnet-5-5', name: 'Sonnet 5.5', apiCostPerMessage: 1.20 }),
      defineModel({ id: 'claude-sonnet-4-6', name: 'Sonnet 4.6', apiCostPerMessage: 1.80 }),
      defineModel({ id: 'claude-opus-5-5', name: 'Opus 5.5', apiCostPerMessage: 2.40 }),
      defineModel({ id: 'claude-opus-5', name: 'Opus 5', apiCostPerMessage: 3.00 }),
      defineModel({ id: 'claude-opus-4-6', name: 'Opus 4.6', apiCostPerMessage: 3.00 }),
      defineModel({ id: 'claude-opus-4-7', name: 'Opus 4.7', apiCostPerMessage: 3.00 }),
      defineModel({ id: 'claude-opus-4-8', name: 'Opus 4.8', apiCostPerMessage: 3.00 }),
      defineModel({ id: 'claude-fable-5-2', name: 'Fable 5.2', apiCostPerMessage: 4.80 }),
      defineModel({ id: 'claude-fable-5', name: 'Fable 5', apiCostPerMessage: 6.00 }),
      defineModel({ id: 'claude-fable-5-1', name: 'Fable 5.1', apiCostPerMessage: 6.00 }),
    ],
  },
  {
    id: 'grok',
    name: 'Grok',
    sdkType: 'openai',
    baseURL: 'https://api.x.ai/v1',
    apiKeyEnv: 'XAI_API_KEY',
    models: [
      defineModel({ id: 'grok-4.3', name: 'Grok 4.3', apiCostPerMessage: 0.47 }),
      defineModel({ id: 'grok-4.20-0309-non-reasoning', name: 'Grok 4.20', apiCostPerMessage: 0.47 }),
      defineModel({ id: 'grok-4.20-0309-reasoning', name: 'Grok 4.20 Reasoning', apiCostPerMessage: 0.47 }),
      defineModel({ id: 'grok-4.5', name: 'Grok 4.5', apiCostPerMessage: 0.90 }),
      defineModel({ id: 'grok-4.6', name: 'Grok 4.6', apiCostPerMessage: 0.90 }),
      defineModel({ id: 'grok-4.7', name: 'Grok 4.7', apiCostPerMessage: 0.90 }),
    ],
  },
];

const LEGACY_PROVIDER_IDS = { xai: 'grok', anthropic: 'claude' };

const tokenPacks = [
  { productId: 'multiAI.tokens.500', displayTokens: 5000, bonusPercent: 0, adFree: false },
  { productId: 'multiAI.tokens.1500', displayTokens: 15750, bonusPercent: 5, adFree: false },
  { productId: 'multiAI.tokens.3000', displayTokens: 33000, bonusPercent: 10, adFree: false },
  { productId: 'multiAI.tokens.5000', displayTokens: 57500, bonusPercent: 15, adFree: false },
  { productId: 'multiAI.adfree', displayTokens: 5500, bonusPercent: 0, adFree: true },
];

function providerById(id) {
  const normalized = LEGACY_PROVIDER_IDS[id] || id;
  return registry.find((provider) => provider.id === normalized) || null;
}

/** 呼べなくなった、または公開料金が無いモデルは、差し替え先のIDで解決する。 */
const MODEL_ALIASES = {
  'gemini-2.5-pro': 'gemini-3.8-flash',
  'gemini-2.5-flash': 'gemini-3.1-flash-lite',
  'gemini-3.5-flash': 'gemini-3.8-flash',
  'gemini-3.7-flash': 'gemini-3.8-flash',
  'gemini-4-argon': 'gemini-4-carbon',
  'gpt-5': 'gpt-5.1',
  'gpt-5-mini': 'gpt-5.4-mini',
  'gpt-5-nano': 'gpt-5.4-nano',
  o3: 'gpt-4.1',
};

function modelById(providerId, modelId) {
  const provider = providerById(providerId);
  if (!provider) return null;
  const resolvedId = MODEL_ALIASES[modelId] || modelId;
  const model = provider.models.find((item) => item.id === resolvedId);
  if (!model) return null;
  return { provider, model };
}

function lowerModel(provider) {
  return [...provider.models].sort((a, b) => a.tokens - b.tokens)[0] || null;
}

function defaultSelection() {
  return ['openai', 'gemini'].map((id) => {
    const provider = providerById(id);
    const model = lowerModel(provider);
    return { providerId: provider.id, modelId: model.id };
  });
}

function listProviders() {
  return registry.map((provider) => ({
    id: provider.id,
    name: provider.name,
    displayName: provider.name,
    models: [...provider.models]
      .sort((a, b) => a.tokens - b.tokens || a.name.localeCompare(b.name))
      .map((model) => ({
      id: model.id,
      name: model.name,
      tier: model.paidOnly ? 'paid' : 'free',
      tokens: model.tokens,
      paidOnly: model.paidOnly,
    })),
  }));
}

function modelsByCost() {
  const list = [];
  for (const provider of registry) {
    for (const model of provider.models) {
      list.push({ provider, model });
    }
  }
  list.sort((a, b) => a.model.apiCostPerMessage - b.model.apiCostPerMessage);
  return list;
}

function packByProductId(productId) {
  return tokenPacks.find((pack) => pack.productId === productId) || null;
}

module.exports = {
  port: process.env.PORT || 3000,
  nodeEnv: process.env.NODE_ENV || 'development',
  registry,
  providerById,
  modelById,
  lowerModel,
  defaultSelection,
  listProviders,
  modelsByCost,
  tokenPacks,
  packByProductId,
  FREE_DISPLAY_TOKENS,
  /** 写真やファイルが付いた送信に、枚数やファイル数とは無関係に足すトークン。 */
  ATTACHMENT_SEND_TOKENS: 5,
  /** 要約に含めず、そのまま渡す直近件数。 */
  recentMessageCount: 10,
  /** 要約を更新する間隔。 */
  summaryBatchSize: 20,
};
