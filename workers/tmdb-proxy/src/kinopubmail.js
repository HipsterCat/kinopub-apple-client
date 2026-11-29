/**
 * kino.pub's sign-in code by e-mail, read by the worker (Sasha 2026-11-29: the site asks for a
 * code from the account's e-mail after the password). The account's e-mail is an address on a
 * domain in Cloudflare Email Routing whose rule sends it to this worker (`email` handler).
 *
 *   every message to that address   forwarded to KINOPUB_MAIL_FORWARD (a verified destination),
 *                                    so Sasha still gets kino.pub's mail
 *   a message from kino.pub          the code in it is kept in D1 for 15 minutes
 *                                    (worker_state `kinopub:mailcode`), for src/kinopubweb.js
 *
 * Only the code and when it came are stored, not the message.
 */

import { readState, writeState } from "./kinopoisk.js";

const CODE_KEY = "kinopub:mailcode";
const CODE_TTL = 15 * 60;
const SENDERS = /kino\.pub|service-kp|kinopub/i;

/** Decodes a MIME body part: quoted-printable or base64, else as is. */
function decodePart(headers, body) {
  const encoding = /content-transfer-encoding:\s*([\w-]+)/i.exec(headers)?.[1]?.toLowerCase();
  const charset = /charset="?([\w-]+)"?/i.exec(headers)?.[1] || "utf-8";
  let bytes;
  if (encoding === "base64") {
    const clean = body.replace(/[^A-Za-z0-9+/=]/g, "");
    bytes = Uint8Array.from(atob(clean), (c) => c.charCodeAt(0));
  } else if (encoding === "quoted-printable") {
    const soft = body.replace(/=\r?\n/g, "");
    const out = [];
    for (let i = 0; i < soft.length; i++) {
      if (soft[i] === "=" && /^[0-9A-F]{2}$/i.test(soft.slice(i + 1, i + 3))) { out.push(parseInt(soft.slice(i + 1, i + 3), 16)); i += 2; }
      else out.push(soft.charCodeAt(i) & 0xff);
    }
    bytes = Uint8Array.from(out);
  } else {
    return body;
  }
  try { return new TextDecoder(charset).decode(bytes); } catch { return new TextDecoder().decode(bytes); }
}

/** Plain text of a raw message: every text part decoded, tags dropped. */
export function messageText(raw) {
  const parts = [];
  const walk = (chunk) => {
    const split = chunk.search(/\r?\n\r?\n/);
    const headers = split < 0 ? chunk : chunk.slice(0, split);
    const body = split < 0 ? "" : chunk.slice(split).replace(/^\r?\n\r?\n/, "");
    const boundary = /boundary="?([^";\r\n]+)"?/i.exec(headers)?.[1];
    if (/content-type:\s*multipart\//i.test(headers) && boundary) {
      for (const piece of body.split(`--${boundary}`).slice(1)) {
        if (piece.startsWith("--")) break;
        walk(piece.replace(/^\r?\n/, ""));
      }
      return;
    }
    if (/content-type:/i.test(headers) && !/content-type:\s*text\//i.test(headers)) return;
    parts.push(decodePart(headers, body));
  };
  walk(raw);
  return parts.join("\n")
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/g, " ")
    .replace(/[ \t]+/g, " ");
}

/** The sign-in code: digits (4–8) next to «код» / "code", else a lone 4–8 digit number. */
export function findCode(text) {
  const near = /(?:код|code|пин|pin)[^0-9]{0,40}?\b(\d{4,8})\b/i.exec(text);
  if (near) return near[1];
  const lone = [...text.matchAll(/(?<![\d.,:/-])\b(\d{4,8})\b(?![\d.,:/-])/g)].map((m) => m[1])
    .filter((n) => !/^(19|20)\d\d$/.test(n)); // not a year
  return lone.length === 1 ? lone[0] : null;
}

async function readRaw(message) {
  return new Response(message.raw).text();
}

/** Cloudflare Email Routing → this worker. */
export async function handleEmail(message, env) {
  const raw = await readRaw(message);
  if (env.KINOPUB_MAIL_FORWARD) {
    try { await message.forward(env.KINOPUB_MAIL_FORWARD); } catch (error) { console.warn("mail forward:", error?.message || error); }
  }
  const from = `${message.from || ""} ${/^from:.*$/im.exec(raw)?.[0] || ""}`;
  if (!SENDERS.test(from) || !env.CATALOG) return { stored: false };
  const code = findCode(messageText(raw));
  if (!code) return { stored: false };
  await writeState(env.CATALOG, CODE_KEY, JSON.stringify({ code, at: new Date().toISOString() }), CODE_TTL);
  return { stored: true };
}

/** A code that came after `since` (ISO), waiting up to `timeoutMs`. Used once, then dropped. */
export async function waitForMailCode(db, since, { timeoutMs = 120000, every = 4000, pause } = {}) {
  const wait = pause || ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
  const tries = Math.max(1, Math.ceil(timeoutMs / every));
  for (let attempt = 0; ; attempt++) {
    const raw = await readState(db, CODE_KEY);
    if (raw) {
      try {
        const { code, at } = JSON.parse(raw);
        if (code && at >= since) {
          await writeState(db, CODE_KEY, "", 1);
          return code;
        }
      } catch { /* ignore */ }
    }
    if (attempt >= tries) return null;
    await wait(every);
  }
}
