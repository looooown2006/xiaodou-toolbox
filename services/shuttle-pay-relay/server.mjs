import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ALLOWED_HOSTS = [
  'pay.bucm.edu.cn',
  'zhhq.bucm.edu.cn',
  'pay.weixin.qq.com',
  'payapp.weixin.qq.com',
  'tenpay.com',
  'weixin.qq.com'
];

const MAX_BODY_BYTES = 32768;
const MAX_URL_LENGTH = 4096;
const TOKEN_PATTERN = /^\/pay\/([A-Za-z0-9_-]{20,64})\/?$/;

export function loadDotEnv(envPath) {
  if (!fs.existsSync(envPath)) return;
  const raw = fs.readFileSync(envPath, 'utf8');
  for (const line of raw.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    const eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    const key = trimmed.slice(0, eq).trim();
    let value = trimmed.slice(eq + 1).trim();
    if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) {
      value = value.slice(1, -1);
    }
    if (key && process.env[key] === undefined) {
      process.env[key] = value;
    }
  }
}

export function isTrustedPaymentUrl(raw) {
  if (typeof raw !== 'string' || !raw || raw.length > MAX_URL_LENGTH) return false;
  if (/[\u0000-\u0020\u007f]/.test(raw)) return false;
  try {
    const u = new URL(raw);
    if (u.protocol !== 'https:' || u.username || u.password || (u.port && u.port !== '443')) return false;
    const host = u.hostname.toLowerCase();
    return ALLOWED_HOSTS.some((h) => host === h || host.endsWith(`.${h}`));
  } catch {
    return false;
  }
}

export function normalizeFormData(formData) {
  if (formData == null) return { ok: true, value: null };
  if (typeof formData !== 'object' || Array.isArray(formData)) return { ok: false, value: null };
  if (
    typeof formData.partnerid !== 'string' ||
    typeof formData.jsonData !== 'string' ||
    typeof formData.sign !== 'string'
  ) {
    return { ok: false, value: null };
  }
  if (!formData.partnerid.trim() || !formData.jsonData.trim() || !formData.sign.trim()) {
    return { ok: false, value: null };
  }
  return {
    ok: true,
    value: {
      partnerid: formData.partnerid,
      jsonData: formData.jsonData,
      sign: formData.sign
    }
  };
}

export function normalizePublicBaseUrl(raw) {
  const trimmed = String(raw || '').trim().replace(/\/+$/, '');
  if (!trimmed) return '';
  try {
    const u = new URL(trimmed);
    if (u.protocol !== 'https:' || !u.hostname || u.username || u.password) return '';
    return u.origin;
  } catch {
    return '';
  }
}

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;'
  }[c]));
}

function pageHtml(title, body) {
  return `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><title>${escapeHtml(title)}</title><style>:root{color-scheme:light dark;--bg:#f5f6f8;--card:#fff;--fg:#111827;--muted:#6b7280;--border:#e5e7eb;--btn:#07c160;--btn-active:#06ad56}@media(prefers-color-scheme:dark){:root{--bg:#0f1115;--card:#181b20;--fg:#f3f4f6;--muted:#9ca3af;--border:#2b303a}}*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;padding:20px;background:var(--bg);color:var(--fg);font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}main{width:100%;max-width:420px;background:var(--card);border:1px solid var(--border);border-radius:16px;padding:28px 22px;text-align:center}h2{margin:0 0 10px;font-size:20px;line-height:1.35}p{margin:0 0 22px;font-size:14px;line-height:1.6;color:var(--muted)}p:last-child{margin-bottom:0}button{width:100%;padding:14px 16px;font-size:17px;font-weight:600;background:var(--btn);color:#fff;border:0;border-radius:10px;cursor:pointer;-webkit-tap-highlight-color:transparent}button:active{background:var(--btn-active)}button:disabled{opacity:.65;cursor:default}</style><main>${body}</main>`;
}

function constantTimeEqual(a, b) {
  const ha = crypto.createHash('sha256').update(a).digest();
  const hb = crypto.createHash('sha256').update(b).digest();
  return crypto.timingSafeEqual(ha, hb);
}

function isAuthorized(req, secret) {
  if (!secret) return false;
  const auth = String(req.headers.authorization || '').trim();
  const match = auth.match(/^Bearer\s+(.+)$/i);
  if (!match) return false;
  const token = match[1].trim();
  if (!token) return false;
  return constantTimeEqual(token, secret);
}

