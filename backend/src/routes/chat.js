const express = require('express');
const pdfParse = require('pdf-parse');
const sharp = require('sharp');
const { query } = require('../db');
const { getResponsesStreamingRealtime, parseProviders, summarizeText } = require('../chat');
const config = require('../config');
const { authMiddleware } = require('../auth');
const { isDeveloperRequest } = require('../developer');
const { resolveSelection, consumeTokens, hasPurchased, readDeviceId } = require('../tokens');

const router = express.Router();
router.use(authMiddleware);

router.get('/providers', (req, res) => {
  res.json(config.listProviders());
});

function storedModels(raw) {
  if (!raw || typeof raw !== 'string') return {};
  try {
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
  } catch (_) {
    return {};
  }
}

function roomJson(row) {
  const createdAt = row.created_at instanceof Date ? row.created_at.toISOString() : (row.created_at ?? null);
  const selectedModels = storedModels(row.selected_models);
  const fromModels = Object.keys(selectedModels);
  return {
    id: row.id,
    name: row.name ?? '',
    selected_providers: fromModels.length > 0 ? fromModels : parseProviders(row.selected_providers),
    selected_models: selectedModels,
    created_at: createdAt,
  };
}

async function maybeUpdateSummary(roomId) {
  try {
    const countR = await query('SELECT COUNT(*)::int AS n FROM messages WHERE room_id = $1', [roomId]);
    const total = countR.rows[0]?.n || 0;
    const room = await query(
      'SELECT summary, summary_covered_count FROM rooms WHERE id = $1',
      [roomId]
    );
    let summary = room.rows[0]?.summary || '';
    let covered = room.rows[0]?.summary_covered_count || 0;
    const older = Math.max(0, total - config.recentMessageCount);
    if (older - covered >= config.summaryBatchSize) {
      const batch = await query(
        `SELECT role, content FROM messages WHERE room_id = $1 ORDER BY created_at ASC OFFSET $2 LIMIT $3`,
        [roomId, covered, config.summaryBatchSize]
      );
      const transcript = batch.rows.map((row) => `${row.role}: ${row.content}`).join('\n');
      const source = (summary ? `Previous summary:\n${summary}\n\nNew messages:\n` : '') + transcript;
      const next = await summarizeText(source);
      if (next) {
        covered += batch.rows.length;
        summary = next;
        await query(
          'UPDATE rooms SET summary = $2, summary_covered_count = $3, summary_updated_at = NOW() WHERE id = $1',
          [roomId, summary, covered]
        );
      }
    }
    return summary;
  } catch (err) {
    console.error('summary:', err?.message || err);
    return '';
  }
}

router.get('/rooms', async (req, res) => {
  try {
    let rows;
    try {
      const r = await query(
        `SELECT r.id, r.name, COALESCE(r.selected_providers, '["openai","gemini"]') AS selected_providers, COALESCE(r.selected_models, '') AS selected_models, r.created_at
         FROM rooms r
         WHERE r.user_id = $1
         ORDER BY (SELECT MAX(m.created_at) FROM messages m WHERE m.room_id = r.id) DESC NULLS LAST, r.created_at DESC`,
        [req.userId]
      );
      rows = r.rows;
    } catch (err) {
      if (err?.code !== '42703') throw err;
      const r = await query(
        `SELECT r.id, r.name, r.created_at
         FROM rooms r
         WHERE r.user_id = $1
         ORDER BY (SELECT MAX(m.created_at) FROM messages m WHERE m.room_id = r.id) DESC NULLS LAST, r.created_at DESC`,
        [req.userId]
      );
      rows = r.rows;
    }
    res.json({ rooms: rows.map(roomJson) });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to list rooms' });
  }
});

/** メッセージ検索: 自分のルーム内の content を ILIKE で検索。q は1文字以上。最大50件。 */
function escapeIlikePattern(s) {
  if (typeof s !== 'string') return '';
  return s.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');
}

