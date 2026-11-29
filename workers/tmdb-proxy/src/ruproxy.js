/**
 * HTTPS through the Russian proxy (secret RU_PROXY = http://user:pass@host:port, or
 * socks5://user:pass@host:port, or several of them, tried in order), for sites that answer only
 * Russian, non-datacenter addresses: tvoe.live first (Sasha, 2026-11-29: «нам нужен русский
 * прокси … на кфе»). api.tvoe.live answers Cloudflare's own addresses 403 (Qrator).
 *
 * Workers' fetch() takes no proxy, and the runtime's TLS cannot run inside a tunnel: startTls()
 * checks the certificate against the host given to connect(), i.e. the proxy, and fails closed
 * (measured 2026-11-29: plain HTTP through every tunnel worked, every TLS ended with 0 bytes).
 * tvoe.live and api.tvoe.live also speak TLS 1.2 only. So TLS is done in userland by
 * tunnelfetch (MIT, https://github.com/latentharbor/tunnelfetch): TLS 1.2 and 1.3, HTTP CONNECT
 * and SOCKS5, chains checked against its bundled CCADB roots.
 */
import { Client } from "tunnelfetch";

const TIMEOUT_MS = 20000;
const MAX_BYTES = 8 * 1024 * 1024;

/** Hosts the tunnel goes to. Not an open proxy. */
export const RU_HOSTS = new Set(["tvoe.live", "api.tvoe.live", "static.cdn.tvoe.live",
  // IMDb's GraphQL answers Cloudflare's shared addresses 429 (src/parentsguide.js, 2026-11-29).
  "api.graphql.imdb.com", "caching.graphql.imdb.com",
  // Common Sense Media's review pages, if Cloudflare's addresses get a wall (src/commonsense.js).
  "www.commonsensemedia.org",
  // ivi answers abroad; the tunnel is only its fallback (src/ivi.js).
  "api.ivi.ru",
  // Okko answers only Russian addresses (src/okko.js).
  "okko.tv", "api.okko.tv", "static.okko.tv"]);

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

/** One tunnelfetch client for one proxy, always through the tunnel. Tests pass their own. */
async function tunnelClient(proxy) {
  const { connect } = await import("cloudflare:sockets");
  return new Client({
    connect, proxy, forceTunnel: true, http2: false, maxBodyBytes: MAX_BYTES,
    timeouts: { connectMs: 8000, handshakeMs: 10000, headersMs: 12000, totalMs: TIMEOUT_MS },
  });
}

const label = (proxy) => { const u = new URL(proxy); return `${u.protocol.replace(":", "")} ${u.hostname}:${u.port}`; };

async function viaProxy(clientFor, proxy, target, init) {
  const client = await clientFor(proxy);
  try {
    const response = await client.fetch(target, init);
    // Read the whole body before the client closes its socket.
    const bytes = await response.arrayBuffer();
    const out = new Response(bytes, { status: response.status, headers: response.headers });
    return { response: out, tls: response.tunnelfetch?.tls || null };
  } finally {
    await client.close?.();
  }
}

/**
 * Each proxy on its own, to a neutral site, tvoe.live and its API: which proxies work and what
 * TLS they got. Host and port only, never the login.
 */
export async function ruCheck(env, { clientFor = tunnelClient } = {}) {
  const rows = [];
  const looks = [["neutral", "https://ifconfig.me/ip"], ["tvoe", "https://tvoe.live/"],
                 ["api", "https://api.tvoe.live/movies?limit=1"]];
  for (const proxy of ruProxies(env)) {
    const row = { proxy: label(proxy) };
    for (const [name, target] of looks) {
      try {
        const { response, tls } = await viaProxy(clientFor, proxy, target, { method: "GET" });
        const text = await response.text();
        row[name] = { status: response.status, bytes: text.length, tls,
                      body: name === "tvoe" ? undefined : text.trim().slice(0, 120) };
      } catch (error) {
        row[name] = { error: String(error?.message || error) };
      }
    }
    rows.push(row);
  }
  return rows;
}

/** A fetch()-like call through the first proxy that answers. Throws when none does. */
export async function ruFetch(env, target, { method = "GET", headers = {}, body = null, clientFor = tunnelClient } = {}) {
  if (!hasRuProxy(env)) throw new Error("RU_PROXY is not set");
  const url = new URL(target);
  if (url.protocol !== "https:" || !RU_HOSTS.has(url.hostname)) throw new Error(`host not allowed: ${url.hostname}`);
  const errors = [];
  for (const proxy of ruProxies(env)) {
    try {
      const { response } = await viaProxy(clientFor, proxy, url.href, { method, headers, body });
      return response;
    } catch (error) {
      errors.push(`${label(proxy)}: ${error?.message || error}`);
    }
  }
  throw new Error(errors.join("; "));
}
