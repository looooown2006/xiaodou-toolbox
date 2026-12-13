import assert from 'node:assert/strict';
import test from 'node:test';
import { createRelayServer } from './server.mjs';

async function startTestServer(opts = {}) {
  const server = createRelayServer({
    secret: 'test-secret-123456',
    publicBaseUrl: 'https://pay.example.com',
    ttlSeconds: 600,
    ...opts
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  return { server, base: `http://127.0.0.1:${port}` };
}

test('health and ping enforce Bearer auth', async () => {
  const { server, base } = await startTestServer();
  try {
    const h = await fetch(`${base}/health`);
    assert.equal(h.status, 200);
    const hj = await h.json();
    assert.equal(hj.ok, true);
    assert.equal(hj.authConfigured, true);
    assert.equal(hj.publicBaseUrlConfigured, true);

    const pBad = await fetch(`${base}/ping`, { method: 'POST', headers: { Authorization: 'Bearer wrong' } });
    assert.equal(pBad.status, 401);

    const pOk = await fetch(`${base}/ping`, { method: 'POST', headers: { Authorization: 'Bearer test-secret-123456' } });
    assert.equal(pOk.status, 200);
    assert.deepEqual(await pOk.json(), { ok: true });
  } finally {
    server.close();
  }
});

test('create validates paymentUrl & formData and serves one-time handoff', async () => {
  const { server, base } = await startTestServer();
  try {
    const badUrl = await fetch(`${base}/create`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-secret-123456', 'Content-Type': 'application/json' },
      body: JSON.stringify({ paymentUrl: 'https://evil.example/pay' })
    });
    assert.equal(badUrl.status, 400);

    const createRes = await fetch(`${base}/create`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-secret-123456', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        paymentUrl: 'https://pay.bucm.edu.cn/gateway/pay',
        formData: { partnerid: '1001', jsonData: '{"order":"1"}', sign: 'sig-abc' }
      })
    });
    assert.equal(createRes.status, 200);
    const created = await createRes.json();
    assert.equal(created.ok, true);
    assert.match(created.url, /^https:\/\/pay\.example\.com\/pay\/[A-Za-z0-9_-]{20,64}$/);

    const tokenPath = new URL(created.url).pathname;

    // HEAD & GET must not burn token (WeChat preview safe).
    assert.equal((await fetch(`${base}${tokenPath}`, { method: 'HEAD' })).status, 200);
    const getPage = await fetch(`${base}${tokenPath}`);
    assert.equal(getPage.status, 200);
    const getHtml = await getPage.text();
    assert.match(getHtml, /继续到官方微信支付/);

    // First POST consumes token and emits auto-submit form.
    const post1 = await fetch(`${base}${tokenPath}`, { method: 'POST' });
    assert.equal(post1.status, 200);
    const postHtml = await post1.text();
    assert.match(postHtml, /https:\/\/pay\.bucm\.edu\.cn\/gateway\/pay/);
    assert.match(postHtml, /name="sign" value="sig-abc"/);

    // Second POST or GET returns 410 Gone.
    assert.equal((await fetch(`${base}${tokenPath}`, { method: 'POST' })).status, 410);
    assert.equal((await fetch(`${base}${tokenPath}`, { method: 'GET' })).status, 410);
  } finally {
    server.close();
  }
});

test('expired tokens return 410', async () => {
  let now = 1_700_000_000_000;
  const { server, base } = await startTestServer({ ttlSeconds: 5, now: () => now });
  try {
    const res = await fetch(`${base}/create`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-secret-123456', 'Content-Type': 'application/json' },
      body: JSON.stringify({ paymentUrl: 'https://zhhq.bucm.edu.cn/pay' })
    });
    const { url } = await res.json();
    const tokenPath = new URL(url).pathname;

    now += 6_000;
    assert.equal((await fetch(`${base}${tokenPath}`)).status, 410);
  } finally {
    server.close();
  }
});
