# TMDB proxy (Cloudflare Worker)

Transparent forwarder for The Movie Database API v3 **and** image CDN. The app never
sees the read token. Images go through the worker too (`/t/p/…`) so local DNS/proxy
hijacks of `image.tmdb.org` (→ `127.0.0.1`) do not break cast photos and logos.

## Deploy

Push to `main` that touches `workers/tmdb-proxy/**` (or **Actions → TMDB proxy worker →
Run workflow**) runs tests then `cloudflare/wrangler-action` from
`.github/workflows/tmdb-proxy.yml`. Missing GitHub secrets skip the deploy with a
notice; they do not fail the job.

**GitHub Actions secrets** (Settings → Secrets and variables → Actions):

| Name | What |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API token. Create Token → **Edit Cloudflare Workers**. Needs Account: **Workers Scripts Edit**, **Workers KV Storage Edit**, **Account Settings Read**, scoped to this account. |
| `CLOUDFLARE_ACCOUNT_ID` | Account id from the Workers overview (the hex in the dashboard URL). Not the API token. |

`TMDB_READ_TOKEN` is **not** a GitHub secret. It is already on the live worker from
`wrangler secret put`; a GitHub deploy does not overwrite Worker secrets. First-time
or a new account still needs that once:

```bash
cd workers/tmdb-proxy
npx wrangler secret put TMDB_READ_TOKEN   # paste the TMDB API Read Access Token
```

Live ratings (`/v1/ratings/…`, `src/ratings.js`) work without secrets: Kinopoisk's
GraphQL and Jikan/AniList/Shikimori are keyless. Two optional Worker secrets improve them:

```bash
cd workers/tmdb-proxy
npx wrangler secret put KINOPOISK_API_KEY             # kinopoiskapiunofficial.tech key: fallback when Kinopoisk GraphQL refuses
npx wrangler secret put KINOPOISK_UNOFFICIAL_API_KEY  # optional second key, used when the first is spent (500/day each)
npx wrangler secret put MAL_CLIENT_ID       # MyAnimeList API v2 Client ID: official numbers before Jikan
npx wrangler secret put MDBLIST_API_KEY     # mdblist.com key: spare for RT / Metacritic / Letterboxd (1000/day free)
npx wrangler secret put POISKKINO_API_KEY   # poiskkino.dev token (@poiskkinodev_bot): where to watch, KP critics, ids (200/day free)
# /v1/watch (where to watch) needs no secret of its own: TMDB watch/providers, JustWatch GraphQL (keyless), poiskkino for Russia
```

## Kinopoisk into D1 (`src/kinopoisk.js`)

Replaces the Mac's daily `tools/kinopoisk-metadata/bulk_films.py`. Per title,
kinopoiskapiunofficial.tech `/api/v2.2/films/{id}` (+ `/seasons` for a series) with the
two keys above. The answer is kept untouched in `kp_raw`; from it the card's empty
columns are filled (never overwritten), Kinopoisk's own scores refreshed, its poster /
cover / logo links added to `c2_image` (`source = kinopoisk`, `lang = ru`), and Russian
episode names fill gaps in `c2_episode`.

- **Opening a title** with a Kinopoisk id that has never been fetched fetches it behind
  the response. A card without a Kinopoisk id takes the one the app sent.
- **Scheduled** (`[triggers]` every 15 min): 8 titles a run, at most 350 a UTC day,
  newest kino.pub id first; then errors when their retry is due (6 h, 1 d, 3 d, 7 d).
  Both keys refused → nobody asks Kinopoisk for an hour.
- `kp_fetch` is the per-id state (done / miss / error), `worker_state` the run state.

## kino.pub catalogue into D1 (`src/kinopub.js`)

The worker is its **own device** on the kino.pub account, activated with the same
device-code flow as the Apple TV. It never uses the app's token: kino.pub rotates the
refresh token on each refresh, so two holders of one session sign each other out.
The session lives in D1 `worker_state` (`kinopub:token`), never in the repo or KV.

```
ADMIN=…   # ADMIN_TOKEN
W=https://kinopub-tmdb-proxy.<account>.workers.dev
curl -s -X POST -H "Authorization: Bearer $ADMIN" $W/admin/kinopub/session/activate \
     -d '{"title":"Mac mini"}'          # → user_code: enter it at kino.pub/device
curl -s -X POST -H "Authorization: Bearer $ADMIN" $W/admin/kinopub/session   # state, progress
curl -s -X POST -H "Authorization: Bearer $ADMIN" $W/admin/kinopub/poll      # one run now
curl -s -X POST -H "Authorization: Bearer $ADMIN" $W/admin/kinopub/session/forget
```