function readBodyWithLimit(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const contentLength = Number(req.headers['content-length']);
    if (Number.isFinite(contentLength) && contentLength > maxBytes) {
      resolve({ tooLarge: true, text: '' });
      req.resume();
      return;
    }
    const chunks = [];
    let total = 0;
    let settled = false;
    req.on('data', (chunk) => {
      if (settled) return;
      total += chunk.length;
      if (total > maxBytes) {
        settled = true;
        resolve({ tooLarge: true, text: '' });
        req.resume();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (settled) return;
      settled = true;
      resolve({ tooLarge: false, text: Buffer.concat(chunks, total).toString('utf8') });
    });
    req.on('error', (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    });
  });
}

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff'
  });
  res.end(body);
}

function sendHtml(res, status, html, extraHeaders = {}, headOnly = false) {
  const buf = Buffer.from(html, 'utf8');
  res.writeHead(status, {
    'content-type': 'text/html; charset=utf-8',
    'content-length': headOnly ? 0 : buf.length,
    'cache-control': 'no-store',
    'referrer-policy': 'no-referrer',
    'x-content-type-options': 'nosniff',
    'x-frame-options': 'DENY',
    ...extraHeaders
  });
  res.end(headOnly ? undefined : buf);
}

function resolvePublicOrigin(req, configuredOrigin) {
  if (configuredOrigin) return configuredOrigin;
  const rawHost = String(req.headers['x-forwarded-host'] || req.headers.host || '').split(',')[0].trim();
  if (!rawHost || /[\s/@\\]/.test(rawHost)) return '';
  try {
    const u = new URL(`https://${rawHost}`);
    return u.origin;
  } catch {
    return '';
  }
}