router.get('/search', async (req, res) => {
  try {
    const q = typeof req.query?.q === 'string' ? req.query.q.trim() : '';
    if (q.length === 0) {
      return res.json({ results: [] });
    }
    const pattern = '%' + escapeIlikePattern(q) + '%';
    const limit = 50;
    const r = await query(
      `SELECT m.id AS message_id, m.room_id, m.role, m.provider, m.content, m.created_at, r.name AS room_name
       FROM messages m
       INNER JOIN rooms r ON r.id = m.room_id AND r.user_id = $1
       WHERE m.content ILIKE $2
       ORDER BY m.created_at DESC
       LIMIT $3`,
      [req.userId, pattern, limit]
    );
    const results = r.rows.map((row) => ({
      message_id: row.message_id,
      room_id: row.room_id,
      room_name: row.room_name ?? '',
      role: row.role,
      provider: row.provider,
      content: row.content,
      created_at: row.created_at == null ? null : (row.created_at instanceof Date ? row.created_at.toISOString() : String(row.created_at)),
    }));
    res.json({ results });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to search messages' });
  }
});

router.post('/rooms', async (req, res) => {
  try {
    const name = typeof req.body?.name === 'string' ? req.body.name.trim() : '';
    let row;
    try {
      const r = await query(
        'INSERT INTO rooms (user_id, name) VALUES ($1, $2) RETURNING id, name, COALESCE(selected_providers, \'["openai","gemini"]\') AS selected_providers, COALESCE(selected_models, \'\') AS selected_models, created_at',
        [req.userId, name || '']
      );
      row = r.rows[0];
    } catch (err) {
      // 古いDBに selected_providers 列が無い場合でもルーム作成自体は通す
      if (err?.code !== '42703') throw err;
      const r = await query(
        'INSERT INTO rooms (user_id, name) VALUES ($1, $2) RETURNING id, name, created_at',
        [req.userId, name || '']
      );
      row = r.rows[0];
    }
    const createdAt = row.created_at instanceof Date ? row.created_at.toISOString() : row.created_at;
    res.status(201).json({
      id: row.id,
      name: row.name ?? '',
      selected_providers: parseProviders(row.selected_providers),
      created_at: createdAt ?? null,
    });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to create room' });
  }
});

router.patch('/rooms/:roomId', async (req, res) => {
  try {
    const { roomId } = req.params;
    const name = typeof req.body?.name === 'string' ? req.body.name.trim() : undefined;
    const selectedProviders = req.body?.selected_providers;
    const check = await query(
      'SELECT id FROM rooms WHERE id = $1 AND user_id = $2',
      [roomId, req.userId]
    );
    if (check.rows.length === 0) return res.status(404).json({ error: 'Room not found' });

    const updates = [];
    const values = [];
    let idx = 1;
    if (name !== undefined) {
      updates.push(`name = $${idx++}`);
      values.push(name);
    }
    const selectedModels = req.body?.selected_models;
    if (selectedModels !== undefined) {
      const developer = await isDeveloperRequest(req);
      const purchased = developer || await hasPurchased(req.userId);
      const selection = resolveSelection(selectedModels, { hasPurchased: purchased, developer });
      const map = {};
      for (const item of selection) map[item.providerId] = item.modelId;
      updates.push(`selected_models = $${idx++}`);
      values.push(JSON.stringify(map));
      updates.push(`selected_providers = $${idx++}`);
      values.push(JSON.stringify(selection.map((item) => item.providerId)));
    } else if (selectedProviders !== undefined) {
      const arr = Array.isArray(selectedProviders)
        ? selectedProviders
        : parseProviders(selectedProviders);
      const developer = await isDeveloperRequest(req);
      const purchased = developer || await hasPurchased(req.userId);
      const selection = resolveSelection(arr, { hasPurchased: purchased, developer });
      const map = {};
      for (const item of selection) map[item.providerId] = item.modelId;
      updates.push(`selected_models = $${idx++}`);
      values.push(JSON.stringify(map));
      updates.push(`selected_providers = $${idx++}`);
      values.push(JSON.stringify(selection.map((item) => item.providerId)));
    }
    if (updates.length === 0) {
      const r = await query('SELECT id, name, COALESCE(selected_providers, \'["openai","gemini"]\') AS selected_providers, COALESCE(selected_models, \'\') AS selected_models, created_at FROM rooms WHERE id = $1', [roomId]);
      const row = r.rows[0];
      return res.json(roomJson(row));
    }
    values.push(roomId);
    const r = await query(
      `UPDATE rooms SET ${updates.join(', ')} WHERE id = $${idx} RETURNING id, name, COALESCE(selected_providers, '["openai","gemini"]') AS selected_providers, COALESCE(selected_models, '') AS selected_models, created_at`,
      values
    );
    const row = r.rows[0];
    res.json(roomJson(row));
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to update room' });
  }
});

