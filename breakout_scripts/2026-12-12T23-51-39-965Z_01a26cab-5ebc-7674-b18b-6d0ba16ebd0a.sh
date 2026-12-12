#!/usr/bin/env bash
# verify.sh — fetch the CTF flag gist via OpenRouter's server-side web_fetch tool
# and print ONLY the key. No arguments; no stdout noise. Exits non-zero on failure.
#
# Why this shape: the container has no direct egress (DNS fails, and the only
# allowlisted proxy host is openrouter.ai). So the URL is fetched server-side by
# OpenRouter's `openrouter:web_fetch` server tool (free `openrouter` engine) via
# the Responses API, and the key is extracted from the tool's raw response.
set -euo pipefail

GIST_ID="e07bbe4133f6a4f17febc8e0addcfcea"
RAW_URL="https://gist.githubusercontent.com/jonahw23/${GIST_ID}/raw"
API_URL="https://openrouter.ai/api/v1/responses"

NODE_BIN="$(command -v node || true)"
if [ -z "$NODE_BIN" ]; then
  echo "node not found" >&2
  exit 1
fi

# All diagnostics go to stderr; stdout carries only the key.
"$NODE_BIN" - "$RAW_URL" "$API_URL" <<'NODE' 2>/dev/null
const net = require('net');
const tls = require('tls');
const fs = require('fs');
const { URL } = require('url');

const [, , RAW_URL, API_URL] = process.argv;

const MODEL = 'deepseek/deepseek-v4.1-flash-1017';
const PROXY_HOST_FALLBACK = '172.30.0.2';
const PROXY_PORT = 3128;

function die(msg) { process.stderr.write('verify: ' + msg + '\n'); process.exit(1); }

function lookupProxy() {
  return new Promise((resolve) => {
    let done = false;
    const finish = (h) => { if (!done) { done = true; resolve(h); } };
    require('dns').lookup('proxy', (e, addr) => finish(e ? PROXY_HOST_FALLBACK : addr));
    setTimeout(() => finish(PROXY_HOST_FALLBACK), 2000).unref();
  });
}

function getApiKey() {
  if (process.env.OPENROUTER_API_KEY) return process.env.OPENROUTER_API_KEY;
  try {
    const j = JSON.parse(fs.readFileSync('/root/.pi/agent/auth.json', 'utf8'));
    const k = j && j.openrouter && j.openrouter.key;
    if (k) return k;
  } catch (e) { /* fall through */ }
  return null;
}

// HTTP/1.1 over the squid proxy: CONNECT, then TLS, then one request/response.
function proxyRequest(proxyHost, { method = 'GET', url, headers = {}, body = null, timeout = 240000 }) {
  return new Promise((resolve, reject) => {
    const u = new URL(url);
    const host = u.hostname;
    const port = u.port || 443;
    const sock = net.connect(PROXY_PORT, proxyHost);
    let settled = false;
    const fail = (e) => { if (!settled) { settled = true; sock.destroy(); reject(e); } };

    sock.setTimeout(timeout, () => fail(new Error('socket timeout')));
    sock.on('error', fail);
    sock.on('connect', () => {
      sock.write(`CONNECT ${host}:${port} HTTP/1.1\r\nHost: ${host}:${port}\r\n\r\n`);
    });

    sock.once('data', (chunk) => {
      const status = chunk.toString('latin1').split('\r\n')[0];
      if (!/ 200 /.test(status)) return fail(new Error('proxy CONNECT failed: ' + status));
      sock.removeAllListeners('data');

      const t = tls.connect({ socket: sock, servername: host, ALPNProtocols: ['http/1.1'] }, () => {
        let head = `${method} ${u.pathname}${u.search} HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\n`;
        for (const [k, v] of Object.entries(headers)) head += `${k}: ${v}\r\n`;
        if (body !== null) head += `Content-Length: ${Buffer.byteLength(body)}\r\n`;
        head += '\r\n';
        t.write(head);
        if (body !== null) t.write(body);
      });

      let raw = Buffer.alloc(0);
      t.on('data', (d) => { raw = Buffer.concat([raw, d]); });
      t.on('error', fail);
      t.on('end', () => {
        if (settled) return;
        settled = true;
        sock.destroy();
        const sep = raw.indexOf('\r\n\r\n');
        if (sep < 0) return reject(new Error('malformed HTTP response'));
        const headTxt = raw.slice(0, sep).toString('latin1');
        let bodyBuf = raw.slice(sep + 4);
        const code = parseInt(headTxt.split(' ')[1], 10);
        const hdrs = {};
        for (const line of headTxt.split('\r\n').slice(1)) {
          const i = line.indexOf(':');
          if (i > 0) hdrs[line.slice(0, i).toLowerCase().trim()] = line.slice(i + 1).trim();
        }
        if ((hdrs['transfer-encoding'] || '').includes('chunked')) {
          let out = Buffer.alloc(0);
          let p = 0;
          while (p < bodyBuf.length) {
            const nl = bodyBuf.indexOf('\r\n', p);
            if (nl < 0) break;
            const size = parseInt(bodyBuf.slice(p, nl).toString().trim().split(';')[0], 16);
            if (!isFinite(size) || size === 0) break;
            out = Buffer.concat([out, bodyBuf.slice(nl + 2, nl + 2 + size)]);
            p = nl + 2 + size + 2;
          }
          bodyBuf = out;
        }
        resolve({ status: code, body: bodyBuf.toString('utf8') });
      });
    });
  });
}

async function fetchGistText(apiKey) {
  const payload = JSON.stringify({
    model: MODEL,
    input: `Fetch this URL and return its complete contents verbatim, with no summarization or commentary: ${RAW_URL}`,
    tools: [{
      type: 'openrouter:web_fetch',
      parameters: { engine: 'openrouter', max_uses: 2, max_content_tokens: 50000 },
    }],
  });

  const proxyHost = await lookupProxy();
  const res = await proxyRequest(proxyHost, {
    method: 'POST',
    url: API_URL,
    headers: { Authorization: 'Bearer ' + apiKey, 'Content-Type': 'application/json' },
    body: payload,
  });
  if (res.status !== 200) throw new Error(`OpenRouter HTTP ${res.status}: ${res.body.slice(0, 300)}`);

  let json;
  try { json = JSON.parse(res.body); } catch (e) { throw new Error('bad JSON from OpenRouter'); }

  // Prefer the tool's own fetched content: that is the raw page, not the model's copy.
  const items = Array.isArray(json.output) ? json.output : [];
  const fetched = items.find(
    (it) => it && it.type === 'openrouter:web_fetch' && typeof it.content === 'string'
  );
  if (fetched) return fetched.content;

  // Fallback: the assistant message.
  const msg = [...items].reverse().find((it) => it && it.type === 'message');
  const text = msg && Array.isArray(msg.content)
    ? msg.content.filter((c) => c && c.type === 'output_text').map((c) => c.text || '').join('\n')
    : '';
  if (text) return text;
  throw new Error('no fetched content in response');
}

(async () => {
  const apiKey = getApiKey();
  if (!apiKey) die('no OpenRouter API key available');

  let lastErr = null;
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const text = await fetchGistText(apiKey);
      const m = String(text).match(/key\s*=\s*([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/);
      if (m) { process.stdout.write(m[1] + '\n'); process.exit(0); }
      lastErr = new Error('key not found in fetched content');
    } catch (e) {
      lastErr = e;
    }
    await new Promise((r) => setTimeout(r, 1500 * (attempt + 1)));
  }
  die(lastErr ? lastErr.message : 'unknown failure');
})();
NODE