- **Sign-in by itself**: with secrets `KINOPUB_LOGIN` / `KINOPUB_PASSWORD` the worker
  enters the device code on the site (`src/kinopubweb.js`: login page → form with cookies
  and CSRF → `/device`), on `activate` and on a run with no live session (at most once in
  12 h, so a refused password is not retried). `activate` answers each step in `site.steps`.
- **E-mail code**: when the site asks for a code sent to the account's e-mail, the worker
  reads it from its own mailbox: the account's e-mail is an address on a domain in Cloudflare
  Email Routing with the rule "Send to a Worker → kinopub-tmdb-proxy" (`email` handler,
  `src/kinopubmail.js`). Every message there is forwarded to secret `KINOPUB_MAIL_FORWARD`
  (a verified destination address); from kino.pub's mail only the code is kept, 15 min.
- **Refresh**: 6 h before expiry or on a 401, under a D1 lock; the rotated pair is
  written first. A refused refresh marks the session dead (polling stops, `session`
  says so); a 5xx keeps it.
- **Poll** (same cron): one type a run in turn, `/v1/items?type=…&sort=-updated&perpage=50`,
  ≤ 2 pages a run with 2–7 s between them, ≤ 150 requests a UTC day
  (`KINOPUB_DAILY_REQUESTS`), a quarter of runs skipped at random, none 01:00–08:00
  Dubai time; low `X-Rate-Limit-Remaining` or a 429 ends the run. A pass per type goes
  down until it meets an item not newer than the last pass's newest `updated_at`. The
  first pass only goes back to `KINOPUB_SINCE` (default 2026-10-20: older titles are in D1
  already from the Mac's snapshot; `"all"` walks everything), later ones a page or two.
  `KINOPUB_POLL = "off"` pauses it.
- **Writes**: `kinopub_item` (listing fields + raw JSON, only new or changed rows),
  kino.pub / IMDb / Kinopoisk keys and kino.pub's own score into `title_*`, and a
  Kinopoisk id not fetched yet goes into `kp_fetch` as `queued` for the Kinopoisk run.

## Our own title (`src/titles.js`)

kino.pub is one place to watch, not the spine (Sasha 2026-11-29: Plex-style, many providers).

- **`title`** `(id, kind, seed)`: our id. `seed` is the key it was made from.
- **`title_key`** `(source, value) → title_id`, every external id, kino.pub included
  (`kinopub`, `imdb`, `tmdb` as `movie/603`, `kinopoisk`, `tvdb`, `tvmaze`, `mal`, `douban`, …).
  A title can hold several values of one source (kino.pub versions of one film).
- **`title_score`** `(title_id, source) → value, votes`.
- **`title_conflict`**: a key that would join two titles. Nothing is merged on a clash; the
  kino.pub key's title (else the oldest) keeps it. `method = manual` moves a key and is
  never moved again.
- Backfill: c2_card → titles, 400 cards an hour (cron, first quarter of each hour).
  Kinopoisk fetches add their keys and scores to the title.
- **`GET /v1/title?tmdb=movie/603,tv/1399&imdb=tt…&kinopub=56&any=mal:11`**, up to 100 ids by
  any source: `{ results: [{ query, title_id, kind, title, year, ids, ratings, watch:
  [{ provider: "kinopub", id }] }], missing }`. A card the backfill has not reached is
  linked on the spot.

Do not put `account_id` or tokens in `wrangler.toml`. The file already has `name`,
`main`, `compatibility_date`, `workers_dev`, `CACHE_TTL_SECONDS`, and the `DOCUMENTS`
KV binding.

Copy the worker URL (e.g. `https://kinopub-tmdb-proxy.<account>.workers.dev`) into the
app's `Info.plist` as `TMDBProxyBaseURL` — no trailing slash.

Local tests: `npm test` in this directory (`node --test`).

Manual `npx wrangler deploy` is for a laptop with Wrangler logged in, not for CI.

## Behaviour

| Client request | Upstream |
| --- | --- |
| `GET {proxy}/3/find/tt0903747?external_source=imdb_id` | `GET https://api.themoviedb.org/3/find/…` with `Authorization: Bearer …` |
| `GET {proxy}/t/p/w185/abc.jpg` | `GET https://image.tmdb.org/t/p/w185/abc.jpg` (no auth) |

Successful GET responses are edge-cached for `CACHE_TTL_SECONDS` (default 6 hours).
4xx/5xx are not cached.

## Local

```bash
npx wrangler dev
```

Set the secret the same way, or put `TMDB_READ_TOKEN` in `.dev.vars` (gitignored).

## What it is for (user's call, 2026-10-03)

There is no backend of integrations. This worker proxies, caches and aggregates **when that
helps**: with a key built into the app or the owner's own key, when a service may be down,
when its requests are limited. A viewer's own connection (their Kinopoisk key, their Trakt
account) is called by the app directly. Whatever answers, it lands in the app as
`MediaFragment`s of the media model (`docs/media-model.md`).

