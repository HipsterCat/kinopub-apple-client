/**
 * Live ratings → our own title (src/titles.js): the ids a route resolved and the scores it
 * read go into title_key / title_score through `linkTitles`, so D1 holds them by any id
 * (Sasha, 2026-11-29). Only on a fresh fetch, never on a KV hit; never fails the answer.
 */
import { ensureSchema } from "./kinopoisk.js";
import { linkTitles } from "./titles.js";

/** `kinopub=` from the app, first so the title it already has is the one the keys join. */
export function kinopubKey(url) {
  const value = url.searchParams.get("kinopub");
  return /^\d{1,9}$/.test(value || "") ? [{ source: "kinopub", value, method: "kinopub" }] : [];
}

export function remember(env, ctx, entry) {
  if (!env.CATALOG || !entry.keys.length) return;
  const run = ensureSchema(env.CATALOG)
    .then(() => linkTitles(env.CATALOG, [entry]))
    .catch((error) => console.warn("ratings → titles:", error?.message || error));
  if (ctx?.waitUntil) ctx.waitUntil(run);
  return run;
}