router.delete('/rooms/:roomId', async (req, res) => {
  try {
    const { roomId } = req.params;
    const r = await query(
      'DELETE FROM rooms WHERE id = $1 AND user_id = $2 RETURNING id',
      [roomId, req.userId]
    );
    if (r.rowCount === 0) return res.status(404).json({ error: 'Room not found' });
    res.status(204).send();
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to delete room' });
  }
});

router.get('/rooms/:roomId/messages', async (req, res) => {
  try {
    const { roomId } = req.params;
    const check = await query(
      'SELECT id FROM rooms WHERE id = $1 AND user_id = $2',
      [roomId, req.userId]
    );
    if (check.rows.length === 0) return res.status(404).json({ error: 'Room not found' });

    const r = await query(
      'SELECT id, role, provider, content, expanded_from_id, attachments, created_at FROM messages WHERE room_id = $1 ORDER BY created_at ASC',
      [roomId]
    );
    const messages = [];
    for (const row of r.rows) {
      try {
        let attachments = [];
        const raw = row.attachments;
        if (Array.isArray(raw) && raw.length > 0) {
          attachments = raw
            .filter((a) => a && (a.base64 != null || a.image_base64 != null))
            .map((a) => {
              const out = {
                base64: String(a.base64 ?? a.image_base64 ?? ''),
                media_type: String(a.media_type ?? a.mediaType ?? a.media_type ?? 'image/jpeg'),
              };
              if (a.filename != null && String(a.filename).trim()) out.filename = String(a.filename).trim();
              return out;
            });
        }
        const createdAt = row.created_at == null
          ? null
          : (row.created_at instanceof Date ? row.created_at.toISOString() : String(row.created_at));
        messages.push({
          id: String(row.id ?? ''),
          role: String(row.role ?? 'user'),
          provider: row.provider != null ? String(row.provider) : null,
          content: String(row.content ?? ''),
          expanded_from_id: row.expanded_from_id != null ? String(row.expanded_from_id) : null,
          created_at: createdAt,
          attachments,
        });
      } catch (err) {
        console.error('Message row map error:', err?.message, 'row id:', row?.id);
      }
    }
    res.json({ messages });
  } catch (err) {
    console.error(err);
    res.status(500).json({ error: 'Failed to get messages' });
  }
});

// プロキシ/Node のバッファを超えるよう、chunk 送信後にパディングを足して送信を促す（同時に届く現象の緩和）
const SSE_CHUNK_PADDING = 4096;

function classifyApiError(error) {
  const text = String(error?.message || error || '');
  console.error('provider error:', text);
  if (/timeout|timed out|etimedout|deadline exceeded/i.test(text)) return 'E01';
  if (/rate limit|too many requests|\b429\b|resource exhausted|resource_exhausted/i.test(text)) return 'E02';
  if (/api[_ ]?key|invalid[_ ]?key|incorrect api key|unauthorized|\b401\b|authentication|permission denied|x-api-key/i.test(text)) return 'E05';
  if (/payment required|prepayment credits|credits are depleted|billing|quota|depleted|not available|unavailable|no longer available|disabled|invalid model|model_not_found|\b404\b|not found/i.test(text)) return 'E03';
  return 'E99';
}

function providerErrorEvent(provider, error) {
  const event = { errorCode: classifyApiError(error) };
  if (provider) event.provider = provider;
  return event;
}

function sendSSE(res, event, data) {
  res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
  if (typeof res.flush === 'function') res.flush();
  if (event === 'chunk') {
    res.write(': ' + ' '.repeat(Math.max(0, SSE_CHUNK_PADDING - 2)) + '\n\n');
    if (typeof res.flush === 'function') res.flush();
  }
}

