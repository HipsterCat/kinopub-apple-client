/**
 * Trakt's ids for a title into our title table (Sasha, 2026-11-29: «у тракт из апишки взял
 * красиво... оттуда можно добавлять к нам»). Trakt's summary carries
 * `ids: { trakt, slug, imdb, tmdb, tvdb, plex: { guid, slug } }`; they go to title_key as
 * trakt, trakt_slug, tvdb, tmdb (`tv/…` · `movie/…`), plex (Plex's metadata guid, the
 * `plex://show/{guid}` and Discover ratingKey) and plex_slug (watch.plex.tv/{show|movie}/{slug}).
 *
 * Fill only: a source the title already holds (found or set by hand) is left alone, so a
 * Trakt mismatch never adds a second TheTVDB id or overrides Title IDs.
 * Asked once per IMDb id per 30 days (KV ids:trakt:{kind}:{imdb}); runs after the answer.
 * The Client ID is Trakt's public one, as in the app's Info.plist (TRAKT_CLIENT_ID var).
 */
import { ensureSchema } from "./kinopoisk.js";
import { keysOfKinopub, linkTitles } from "./titles.js";

const TRAKT = "https://api.trakt.tv";
const TTL_MS = 30 * 86400 * 1000;
const TIMEOUT_MS = 6000;

/** `{ source: value }` from a Trakt summary's ids. */
export function traktKeys(ids, kind) {
  const out = {};
  if (!ids || typeof ids !== "object") return out;
  const text = (value) => (value == null || value === "" ? null : String(value).trim());
  if (text(ids.trakt)) out.trakt = text(ids.trakt);
  if (text(ids.slug)) out.trakt_slug = text(ids.slug);
  if (/^tt\d+$/.test(text(ids.imdb) || "")) out.imdb = text(ids.imdb);
  if (/^\d+$/.test(text(ids.tmdb) || "")) out.tmdb = `${kind === "show" ? "tv" : "movie"}/${text(ids.tmdb)}`;
  if (/^\d+$/.test(text(ids.tvdb) || "")) out.tvdb = text(ids.tvdb);
  if (/^[0-9a-f]{24}$/i.test(text(ids.plex?.guid) || "")) out.plex = text(ids.plex.guid).toLowerCase();
  if (text(ids.plex?.slug)) out.plex_slug = text(ids.plex.slug);
  return out;
}

export async function rememberTraktIds(env, { kinopub, imdb, kind }) {
  const db = env.CATALOG;
  const clientId = env.TRAKT_CLIENT_ID;
  if (!db || !clientId || !env.DOCUMENTS || !/^\d{1,9}$/.test(kinopub || "") || !/^tt\d+$/.test(imdb || "")) return;
  const type = kind === "show" ? "shows" : "movies";
  const cacheKey = `ids:trakt:${type}:${imdb}`;
  const stored = await env.DOCUMENTS.get(cacheKey, { type: "json" }).catch(() => null);
  let ids = stored && Date.now() - stored.fetchedAt < TTL_MS ? stored.ids : undefined;
  if (ids === undefined) {
    const response = await fetch(`${TRAKT}/${type}/${imdb}`, {
      headers: { "trakt-api-version": "2", "trakt-api-key": clientId, "Content-Type": "application/json" },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    }).catch(() => null);
    if (!response || (!response.ok && response.status !== 404)) return;
    ids = response.ok ? (await response.json().catch(() => ({})))?.ids || null : null;
    await env.DOCUMENTS.put(cacheKey, JSON.stringify({ fetchedAt: Date.now(), ids }));
  }
  const found = traktKeys(ids, kind === "show" ? "show" : "movie");
  if (!Object.keys(found).length) return;
  await ensureSchema(db);
  const held = await keysOfKinopub(db, kinopub);
  const keys = Object.entries(found).filter(([source]) => !held[source])
    .map(([source, value]) => ({ source, value, method: "trakt", confidence: 0.9 }));
  if (!keys.length) return;
  await linkTitles(db, [{ kind: kind === "show" ? "show" : "movie", keys: [
    { source: "kinopub", value: String(kinopub), method: "kinopub" }, ...keys,
  ] }]);
}