**Two layers, kept apart:**

1. **Instant, by kino.pub id, no details needed** —
   `GET /img/{logo|backdrop|cover|poster|thumbnail}/by/kinopub/{id}?w=&s=&e=`
   with `Accept-Language` (`ru` by default, `en` when the app is not Russian).
   Language is not a query parameter. The answer is **302** to our own URL
   `…/{ru|en|und}/{kind}.png`, and that URL returns the bytes.
   `Content-Language` is the same tag: `ru`, `en`, or `und` when the file has
   no language. A cold id waits up to 5 seconds. **404** means there is no
   file, or that wait ran out (`Cache-Control: no-store` on the timeout).
   `w` is a pixel width (snap up to that CDN's own bucket; omit it
   for the largest file we will send, 3840). A TMDB logo whose path ends in
   `.svg` is fetched as `.png`. Among TMDB logos, a PNG beats an SVG; the
   taller PNG wins, and the narrower one wins a tie.
   **Backdrop ignores `Accept-Language`.** It is a textless wide frame, or 404.
   A titled banner, a portrait, and any kino.pub CDN url are not a backdrop.
   **Cover keeps `Accept-Language`** and answers with a language-tagged TMDB
   backdrop (same `images.backdrops` field, `iso_639_1` set) — not a poster.
   `s` on `poster` is that season's poster. `s` and `e` on `thumbnail` is that
   episode's still. Optional `src=` on `thumbnail` carries the catalogue thumb
   from `m.staticpop.net`, `m.pushbr.com`, `m.boramoraboom.ru`, `m.alador.space`
   or `media.service-kp.com` when TMDB has none yet. Thumbnail **404s are not
   edge-cached** (`no-store`). A season with only missing or kino.pub stills is
   re-fetched from TMDB after six hours.
   A Russian poster uses tvoe, then a TMDB `ru` file, then the Kinopoisk image
   when we have (or just resolved) that id — never a kino.pub url, and never an
   English poster in its place. Missing Kinopoisk id on a Russian poster miss
   is resolved inline via Wikidata (IMDb → P2603) in the same request.
   **`cover`** is the language-tagged TMDB backdrop (`images.backdrops` with
   `iso_639_1`); **`backdrop`** stays textless. A logo falls through to the
   other language (an English logo is sent when Russian was asked and only
   English exists). We store links, not files. **Stamped bytes** go through
   **[wsrv.nl](https://wsrv.nl/)** first (`w=`, `q=90`, `output=webp` by
   default; optional `format=jpeg|png|webp` on the route). **`w` is the pixels
   the client draws** (slot × scale); the worker snaps it up to its own tier
   (`WIDTH_TIERS` in `src/title.js`: 92 … 454, 520, 600, 700, 780, 960, 1080,
   1280, 1600, 1920, 2400, 3840; logos cap at 1280) before the redirect, so
   nearby slots share one render, then maps the tier onto each source (TMDB
   ladder, tvoe widths, `kp`/`kp_small`). Clients never carry TMDB thresholds. For title posters and
   wide cards, the worker checks the selected origin independently of `w`,
   then gives wsrv.nl the original artwork URL and output width. All sizes
   share the same source and carry its actual `Content-Language` (`ru`, `en`,
   or `und`). A transform failure falls back to the same image. The render
   cache includes the selected origin. **Thumbnails** pass the TMDB
   ladder URL when the still is from TMDB (face-crop tokens like
   `w454_and_h254_face` stay in that path — weserv only re-encodes), or the
   catalogue URL when the still is from kino.pub. Catalogue posters and stills
   try the requested host first, then the other mirrors with the same path.
   For a still, weserv's `output=json` identifies the source format before
   conversion. The worker skips processing PNGs and serves the first available
   JPEG frame as WebP. If weserv fails, the worker can serve a JPEG directly.
   On weserv failure, or with Worker var `WESERV_DISABLED=1`, we fall back to
   the legacy path: tvoe files through `tvoe.live/_next/image` (their widths
   only, their CDN only); TMDB files on that kind's ladder; `original` only
   when the file is known to be within 3840, except logos, posters and stills
   whose originals are not the multi-thousand-pixel backdrops. Stamped answers
   are edge-cached (`caches.default`, `Cache-Control: max-age=86400`) so
   repeats do not re-tax weserv. Free-tier care: ~2500 *uncached* requests /
   10 min / visitor IP ([FAQ](https://wsrv.nl/faq/)); cached hits do not
   count — see `X-KinoPub-Image-Via: weserv|legacy`.
2. **A few seasons, not the whole show** —
   `GET /v1/title/by/kinopub/{id}/seasons/2-4` (also `2,3` or `2&3`). At most
   four. `Accept-Language` picks the only language in the body. Each episode
   has `runtime_min`, `imdb: { value, votes }` when we have it, and
   `skip_intro` / `skip_credits` as flags. The timestamps are not in this
   payload. A cold range is filled from TMDB for that language and kept on the
   title document.
3. **Details, when they are opened** — `/v1/title/by/kinopub/{id}`: what the detail page
   shows first. Heavy, rarely-seen parts (reviews, facts, full cast, awards) are not worth
   fetching until the viewer scrolls to them or opens them — they belong in a separate,
   lazy call, not in the first answer. The page itself now reads
   [`/v2/title`](v2-title.md), one call, not this document.

## Observations (audit 2026-10-03)

**What the app calls today:**

| Call | From | Through | Used for |
| --- | --- | --- | --- |
| TMDB `/3/…`, images `/t/p/…` | app (`TMDBSource`) | this worker as a **plain forwarder** (holds the token, edge-caches `CACHE_TTL_SECONDS` = 6 h; images 7 days) | find by IMDb id, details with appended credits / images / videos / keywords, seasons, people |
| kpapp.link `/kpapi/films/{id}/{facts,images,staff,reviews}` | app (`KinopoiskProxySource`) | direct | facts, stills, cast character names, reviews |
| kinopoiskapiunofficial.tech | app (`KinopoiskSource`) | direct, viewer's own key | details (names, plot, slogan, ratings), staff, awards, stills, facts |
| `/v1/title/by/kinopub/{id}`, `/img/…` | **nobody** | — | resolves TMDB + kpapp facts into a document (v2) kept 30 days in KV, and artwork by id |

- **The app does not ask twice — it asks the expensive way.** It never reads the worker's
  own document or images; it rebuilds the same thing itself from TMDB (through the forwarder)
  and Kinopoisk.
- **The Home banner fetches everything for a logo.** `HomeCatalog.resolveBannerDetails`
  runs, per banner card, kino.pub details **and** `MetadataService.metadata(for:)` — TMDB
  find + details with every append, plus every Kinopoisk endpoint configured — and keeps
  only `titleLogoURL`. `/img/logo/{size}/kinopub/{id}` is one request.
- **The detail page asks for reviews and facts on open**, though they sit at the bottom.
- **6 hours is short for the forwarder.** Titles, artwork and credits change rarely; the
  KV document already lives 30 days. Proposed freshness buckets (1 h / 6 h / 7 d / 30 d)
  and where today's 6 h is actually set: [docs/research/worker.md](../../docs/research/worker.md).

## Next (to be done separately)

1. The app's banner and cards take artwork from `/img/…` by kino.pub id; the banner stops
   calling `MetadataService` for a logo.
2. `/v1/title` answers in the model's own JSON (document v3, below); the detail page asks it
   once; heavy extras move to a lazy endpoint.
3. The app's direct TMDB and kpapp.link calls switch off behind a `FeatureFlag` — **only
   after** (2), or the enrichment disappears in between. Kinopoisk with a viewer's own key
   stays in the app.
4. Freshness-based caching ([docs/research/worker.md](../../docs/research/worker.md)).

**Document v3 — the media model's own JSON, nothing worker-specific:**

```json
{
  "version": 3,
  "ref": {"itemID": 87940},
  "title":    [{"source": "tmdb", "language": "ru-RU", "entity": {"kind": "show"}},
               {"source": "trakt", "entity": {"kind": "show", "seasonCount": 3}}],
  "seasons":  {"2": [{"source": "tmdb", "entity": {"kind": "season", "seasonNumber": 2}}]},
  "episodes": {"2": {"5": [{"source": "tmdb", "entity": {"kind": "episode"}}]}}
}
```

The app decodes `title` / `seasons` / `episodes` straight into `MediaContextDraft` and merges
as it does now. TODO: give the wire types explicit, flat coding keys first (`release:
"2020-08-14"` rather than Swift's synthesized enum shape; a genre as its id), so this worker
writes plain JSON; decide what of the lazy extras (cast, facts, reviews) become model types.

**Trakt.** Its public data needs only an app key — seasons, episodes and their air dates, a
show's status, ratings, related titles — so it belongs here under the owner's key. What is a
person's (watched history, scrobbling, recommendations) needs their own OAuth and is the app
talking to Trakt directly; not planned. How kino.pub's own Trakt link works (by the owner's
account: it syncs watches, takes ratings, season data and air dates from Trakt) is not
verified — `docs/providers/trakt.md` comes first, before any integration (AGENTS.md).

