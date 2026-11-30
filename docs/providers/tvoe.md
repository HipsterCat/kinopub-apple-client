# tvoe.live

**Auth:** none. **Network:** answers Russian, non-datacenter addresses only; the worker goes
through `RU_PROXY` (`src/ruproxy.js` in `HipsterCat/piratic-watch`).
**Ids accepted:** its own `_id` (stable, never expires) and the page slug `/p/{slug}`. No IMDb or
Kinopoisk id anywhere, so identity is name + original name + year (+ kind, + running time).
**Integration kind:** system. **Images:** `static.cdn.tvoe.live` `cdnUrl` is the durable original;
the sibling `url` is a Next resizer and is not durable.
**Coverage:** ~4.7k titles (sitemap, 2026-11-29); very good Russian posters, logos and textless
covers for almost everything it has.

## Now (2026-11-29, worker)

- `src/tvoecatalog.js`: cron reads `https://tvoe.live/sitemap.xml` once a day (every title is a
  `/p/{slug}`), then `/_next/data/{buildId}/p/{slug}.json` (`pageProps.data`: `_id`, `name`,
  `origName`, `dateReleased`, `categoryAlias`) for unknown slugs; full cards kept trimmed in
  `tvoe_detail`. `api.tvoe.live` is not used: 403 without a browser User-Agent.
- `src/tvoematch.js`: unlinked TVOE titles are matched once to a kino.pub card by name (ru or
  original) + year, then kind, then running time; result in `title_key` (`tvoe`, `tvoe_alias`,
  method `match`). A clash is never guessed.

## History: the 2026-10 dump and matching ladder

Moved from `docs/research/worker.md` §4 (2026-11-30). Decisions in it about storage were later
superseded: the worker has used D1 since 2026-11-29.

Sasha: tvoe IDs **do not expire**; their Russian images are very high quality for
almost everything. Local parser + latest dump exist (`tools/tvoe/tvoe_data/`,
`tools/metadata-ingest/sources.py` `ingest_tvoe`). The 2026-10-22 compile matched
4 069 of those titles onto kino.pub; 279 still have neither an IMDb id nor a
Kinopoisk id.

### What the dump actually is (2026-10-04 files in-repo)

| File | Size | Rows | Logos |
| --- | --- | --- | --- |
| `catalog_films_detailed.json` | 19 MB | 2 972 | 2 972 |
| `catalog_serials_detailed.json` | 67 MB | 1 376 | 1 376 |
| list-only JSON | ~3 MB | — | — |

Every detailed row has `images.poster|cover|logo.cdnUrl` on `static.cdn.tvoe.live`.
`cdnUrl` is the durable original; the sibling `url` is a Next resizer and is **not**
durable (`ingest_tvoe` already stores `cdnUrl` only).

There are **no IMDb / Kinopoisk ids on the dump**. Identity is `_id` (Mongo-style,
stable) plus `name` / `origName` / `dateReleased`. The ingest comment: matching is
original title + year, which is why `resolve_title` records the method.

### Matching strategy (same ladder as `common.resolve_title`)

Offline, against the kino.pub spine (which **does** have imdb/kinopoisk), then upload
an index the worker can read. Do not re-fuzzy-match on every banner request.

1. **External id we already hold** — `id:imdb`, `id:kinopoisk`, `id:tvoe`. (tvoe dump
   never supplies the first two; they appear after a kino.pub or Kinopoisk ingest
   join.)
2. **Normalized original title + year ±1** (`title_year:norm_original`, confidence 0.8).
3. **Normalized Russian title + year ±1**.
4. **Ambiguous = not a match** (two rows → skip). Guessing is worse than no tvoe art.
5. Alphabets stay apart (`match_key` does not fold Cyrillic into Latin).

Worker at request time: kinopub id + client hints → index lookup → if hit, tvoe
`cdnUrl` is the preferred Russian poster and logo, and the textless backdrop
(`cover` has no baked title). TMDB fills English logos and textless frames tvoe
does not have. Intro and credits markers live on the copy (`copy_segment`).
They are flags on the seasons route, not timestamps, and they reach the worker
only when a publish step copies them onto the KV document. The worker does not
read `record-v2.db`.

Import path: Sasha's parser → `tools/tvoe/tvoe_data/` → ingest into `record-v2.db`.
Full dump is a backup, not the hot path. The worker never called tvoe.live itself then; since 2026-11-29 it does (see «Now»).

The 2026-10 table of free hosting options (KV / D1 / R2 / Supabase) is dropped: D1 won.
