/**
 * HTTPS through the Russian proxy (secret RU_PROXY = http://user:pass@host:port, or
 * socks5://user:pass@host:port, or several of them comma-separated, tried in order), for sites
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

/**
 * Every proxy in RU_PROXY, as URLs. Takes `scheme://user:pass@host:port` and the way proxy
 * shops write them, `host:port:user:pass [http|socks]`, separated by commas, spaces or lines.
 * Exported for tests.
 */
export function ruProxies(env) {
  const out = [];
  const raw = String(env?.RU_PROXY || "").trim();
  for (const match of raw.matchAll(/(?:^|[\s,;]+)(\S+?)(?:\s+(https?|socks5?h?))?(?=$|[\s,;]+)/gi)) {
    const item = match[1];
    const kind = (match[2] || "").toLowerCase();
    if (/^(https?|socks5h?):\/\/.+:\d+/i.test(item)) { out.push(item); continue; }
    const parts = item.split(":");
    if (parts.length === 4 && /^\d+$/.test(parts[1])) {
      const scheme = kind.startsWith("socks") ? "socks5" : "http";
      out.push(`${scheme}://${encodeURIComponent(parts[2])}:${encodeURIComponent(parts[3])}@${parts[0]}:${parts[1]}`);
    }
  }
  return out;
}

export function hasRuProxy(env) {
  return ruProxies(env).length > 0;
}

/**
 * Each proxy on its own, to a neutral site and to tvoe.live: shows whether the tunnel works
 * and whether it is the site that drops us. Host and port only, never the login.
 */
export async function ruCheck(env, { connect: open } = {}) {
  const connect = open || (await import("cloudflare:sockets")).connect;
  const rows = [];
  for (const proxy of ruProxies(env).map((p) => new URL(p))) {
    const row = { proxy: `${proxy.protocol.replace(":", "")} ${proxy.hostname}:${proxy.port}` };
    const looks = [["plain", "http://ifconfig.me/ip", "plain"], ["neutral", "https://ifconfig.me/ip", "sni"],
                   ["neutralBare", "https://ifconfig.me/ip", "bare"], ["tvoe", "https://tvoe.live/", "sni"]];
    for (const [name, target, mode] of looks) {
      try {
        const response = await viaProxy(connect, proxy, new URL(target), "GET", {}, null, mode);
        const text = await response.text();
        row[name] = { status: response.status, body: name === "tvoe" ? undefined : text.trim().slice(0, 64),
                      bytes: text.length, server: response.headers.get("server") };
      } catch (error) {
        row[name] = { error: String(error?.message || error) };
      }
    }
    rows.push(row);
  }
  return rows;
}

/** A fetch()-like call through the proxy. Throws on a failed tunnel or a timeout. */
export async function ruFetch(env, target, { method = "GET", headers = {}, body = null, connect: open } = {}) {
  if (!hasRuProxy(env)) throw new Error("RU_PROXY is not set");
  const url = new URL(target);
  if (url.protocol !== "https:" || !RU_HOSTS.has(url.hostname)) throw new Error(`host not allowed: ${url.hostname}`);
  const connect = open || (await import("cloudflare:sockets")).connect;
  const errors = [];
  for (const proxy of ruProxies(env).map((p) => new URL(p))) {
    try {
      return await viaProxy(connect, proxy, url, method, headers, body);
    } catch (error) {
      errors.push(`${proxy.protocol.replace(":", "")}: ${error?.message || error}`);
    }
  }
  throw new Error(errors.join("; "));
}

