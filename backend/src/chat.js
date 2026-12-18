const OpenAI = require('openai').default;
const { GoogleGenerativeAI } = require('@google/generative-ai');
const config = require('./config');

const geminiProvider = config.providerById('gemini');
const geminiKey = geminiProvider ? process.env[geminiProvider.apiKeyEnv] : '';
const genAI = geminiKey ? new GoogleGenerativeAI(geminiKey) : null;

function openAIClient(providerId) {
  const provider = config.providerById(providerId);
  const apiKey = provider ? process.env[provider.apiKeyEnv] : '';
  if (!provider || !apiKey) return null;
  const options = { apiKey };
  if (provider.baseURL) options.baseURL = provider.baseURL;
  if (provider.id === 'claude') {
    options.defaultHeaders = { 'anthropic-version': '2023-06-01' };
  }
  return new OpenAI(options);
}

/**
 * 会話履歴を API 用の messages 配列に変換する。
 * 形式: [{ role: "user" | "assistant", content: "..." }, ...]
 * 連続する assistant は 1 つにまとめ、user/assistant のターンが分かりやすくなるようにする。
 */
function buildMessages(history) {
  if (!Array.isArray(history) || history.length === 0) return [];
  const normalized = history.map((m) => ({
    role: m.role === 'assistant' ? 'assistant' : 'user',
    content: String(m.content ?? '').trim() || '(なし)',
  }));
  const merged = [];
  for (const m of normalized) {
    if (m.role === 'user') {
      merged.push(m);
    } else {
      if (merged.length > 0 && merged[merged.length - 1].role === 'assistant') {
        merged[merged.length - 1].content += '\n\n' + m.content;
      } else {
        merged.push({ ...m });
      }
    }
  }
  return merged;
}

/** パーソナライズを反映した system 文 */
function buildSystemContent(profile, responseStyle) {
  let base = [
    'You are a helpful assistant in a group chat. Reply in the same language as the user.',
    'Use the full conversation history: the user\'s latest message continues the topic just above. Do not ask "what would you like to know?" or "what do you mean?" when the user already stated their intent (e.g. "I want to know why X is trending" means answer about X).',
    'Answer directly based on the most recent user message and the preceding context. For current events or trends the user mentions, give a concrete answer if you know it, or say you are not sure; avoid deflecting with clarifying questions.',
  ].join(' ');
  if (profile && profile.trim()) base += `\n[User profile: ${profile.trim()}]`;
  if (responseStyle && responseStyle.trim()) base += `\n[Response style: ${responseStyle.trim()}]`;
  return base;
}

/** Gemini のストリーミング。onText には増分テキストだけを渡す。 */
async function callGeminiStream(modelId, messages, onText, systemContent, lastMessageImages = []) {
  if (!genAI) throw new Error('Gemini not configured');
  const model = genAI.getGenerativeModel({
    model: modelId,
    generationConfig: {
      thinkingConfig: { thinkingBudget: 0 },
      maxOutputTokens: 1024,
    },
  });
  const basePrompt = messages.map((m) => {
    const content = Array.isArray(m.content) ? m.content.map((p) => (p.type === 'text' ? p.text : '[image]')).join('') : m.content;
    return `${m.role}: ${content}`;
  }).join('\n') + '\nassistant:';
  const prompt = systemContent ? `System: ${systemContent}\n\n${basePrompt}` : basePrompt;
  const parts = [{ text: prompt }];
  const imgList = Array.isArray(lastMessageImages) ? lastMessageImages : [];
  for (const img of imgList) {
    if (img && img.base64 && img.mimeType) {
      parts.push({
        inlineData: {
          mimeType: img.mimeType,
          data: img.base64,
        },
      });
    }
  }
  const result = await model.generateContentStream({
    contents: [{ role: 'user', parts }],
  });
  let full = '';
  for await (const chunk of result.stream) {
    const text = (typeof chunk.text === 'function' ? chunk.text() : chunk.text) || '';
    if (!text) continue;
    // SDK が累積テキストを返す場合があるため、増分だけを送る
    let delta;
    if ((full === '' || text.startsWith(full)) && text.length >= full.length) {
      delta = text.slice(full.length);
      full = text;
    } else {
      delta = text;
      full += text;
    }
    if (delta) onText(delta);
  }
  return full.trim();
}

/**
 * 1プロバイダーをストリーミングする。
 * onChunk(providerId, delta)。Gemini 以外は OpenAI 互換 API。
 */