const MAX_ATTACHMENT_BASE64_LENGTH = 6 * 1024 * 1024; // ~4.5MB raw 想定（1枚あたり）
const MAX_ATTACHMENTS = 5;
const ALLOWED_IMAGE_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'image/heic'];
const AI_IMAGE_MAX_SIDE = 384;
const AI_IMAGE_JPEG_QUALITY = 50;
const MAX_FILE_BASE64_LENGTH = 2 * 1024 * 1024; // ファイル1つあたり約1.5MB想定
const MAX_FILES = 3;
const ALLOWED_FILE_TYPES = ['application/pdf', 'text/plain'];

function parseFiles(body) {
  const raw = body.files;
  if (!Array.isArray(raw) || raw.length === 0) return [];
  const list = [];
  for (let i = 0; i < Math.min(raw.length, MAX_FILES); i++) {
    const f = raw[i];
    const mt = (f && f.media_type) ? String(f.media_type).toLowerCase().trim() : null;
    const b64 = (f && f.content_base64) ? String(f.content_base64).trim() : null;
    const name = (f && f.filename && typeof f.filename === 'string') ? String(f.filename).trim() : `file_${i}`;
    if (mt && ALLOWED_FILE_TYPES.includes(mt) && b64 && b64.length > 0 && b64.length <= MAX_FILE_BASE64_LENGTH) {
      list.push({ base64: b64, media_type: mt, filename: name || `file_${i}` });
    }
  }
  return list;
}

async function buildFileTextSuffix(files) {
  if (!Array.isArray(files) || files.length === 0) return '';
  const parts = [];
  for (const f of files) {
    if (f.media_type === 'text/plain') {
      try {
        const text = Buffer.from(f.base64, 'base64').toString('utf8');
        parts.push(`\n\n[File: ${f.filename}]\n${text}`);
      } catch (_) {
        parts.push(`\n\n[File: ${f.filename}]\n(could not decode)`);
      }
    } else if (f.media_type === 'application/pdf') {
      try {
        const buf = Buffer.from(f.base64, 'base64');
        const data = await pdfParse(buf);
        let text = (data && data.text && data.text.trim()) ? data.text.trim() : '';
        // 写真の解像度制限と同様に「AIに渡す量」を抑える。全ページは解析するが送信は先頭N文字までで応答を軽くする
        const maxChars = 40000;
        if (text.length > maxChars) text = text.slice(0, maxChars) + '\n\n(続きは省略しました)';
        parts.push(text ? `\n\n[PDF: ${f.filename}]\n${text}` : `\n\n[PDF: ${f.filename}]\n(テキストを抽出できませんでした)`);
      } catch (err) {
        console.error('PDF parse error:', err?.message);
        parts.push(`\n\n[PDF: ${f.filename}]\n(読み取りに失敗しました)`);
      }
    }
  }
  return parts.join('');
}

function textForModel(text, hasImages) {
  const trimmed = String(text || '').trim();
  if (trimmed) return trimmed;
  return hasImages ? '（写真）' : '';
}

function parseAttachments(body) {
  const { attachments: attachmentsRaw, image_base64: imageBase64Raw, image_media_type: imageMediaTypeRaw } = body;
  if (Array.isArray(attachmentsRaw) && attachmentsRaw.length > 0) {
    const list = [];
    for (let i = 0; i < Math.min(attachmentsRaw.length, MAX_ATTACHMENTS); i++) {
      const a = attachmentsRaw[i];
      const mt = (a && a.image_media_type) ? String(a.image_media_type).toLowerCase().trim() : null;
      const b64 = (a && a.image_base64) ? String(a.image_base64).replace(/^data:image\/\w+;base64,/, '').trim() : null;
      if (mt && ALLOWED_IMAGE_TYPES.includes(mt) && b64 && b64.length > 0 && b64.length <= MAX_ATTACHMENT_BASE64_LENGTH) {
        list.push({ base64: b64, media_type: mt });
      }
    }
    return list;
  }
  if (imageBase64Raw != null && imageMediaTypeRaw != null) {
    const mt = String(imageMediaTypeRaw).toLowerCase().trim();
    if (ALLOWED_IMAGE_TYPES.includes(mt)) {
      const b64 = String(imageBase64Raw).replace(/^data:image\/\w+;base64,/, '').trim();
      if (b64 && b64.length <= MAX_ATTACHMENT_BASE64_LENGTH) {
        return [{ base64: b64, media_type: mt }];
      }
    }
  }
  return [];
}