export function createRelayServer(options = {}) {
  const secret = String(options.secret ?? process.env.RELAY_SECRET ?? '').trim();
  const publicBaseUrl = normalizePublicBaseUrl(options.publicBaseUrl ?? process.env.PUBLIC_BASE_URL ?? '');
  const ttlRaw = Number(options.ttlSeconds ?? process.env.TTL_SECONDS ?? 600);
  const ttlSeconds = Number.isFinite(ttlRaw) ? Math.min(1800, Math.max(1, Math.floor(ttlRaw))) : 600;
  const maxEntriesRaw = Number(options.maxEntries ?? process.env.MAX_ENTRIES ?? 2000);
  const maxEntries = Number.isFinite(maxEntriesRaw) ? Math.min(20000, Math.max(50, Math.floor(maxEntriesRaw))) : 2000;
  const nowFn = options.now ?? (() => Date.now());

  const store = new Map();
  const startedAt = Date.now();

  function pruneExpired(now = nowFn()) {
    for (const [k, v] of store.entries()) {
      if (v.expiresAt <= now) store.delete(k);
    }
  }

  function evictOverflow() {
    while (store.size >= maxEntries) {
      const oldestKey = store.keys().next().value;
      if (oldestKey === undefined) break;
      store.delete(oldestKey);
    }
  }

  const cleanupTimer = setInterval(() => pruneExpired(), 60_000);
  cleanupTimer.unref();

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://localhost');
      const method = (req.method || 'GET').toUpperCase();

      if (method === 'GET' && url.pathname === '/health') {
        pruneExpired();
        return sendJson(res, 200, {
          ok: true,
          storage: 'memory',
          activeTokens: store.size,
          authConfigured: Boolean(secret),
          publicBaseUrlConfigured: Boolean(publicBaseUrl),
          uptimeSec: Math.floor((Date.now() - startedAt) / 1000)
        });
      }

      if (method === 'POST' && url.pathname === '/ping') {
        if (!isAuthorized(req, secret)) {
          return sendJson(res, 401, { ok: false, error: 'unauthorized' });
        }
        return sendJson(res, 200, { ok: true });
      }

      if (method === 'POST' && url.pathname === '/create') {
        if (!isAuthorized(req, secret)) {
          return sendJson(res, 401, { ok: false, error: 'unauthorized' });
        }
        const { tooLarge, text } = await readBodyWithLimit(req, MAX_BODY_BYTES);
        if (tooLarge) {
          return sendJson(res, 413, { ok: false, error: 'payload too large' });
        }
        let payload;
        try {
          payload = JSON.parse(text);
        } catch {
          return sendJson(res, 400, { ok: false, error: 'invalid json' });
        }
        if (!payload || typeof payload !== 'object' || Array.isArray(payload) || !isTrustedPaymentUrl(payload.paymentUrl)) {
          return sendJson(res, 400, { ok: false, error: 'untrusted paymentUrl' });
        }
        const form = normalizeFormData(payload.formData);
        if (!form.ok) {
          return sendJson(res, 400, { ok: false, error: 'invalid formData' });
        }
        const origin = resolvePublicOrigin(req, publicBaseUrl);
        if (!origin) {
          return sendJson(res, 500, { ok: false, error: 'missing PUBLIC_BASE_URL or Host header' });
        }

        const now = nowFn();
        pruneExpired(now);
        evictOverflow();

        const token = crypto.randomBytes(24).toString('base64url');
        store.set(token, {
          paymentUrl: payload.paymentUrl,
          formData: form.value,
          expiresAt: now + ttlSeconds * 1000
        });
        return sendJson(res, 200, {
          ok: true,
          url: `${origin}/pay/${token}`,
          expiresIn: ttlSeconds
        });
      }

      const match = url.pathname.match(TOKEN_PATTERN);
      if (match) {
        if (method !== 'GET' && method !== 'HEAD' && method !== 'POST') {
          return sendHtml(
            res,
            405,
            pageHtml('不支持的请求方式', '<h2>请求方式不受支持</h2><p>请直接点击支付交接链接打开。</p>'),
            { allow: 'GET, HEAD, POST' }
          );
        }
        const token = match[1];
        const now = nowFn();
        const record = store.get(token);
        if (!record || record.expiresAt <= now) {
          if (record) store.delete(token);
          return sendHtml(
            res,
            410,
            pageHtml('支付链接已失效', '<h2>支付链接已过期或已使用</h2><p>请返回北中医工作台重新生成。</p>'),
            {},
            method === 'HEAD'
          );
        }
        if (method === 'HEAD') {
          return sendHtml(res, 200, '', {}, true);
        }
        if (method === 'GET') {
          return sendHtml(
            res,
            200,
            pageHtml(
              '微信支付交接',
              `<h2>官方微信支付交接</h2><p>请在微信内点击下方按钮前往官方收银台，付款由你本人完成。</p><form method="post" action="/pay/${token}" onsubmit="var b=this.querySelector('button');if(b.disabled)return false;b.disabled=true;b.textContent='正在打开官方支付…';"><button type="submit">继续到官方微信支付</button></form>`
            )
          );
        }

        // Atomic single-use consume on POST.
        store.delete(token);
        const action = escapeHtml(record.paymentUrl);
        if (record.formData) {
          return sendHtml(
            res,
            200,
            pageHtml(
              '打开官方支付',
              `<p>正在打开官方支付页…</p><form id="f" method="post" action="${action}"><input type="hidden" name="partnerid" value="${escapeHtml(record.formData.partnerid)}"><input type="hidden" name="jsonData" value="${escapeHtml(record.formData.jsonData)}"><input type="hidden" name="sign" value="${escapeHtml(record.formData.sign)}"><noscript><button type="submit">继续前往官方支付页</button></noscript></form><script>document.getElementById('f').submit();</script>`
            )
          );
        }
        return sendHtml(
          res,
          200,
          `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><meta http-equiv="refresh" content="0;url=${action}"><title>打开官方支付</title><p><a href="${action}">继续前往官方支付页</a></p>`
        );
      }

      res.writeHead(404, {
        'content-type': 'text/plain; charset=utf-8',
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff'
      });
      res.end(method === 'HEAD' ? undefined : 'Not Found');
    } catch {
      if (!res.headersSent) {
        sendJson(res, 500, { ok: false, error: 'internal error' });
      }
    }
  });

  server.on('close', () => clearInterval(cleanupTimer));
  return server;
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const dir = path.dirname(fileURLToPath(import.meta.url));
  loadDotEnv(path.join(dir, '.env'));

  const host = (process.env.HOST || '127.0.0.1').trim();
  const port = Number(process.env.PORT || 8787);
  if (!String(process.env.RELAY_SECRET || '').trim()) {
    console.error('[shuttle-pay-relay] ERROR: RELAY_SECRET is not set.');
    process.exit(1);
  }
  const server = createRelayServer();
  server.listen(port, host, () => {
    console.log(`[shuttle-pay-relay] listening on http://${host}:${port} (public=${normalizePublicBaseUrl(process.env.PUBLIC_BASE_URL) || 'from-host-header'})`);
  });

  const shutdown = () => server.close(() => process.exit(0));
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}