async function viaProxy(connect, proxy, url, method, headers, body, tls = "sni") {
  const stage = { at: "connect" };
  const work = tunnel(connect, proxy, url, method, headers, body, stage, tls);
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

async function tunnel(connect, proxy, url, method, headers, body, stage = {}, tls = "sni") {
  // highWaterMark 0: the plain readable must not read ahead after the CONNECT/SOCKS reply, or
  // it can swallow the site's first TLS bytes before startTls takes the connection over. Plain
  // HTTP through the tunnel worked while every TLS ended with 0 bytes (probe?check=1, 2026-11-29).
  const socket = connect({ hostname: proxy.hostname, port: Number(proxy.port) },
                         { secureTransport: "starttls", allowHalfOpen: false, highWaterMark: 0 });
  if (socket.opened) await socket.opened;
  const port = url.port || (url.protocol === "http:" ? "80" : "443");
  if (proxy.protocol.startsWith("socks")) {
    await socksHandshake(socket, proxy, url.hostname, Number(port), stage);
  } else {
    await httpConnect(socket, proxy, url.hostname, port, stage);
  }
  return speak(socket, url, method, headers, body, stage, tls);
}

/** HTTP proxy: `CONNECT host:443`, answered 200. */
async function httpConnect(socket, proxy, host, port, stage) {
  stage.at = "connect-request";
  const url = { hostname: host };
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
}

/** SOCKS5 (RFC 1928), username/password (RFC 1929), the site by name. */
async function socksHandshake(socket, proxy, host, port, stage) {
  const writer = socket.writable.getWriter();
  const reader = socket.readable.getReader();
  const exact = bytesReader(reader);
  const user = encoder.encode(decodeURIComponent(proxy.username || ""));
  const pass = encoder.encode(decodeURIComponent(proxy.password || ""));
  stage.at = "socks-hello";
  // Both ways in; the proxy picks. 0xFF back means it wants something else.
  await writer.write(new Uint8Array(user.length ? [5, 2, 0, 2] : [5, 1, 0]));
  const [version, method] = await exact(2);
  if (version !== 5) throw new Error(`socks: not a SOCKS5 proxy (${version})`);
  if (method === 0xff) throw new Error(`socks: no acceptable auth (login ${user.length ? "sent" : "missing"})`);
  if (method === 2) {
    stage.at = "socks-auth";
    await writer.write(new Uint8Array([1, user.length, ...user, pass.length, ...pass]));
    const [, ok] = await exact(2);
    if (ok !== 0) throw new Error("socks: auth refused");
  }
  stage.at = "socks-connect";
  const name = encoder.encode(host);
  await writer.write(new Uint8Array([5, 1, 0, 3, name.length, ...name, port >> 8, port & 0xff]));
  const reply = await exact(4);
  if (reply[1] !== 0) throw new Error(`socks: connect refused (${reply[1]})`);
  const rest = reply[3] === 1 ? 4 : reply[3] === 4 ? 16 : (await exact(1))[0];
  await exact(rest + 2);
  writer.releaseLock();
  reader.releaseLock();
}

/** Reads exactly n bytes at a time from a stream reader, keeping what is left over. */
function bytesReader(reader) {
  let buffer = new Uint8Array(0);
  return async (n) => {
    while (buffer.length < n) {
      const { value, done } = await reader.read();
      if (done) throw new Error("socks: closed");
      const next = new Uint8Array(buffer.length + value.length);
      next.set(buffer);
      next.set(value, buffer.length);
      buffer = next;
    }
    const out = buffer.slice(0, n);
    buffer = buffer.slice(n);
    return out;
  };
}

/** TLS to the site over the tunnel, one request, the whole answer. */
async function speak(socket, url, method, headers, body, stage, mode = "sni") {
  stage.at = "tls";
  // "plain": no TLS at all (http:// through the tunnel), to tell a dead tunnel from a TLS fault;
  // "bare": startTls() without a hostname option.
  const tls = url.protocol === "http:" || mode === "plain" ? socket
    : socket.startTls(mode === "bare" ? undefined : { expectedServerHostname: url.hostname });
  if (tls !== socket && tls.opened) {
    try { await tls.opened; } catch (error) { throw new Error(`tls not opened: ${error?.message || error}`); }
  }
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
  const writer = tls.writable.getWriter();
  await writer.write(encoder.encode(`${lines.join("\r\n")}\r\n\r\n`));
  if (payload) await writer.write(payload);
  writer.releaseLock();

  stage.at = "response";
  const reader = tls.readable.getReader();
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
  if (split < 0) throw new Error(raw.length ? `no HTTP response (${raw.length} bytes)` : "no HTTP response (closed after TLS, 0 bytes)");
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