async function callProviderStream(providerId, modelId, messages, onChunk, systemContent, images) {
  if (providerId === 'gemini') {
    return callGeminiStream(
      modelId,
      messages,
      (delta) => onChunk('gemini', delta),
      systemContent,
      images
    );
  }
  const client = openAIClient(providerId);
  if (!client) throw new Error(`${providerId} not configured`);
  const system = systemContent || 'You are a helpful assistant in a group chat. Reply concisely in the same language as the user.';
  const tokenLimit = providerId === 'openai'
    ? { max_completion_tokens: 1024 }
    : { max_tokens: 1024 };
  const stream = await client.chat.completions.create({
    model: modelId,
    messages: [{ role: 'system', content: system }, ...messages],
    ...tokenLimit,
    stream: true,
  });
  let full = '';
  for await (const chunk of stream) {
    const delta = chunk.choices?.[0]?.delta?.content || '';
    if (!delta) continue;
    full += delta;
    onChunk(providerId, delta);
  }
  return full.trim();
}

function withTimeout(promise, ms, label) {
  return Promise.race([
    promise,
    new Promise((_, reject) =>
      setTimeout(() => reject(new Error(`${label} timeout after ${ms}ms`)), ms)
    ),
  ]);
}

async function getResponses(userMessage, history) {
  const messages = buildMessages(history);
  const nextMessages = [...messages, { role: 'user', content: userMessage }];

  const timeoutMs = parseInt(process.env.AI_TIMEOUT_MS || '30000', 10); // デフォルト 30 秒

  const [openaiResult, geminiResult] = await Promise.allSettled([
    withTimeout(callProviderStream('openai', config.lowerModel(config.providerById('openai')).id, nextMessages, () => {}, null, []), timeoutMs, 'OpenAI'),
    withTimeout(callProviderStream('gemini', 'gemini-2.5-flash', nextMessages, () => {}, null, []), timeoutMs, 'Gemini'),
  ]);

  const openaiText = openaiResult.status === 'fulfilled' ? openaiResult.value : null;
  const geminiText = geminiResult.status === 'fulfilled' ? geminiResult.value : null;

  if (geminiResult.status === 'rejected') {
    console.error('Gemini error:', geminiResult.reason?.message || geminiResult.reason);
  }
  if (openaiResult.status === 'rejected') {
    console.error('OpenAI error:', openaiResult.reason?.message || openaiResult.reason);
  }

  return [
    { provider: 'openai', content: openaiText, error: openaiResult.status === 'rejected' ? openaiResult.reason?.message : null },
    { provider: 'gemini', content: geminiText, error: geminiResult.status === 'rejected' ? geminiResult.reason?.message : null },
  ];
}

/**
 * 回答が完成した順に onResponse を呼ぶ。遅い方を待たない。
 */
async function getResponsesStreaming(userMessage, history, onResponse) {
  const messages = buildMessages(history);
  const nextMessages = [...messages, { role: 'user', content: userMessage }];
  const timeoutMs = parseInt(process.env.AI_TIMEOUT_MS || '30000', 10);

  const emit = (provider, result) => {
    const content = result.status === 'fulfilled' ? result.value : null;
    const error = result.status === 'rejected' ? (result.reason?.message || String(result.reason)) : null;
    if (error) console.error(`${provider} error:`, error);
    onResponse({ provider, content, error });
  };

  const openaiPromise = withTimeout(callProviderStream('openai', config.lowerModel(config.providerById('openai')).id, nextMessages, () => {}, null, []), timeoutMs, 'OpenAI')
    .then((v) => ({ status: 'fulfilled', value: v }))
    .catch((e) => ({ status: 'rejected', reason: e }))
    .then((r) => emit('openai', r));

  const geminiPromise = withTimeout(callProviderStream('gemini', 'gemini-2.5-flash', nextMessages, () => {}, null, []), timeoutMs, 'Gemini')
    .then((v) => ({ status: 'fulfilled', value: v }))
    .catch((e) => ({ status: 'rejected', reason: e }))
    .then((r) => emit('gemini', r));

  await Promise.all([openaiPromise, geminiPromise]);
}

const DEFAULT_PROVIDERS = ['openai', 'gemini'];

function parseProviders(val) {
  let arr = [];
  if (Array.isArray(val)) arr = val;
  else if (typeof val === 'string') {
    try {
      const parsed = JSON.parse(val);
      if (Array.isArray(parsed)) arr = parsed;
    } catch (_) {}
  }
  const known = new Set(config.registry.map((provider) => provider.id));
  const filtered = arr
    .map((id) => (id === 'xai' ? 'grok' : id === 'anthropic' ? 'claude' : id))
    .filter((id) => known.has(id));
  return filtered.length > 0 ? filtered : DEFAULT_PROVIDERS;
}

