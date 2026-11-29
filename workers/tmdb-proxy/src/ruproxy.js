/**
 * HTTPS through the Russian proxy (secret RU_PROXY = http://user:pass@host:port), for sites
 * that answer only Russian addresses: tvoe.live first (Sasha, 2026-11-29: «нам нужен русский
 * прокси … на кфе»).
 *
 * Workers' fetch() takes no proxy, so this is the tunnel by hand: a TCP socket to the proxy
 * (`cloudflare:sockets` connect, secureTransport "starttls"), `CONNECT host:443`, then TLS to
 * the site over it (socket.startTls) and one HTTP/1.1 request with `Connection: close`.
 * https://developers.cloudflare.com/workers/runtime-apis/tcp-sockets/
 */

const TIMEOUT_MS = 12000;
const MAX_BYTES = 4 * 1024 * 1024;
const encoder = new TextEncoder();
const decoder = new TextDecoder();

/** Hosts the tunnel goes to. Not an open proxy. */
export const RU_HOSTS = new Set(["tvoe.live", "api.tvoe.live", "static.cdn.tvoe.live"]);

export function hasRuProxy(env) {
  return typeof env?.RU_PROXY === "string" && /^https?:\/\/.+:\d+/.test(env.RU_PROXY);
}

/** A fetch()-like call through the proxy. Throws on a failed tunnel or a timeout. */
export async function ruFetch(env, target, { method = "GET", headers = {}, body = null, connect: open } = {}) {
  if (!hasRuProxy(env)) throw new Error("RU_PROXY is not set");
  const url = new URL(target);
  if (url.protocol !== "https:" || !RU_HOSTS.has(url.hostname)) throw new Error(`host not allowed: ${url.hostname}`);
  const proxy = new URL(env.RU_PROXY);
  const connect = open || (await import("cloudflare:sockets")).connect;
  const stage = { at: "connect" };
  const work = tunnel(connect, proxy, url, method, headers, body, stage);
  let timer;
  // Which step hung says what is wrong: the proxy unreachable, CONNECT unanswered, TLS, the site.
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`ru proxy timeout at ${stage.at}`)), TIMEOUT_MS);
  });
  try {
    return await Promise.race([work, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

async function tunnel(connect, proxy, url, method, headers, body, stage = {}) {
  const socket = connect({ hostname: proxy.hostname, port: Number(proxy.port) },
                         { secureTransport: "starttls", allowHalfOpen: false });
  if (socket.opened) await socket.opened;
  stage.at = "connect-request";
  const port = url.port || "443";
  const auth = proxy.username
    ? `Proxy-Authorization: Basic ${btoa(`${decodeURIComponent(proxy.username)}:${decodeURIComponent(proxy.password)}`)}\r\n`
    : "";
  let writer = socket.writable.getWriter();
  await writer.write(encoder.encode(`CONNECT ${url.hostname}:${port} HTTP/1.1\r\nHost: ${url.hostname}:${port}\r\n${auth}\r\n`));
  writer.releaseLock();
  stage.at = "connect-reply";
  let reader = socket.readable.getReader();
  const head = await readHead(reader);
  reader.releaseLock();
  const status = Number(head.split(" ")[1]);
  if (status !== 200) {
    await socket.close().catch(() => {});
    throw new Error(`proxy CONNECT ${status || "failed"}`);
  }

  stage.at = "tls";
  const tls = socket.startTls({ expectedServerHostname: url.hostname });
  if (tls.opened) await tls.opened;
  stage.at = "request";
  const lines = [
    `${method} ${url.pathname}${url.search} HTTP/1.1`,
    `Host: ${url.host}`,
    "Connection: close",
    "Accept-Encoding: identity",
    "User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
    "Accept-Language: ru-RU,ru;q=0.9",
  ];
  for (const [name, value] of Object.entries(headers)) lines.push(`${name}: ${value}`);
  const payload = body == null ? null : (typeof body === "string" ? encoder.encode(body) : body);
  if (payload) lines.push(`Content-Length: ${payload.byteLength}`);
  writer = tls.writable.getWriter();
  await writer.write(encoder.encode(`${lines.join("\r\n")}\r\n\r\n`));
  if (payload) await writer.write(payload);
  writer.releaseLock();

  stage.at = "response";
  reader = tls.readable.getReader();
  const raw = await readAll(reader);
  await tls.close().catch(() => {});
  return parseResponse(raw);
}

/** Up to the blank line after the proxy's status and headers. */
async function readHead(reader) {
  let text = "";
  while (!text.includes("\r\n\r\n")) {
    const { value, done } = await reader.read();
    if (done) break;
    text += decoder.decode(value, { stream: true });
    if (text.length > 16384) break;
  }
  return text;
}

/** Until the server closes, or the body it announced is in (a server may keep the line open). */
async function readAll(reader) {
  const chunks = [];
  let size = 0;
  let head = "";
  let headEnd = -1;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    chunks.push(value);
    size += value.byteLength;
    if (size > MAX_BYTES) break;
    if (headEnd < 0) {
      head += decoder.decode(value, { stream: true });
      headEnd = head.indexOf("\r\n\r\n");
    }
    if (headEnd >= 0) {
      const length = Number(head.slice(0, headEnd).match(/\r\ncontent-length:\s*(\d+)/i)?.[1]);
      if (Number.isFinite(length) && size >= headEnd + 4 + length) break;
      if (/\r\ntransfer-encoding:\s*chunked/i.test(head.slice(0, headEnd)) && endsWithLastChunk(value)) break;
    }
  }
  const out = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { out.set(chunk.subarray(0, Math.min(chunk.byteLength, size - offset)), offset); offset += chunk.byteLength; }
  return out;
}

function endsWithLastChunk(bytes) {
  const tail = decoder.decode(bytes.subarray(Math.max(0, bytes.length - 7)));
  return tail.endsWith("0\r\n\r\n");
}

/** Raw HTTP/1.1 bytes → Response. Exported for tests. */
export function parseResponse(raw) {
  let split = -1;
  for (let i = 0; i + 3 < raw.length; i++) {
    if (raw[i] === 13 && raw[i + 1] === 10 && raw[i + 2] === 13 && raw[i + 3] === 10) { split = i; break; }
  }
  if (split < 0) throw new Error("no HTTP response");
  const [statusLine, ...headerLines] = decoder.decode(raw.subarray(0, split)).split("\r\n");
  const status = Number(statusLine.split(" ")[1]) || 502;
  const headers = new Headers();
  for (const line of headerLines) {
    const colon = line.indexOf(":");
    if (colon > 0) headers.append(line.slice(0, colon).trim(), line.slice(colon + 1).trim());
  }
  let body = raw.subarray(split + 4);
  if ((headers.get("transfer-encoding") || "").toLowerCase().includes("chunked")) body = unchunk(body);
  headers.delete("transfer-encoding");
  const noBody = status === 204 || status === 304 || (status >= 100 && status < 200);
  return new Response(noBody ? null : body, { status, headers });
}

function unchunk(bytes) {
  const parts = [];
  let i = 0;
  while (i < bytes.length) {
    let lineEnd = i;
    while (lineEnd + 1 < bytes.length && !(bytes[lineEnd] === 13 && bytes[lineEnd + 1] === 10)) lineEnd++;
    const size = parseInt(decoder.decode(bytes.subarray(i, lineEnd)).split(";")[0].trim(), 16);
    if (!Number.isFinite(size) || size <= 0) break;
    const start = lineEnd + 2;
    parts.push(bytes.subarray(start, start + size));
    i = start + size + 2;
  }
  const total = parts.reduce((n, p) => n + p.byteLength, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const p of parts) { out.set(p, offset); offset += p.byteLength; }
  return out;
}