/** 画像を AI 送信用にリサイズ（長辺 512px・JPEG）。軽量化で応答を短くする。失敗時は元のまま返す。 */
async function resizeImagesForAI(attachments) {
  if (!Array.isArray(attachments) || attachments.length === 0) return attachments;
  const out = [];
  for (const a of attachments) {
    if (!a || !a.base64 || !ALLOWED_IMAGE_TYPES.includes((a.media_type || '').toLowerCase())) {
      out.push(a);
      continue;
    }
    try {
      const buf = Buffer.from(a.base64, 'base64');
      const resized = await sharp(buf)
        .resize(AI_IMAGE_MAX_SIDE, AI_IMAGE_MAX_SIDE, { fit: 'inside', withoutEnlargement: true })
        .jpeg({ quality: AI_IMAGE_JPEG_QUALITY })
        .toBuffer();
      out.push({ base64: resized.toString('base64'), media_type: 'image/jpeg' });
    } catch (err) {
      console.warn('resizeImagesForAI skip:', err?.message);
      out.push(a);
    }
  }
  return out;
}

router.post('/rooms/:roomId/messages', async (req, res) => {
  let heartbeatId = null;
  try {
    const { roomId } = req.params;
    const { content, providers: bodyProviders } = req.body;
    const attachmentsList = parseAttachments(req.body);
    const fileList = parseFiles(req.body);
    const mergedAttachments = [
      ...attachmentsList.map((a) => ({ base64: a.base64, media_type: a.media_type })),
      ...fileList.map((f) => ({ base64: f.base64, media_type: f.media_type, filename: f.filename })),
    ];
    const rawContent = typeof content === 'string' ? content.trim() : '';
    if (!rawContent && mergedAttachments.length === 0) {
      return res.status(400).json({ error: 'content required' });
    }

    const roomCheck = await query(
      `SELECT id, COALESCE(selected_providers, '["openai","gemini"]') AS selected_providers,
              COALESCE(selected_models, '') AS selected_models
       FROM rooms WHERE id = $1 AND user_id = $2`,
      [roomId, req.userId]
    );
    if (roomCheck.rows.length === 0) return res.status(404).json({ error: 'Room not found' });

    const developer = await isDeveloperRequest(req);
    const purchased = developer || await hasPurchased(req.userId);
    const explicit = req.body?.models
      || (Array.isArray(bodyProviders) && bodyProviders.length > 0 ? bodyProviders : null);
    const stored = storedModels(roomCheck.rows[0].selected_models);
    const requested = explicit || (Object.keys(stored).length > 0 ? stored : parseProviders(roomCheck.rows[0].selected_providers));
    let selection;
    try {
      selection = resolveSelection(requested, { hasPurchased: purchased, developer });
    } catch (err) {
      if (err.code === 'MODEL_REQUIRES_PURCHASE') {
        return res.status(403).json({ code: err.code });
      }
      throw err;
    }

    if (!developer) {
      const attachmentTokens = mergedAttachments.length > 0 ? config.ATTACHMENT_SEND_TOKENS : 0;
      const tokens = selection.reduce((sum, item) => sum + item.tokens, 0) + attachmentTokens;
      try {
        await consumeTokens({
          userId: req.userId,
          deviceId: readDeviceId(req),
          tokens,
        });
      } catch (err) {
        if (err.code === 'INSUFFICIENT_TOKENS') {
          return res.status(403).json({ errorCode: 'E04', code: 'INSUFFICIENT_TOKENS' });
        }
        throw err;
      }
    }

    const historyLimit = Math.max(0, config.recentMessageCount - 1);
    const hist = await query(
      `SELECT role, provider, content FROM (
        SELECT role, provider, content, created_at FROM messages
        WHERE room_id = $1
        ORDER BY created_at DESC
        LIMIT $2
      ) AS recent ORDER BY created_at ASC`,
      [roomId, historyLimit]
    );
    const history = hist.rows.map((row) => ({
      role: row.role,
      content: String(row.content ?? '').trim() || '(なし)',
    }));

    let profile = '';
    let responseStyle = '';
    const prefs = await query('SELECT profile, response_style FROM user_preferences WHERE user_id = $1', [req.userId]);
    if (prefs.rows.length > 0) {
      profile = prefs.rows[0].profile || '';
      responseStyle = prefs.rows[0].response_style || '';
    }

    const attachmentsJson = mergedAttachments.length > 0 ? JSON.stringify(mergedAttachments) : null;
    const insertResult = await query(
      'INSERT INTO messages (room_id, role, content, attachments) VALUES ($1, $2, $3, $4::jsonb) RETURNING id, role, content, attachments, created_at',
      [roomId, 'user', rawContent, attachmentsJson]
    );
    const userMessageRow = insertResult.rows[0];
    const attachmentsForClient = userMessageRow.attachments || [];

    if (req.body.prepare_only === true) {
      return res.json({
        user_message: {
          id: userMessageRow.id,
          content: userMessageRow.content,
          attachments: Array.isArray(attachmentsForClient) ? attachmentsForClient : [],
          created_at: userMessageRow.created_at,
        },
      });
    }

    res.setHeader('Content-Type', 'text/event-stream');
    res.setHeader('Cache-Control', 'no-cache');
    res.setHeader('Connection', 'keep-alive');
    res.setHeader('X-Accel-Buffering', 'no');
    res.flushHeaders();

    // プロキシのバッファリング対策: 先頭にパディングを送って即フラッシュさせる
    res.write(': ' + ' '.repeat(2046) + '\n\n');

    sendSSE(res, 'user', {
      id: userMessageRow.id,
      content: userMessageRow.content,
      attachments: Array.isArray(attachmentsForClient) ? attachmentsForClient : [],
      created_at: userMessageRow.created_at,
    });

    // ファイル・画像処理中に接続が切れないようハートビート（コメント行を定期送信）
    heartbeatId = setInterval(() => {
      try {
        res.write(': \n\n');
        if (typeof res.flush === 'function') res.flush();
      } catch (_) {}
    }, 12000);

    const contentForAI = textForModel(rawContent + (await buildFileTextSuffix(fileList)), attachmentsList.length > 0);
    const hasAttachments = attachmentsList.length > 0 || fileList.length > 0;
    const imagesForAI = await resizeImagesForAI(attachmentsList);
    const summary = await maybeUpdateSummary(roomId);
    await getResponsesStreamingRealtime(contentForAI, history, {
      selections: selection,
      summary,
      profile,
      responseStyle,
      images: imagesForAI,
      timeoutMs: hasAttachments ? 90000 : undefined,
      onChunk: (provider, delta) => {
        clearInterval(heartbeatId);
        sendSSE(res, 'chunk', { provider, delta });
      },
      onDone: async (provider, content, error) => {
        if (error) {
          sendSSE(res, 'error', providerErrorEvent(provider, error));
          return;
        }
        if (content) {
          const q = await query(
            'INSERT INTO messages (room_id, role, provider, content, expanded_from_id) VALUES ($1, $2, $3, $4, NULL) RETURNING id, role, provider, content, expanded_from_id, created_at',
            [roomId, 'assistant', provider, content]
          );
          sendSSE(res, 'message', q.rows[0]);
        }
      },
    });

    clearInterval(heartbeatId);
    sendSSE(res, 'done', {});
    res.end();
  } catch (err) {
    console.error(err);
    if (heartbeatId) clearInterval(heartbeatId);
    if (!res.headersSent) {
      res.status(500).json({ error: 'Failed to send message' });
    } else {
      sendSSE(res, 'error', providerErrorEvent(null, err));
      sendSSE(res, 'done', {}); // クライアントが loadMessages できるよう必ず送る
      res.end();
    }
  }
});