async function completeOnce(providerId, modelId, prompt) {
  if (providerId === 'gemini') {
    if (!genAI) throw new Error('Gemini not configured');
    const model = genAI.getGenerativeModel({
      model: modelId,
      generationConfig: { maxOutputTokens: 400 },
    });
    const result = await model.generateContent(prompt);
    return result.response.text().trim();
  }
  const client = openAIClient(providerId);
  if (!client) throw new Error(`${providerId} not configured`);
  const tokenLimit = providerId === 'openai'
    ? { max_completion_tokens: 400 }
    : { max_tokens: 400 };
  const response = await client.chat.completions.create({
    model: modelId,
    messages: [{ role: 'user', content: prompt }],
    ...tokenLimit,
  });
  return (response.choices?.[0]?.message?.content || '').trim();
}

/** いちばん安いモデルの順。失敗したら次のモデル。ユーザーのトークンは消費しない。 */
async function summarizeText(sourceText) {
  const candidates = config.modelsByCost();
  let lastError = null;
  for (const candidate of candidates) {
    try {
      const text = await completeOnce(
        candidate.provider.id,
        candidate.model.id,
        `Summarize this conversation in the user's language. Keep facts, names, and decisions. Be concise.\n\n${sourceText}`
      );
      if (text) return text;
    } catch (err) {
      lastError = err;
      console.error('summary model failed:', candidate.model.id, err?.message || err);
    }
  }
  if (lastError) throw lastError;
  return '';
}

/**
 * リアルタイムストリーミング: チャンクごとに onChunk(provider, delta) を呼ぶ。
 * 各プロバイダー完了時に onDone(provider, fullContent) を呼ぶ。
 * @param {string[]} [providers] - 呼び出すプロバイダー。省略時は両方。
 * @param {string} [profile] - ユーザープロフィール（パーソナライズ）
 * @param {string} [responseStyle] - 返答スタイル（パーソナライズ）
 * @param {{ base64: string, media_type: string }[]} [images] - 添付画像（最大5枚）
 * @param {number} [timeoutMs] - オーバーライド（省略時は AI_TIMEOUT_MS または 30 秒）
 */
async function getResponsesStreamingRealtime(userMessage, history, { selections = [], profile, responseStyle, summary = '', images = [], onChunk, onDone, timeoutMs: timeoutOverride }) {
  const effective = Array.isArray(selections) && selections.length > 0
    ? selections
    : config.defaultSelection();
  // 履歴＋今回のユーザー入力をまとめた messages: [{ role: "user"|"assistant", content: "..." }, ...]
  const messages = buildMessages(history);
  const imageList = Array.isArray(images) ? images.slice(0, 5) : [];
  const lastUserContent = imageList.length > 0
    ? [
        { type: 'text', text: userMessage },
        ...imageList.map((img) => ({ type: 'image_url', image_url: { url: `data:${img.media_type};base64,${img.base64}` } })),
      ]
    : userMessage;
  const nextMessages = [...messages, { role: 'user', content: lastUserContent }];
  const lastMessageImages = imageList.map((img) => ({ base64: img.base64, mimeType: img.media_type }));
  const timeoutMs = timeoutOverride != null && Number.isFinite(timeoutOverride)
    ? Math.max(10000, timeoutOverride)
    : parseInt(process.env.AI_TIMEOUT_MS || '30000', 10);
  let systemContent = buildSystemContent(profile, responseStyle);
  if (summary && String(summary).trim()) {
    systemContent += `\n[Earlier conversation summary: ${String(summary).trim()}]`;
  }

  const tasks = effective.map((selection) => (async () => {
    const providerId = selection.providerId;
    const label = selection.modelName || config.providerById(providerId)?.name || providerId;
    try {
      const full = await withTimeout(
        callProviderStream(providerId, selection.modelId, nextMessages, onChunk, systemContent, lastMessageImages),
        timeoutMs,
        label
      );
      onDone(providerId, full);
    } catch (e) {
      console.error(`${label} error:`, e?.message || e);
      onDone(providerId, null, e?.message || String(e));
    }
  })());
  await Promise.all(tasks);
}

module.exports = { getResponses, getResponsesStreaming, getResponsesStreamingRealtime, parseProviders, buildSystemContent, summarizeText };