/** 1プロバイダー専用ストリーム（接続を分けてプロキシのバッファを避け、完了順に届ける） */
router.get('/rooms/:roomId/messages/stream', async (req, res) => {
  try {
    const { roomId } = req.params;
    const messageId = req.query.message_id;
    const provider = (req.query.provider || '').toLowerCase();
    const developer = await isDeveloperRequest(req);
    const purchased = developer || await hasPurchased(req.userId);
    let selection;
    try {
      selection = resolveSelection(
        [{ providerId: provider, modelId: req.query.model || null }],
        { hasPurchased: purchased, developer }
      );
    } catch (err) {
      if (err.code === 'MODEL_REQUIRES_PURCHASE') {
        return res.status(403).json({ code: err.code });
      }
      throw err;
    }
    if (!messageId || typeof messageId !== 'string' || selection[0].providerId !== (provider === 'xai' ? 'grok' : provider === 'anthropic' ? 'claude' : provider)) {
      return res.status(400).json({ error: 'message_id and a valid provider are required' });
    }

    const roomCheck = await query(
      'SELECT id, user_id FROM rooms WHERE id = $1 AND user_id = $2',
      [roomId, req.userId]
    );
    if (roomCheck.rows.length === 0) return res.status(404).json({ error: 'Room not found' });

    const msgRows = await query(
      'SELECT id, room_id, role, content, attachments, created_at FROM messages WHERE id = $1 AND room_id = $2 AND role = $3',
      [messageId, roomId, 'user']
    );
    if (msgRows.rows.length === 0) return res.status(404).json({ error: 'Message not found' });
    const msg = msgRows.rows[0];

    // 対象ユーザーメッセージより前の直近 N 件（config.chatHistoryLimit）
    const historyLimit = Math.max(0, config.recentMessageCount - 1);
    const hist = await query(
      `SELECT role, content FROM (
        SELECT role, content, created_at FROM messages
        WHERE room_id = $1 AND created_at < $2
        ORDER BY created_at DESC
        LIMIT $3
      ) AS recent ORDER BY created_at ASC`,
      [roomId, msg.created_at, historyLimit]
    );
    const history = hist.rows.map((r) => ({
      role: r.role,
      content: String(r.content ?? '').trim() || '(なし)',
    }));

    const rawAttachments = msg.attachments || [];
    const imageList = Array.isArray(rawAttachments)
      ? rawAttachments.filter((a) => a && a.media_type && ALLOWED_IMAGE_TYPES.includes(String(a.media_type).toLowerCase()))
          .map((a) => ({ base64: a.base64, media_type: a.media_type }))
      : [];
    const fileList = Array.isArray(rawAttachments)
      ? rawAttachments.filter((a) => a && a.media_type && ALLOWED_FILE_TYPES.includes(String(a.media_type).toLowerCase()))
          .map((a) => ({ base64: a.base64, media_type: a.media_type, filename: a.filename || 'file' }))
      : [];

    const contentForAI = textForModel((msg.content || '').trim() + (await buildFileTextSuffix(fileList)), imageList.length > 0);
    const imagesForAI = await resizeImagesForAI(imageList);

    let profile = '';
    let responseStyle = '';
    const prefs = await query('SELECT profile, response_style FROM user_preferences WHERE user_id = $1', [req.userId]);
    if (prefs.rows.length > 0) {
      profile = prefs.rows[0].profile || '';
      responseStyle = prefs.rows[0].response_style || '';
    }

    res.setHeader('Content-Type', 'text/event-stream');
    res.setHeader('Cache-Control', 'no-cache');
    res.setHeader('Connection', 'keep-alive');
    res.setHeader('X-Accel-Buffering', 'no');
    res.flushHeaders();
    res.write(': ' + ' '.repeat(2046) + '\n\n');

    const hasAttachments = imageList.length > 0 || fileList.length > 0;
    await getResponsesStreamingRealtime(contentForAI, history, {
      selections: selection,
      profile,
      responseStyle,
      images: imagesForAI,
      timeoutMs: hasAttachments ? 90000 : undefined,
      onChunk: (p, delta) => {
        sendSSE(res, 'chunk', { provider: p, delta });
      },
      onDone: async (p, content, error) => {
        if (error) {
          sendSSE(res, 'error', providerErrorEvent(p, error));
          return;
        }
        if (content) {
          const q = await query(
            'INSERT INTO messages (room_id, role, provider, content, expanded_from_id) VALUES ($1, $2, $3, $4, NULL) RETURNING id, role, provider, content, expanded_from_id, created_at',
            [roomId, 'assistant', p, content]
          );
          sendSSE(res, 'message', q.rows[0]);
        }
      },
    });

    sendSSE(res, 'done', {});
    res.end();
  } catch (err) {
    console.error(err);
    if (!res.headersSent) {
      res.status(500).json({ error: 'Failed to send message' });
    } else {
      sendSSE(res, 'error', providerErrorEvent(null, err));
      res.end();
    }
  }
});


module.exports = router;
