# Must (mustapp.com)

Social watch-list app, strong in Russia. Unofficial: the JSON API its web site calls
(`https://mustapp.com/api`), probed 2026-11-29 from a signed-in browser. Worker route:
`/v1/must` (`workers/tmdb-proxy/src/must.js`).

## Access

- Every public endpoint below answers **without** a token. The worker still sends the secret
  `MUSTAPP_BEARER` as header `Bearer` (the site does; it only adds `you_follow`/`follows_you`).
- Headers the site sends: `Content-Type: application/json;v=1873`,
  `X-Client-Version: frontend_site/2.24.3-395.395`, `X-Requested-With: XMLHttpRequest`.
- `Accept-Language: ru` gives Russian titles and overviews («Начало»), `en` English ones.
- mustapp.com refuses the cloud containers' proxy: probe from the Mac (built-in browser).

## Endpoints

| Call | Gives |
| --- | --- |
| `GET /products/{id}` | `id, type (movie/show), title, release_date, runtime (s), poster_file_path, trailer_url, genres[ids], rate {imdb, mustapp, rotten_tomatoes}` + `movie` or `show` `{overview, watch_count, want_count, reviews_count, cast, crew, soundtrack_url}`; a show adds `status, finish_date, seasons [{season_id, number, episodes[ids]}]` |
| `POST /products {ids:[…]}` | short titles (no `rate`, no counts) in one call |
| `POST /search {query, types:["products"]}` | ids only (`products`, also `persons`, `users`… when asked) |
| `GET /products/{id}/watches?limit=&offset=&with_reviews=true` | films: `{total, watches:[{watched_at, rate 1–10, review {body, reviewed_at}, user {id, uri, name, is_private}, discussion {likes_count, replies_count}}]}`, newest first |
| `… &with_rates=true` | the same, rated ones: `total` = number of rates. `limit` 100 at most (more is a 400). For a show this is only the whole-show rates (The Boys: 210) |
| `GET /products/{id}/seasons/watches?…&with_rates=true` | a show's rates per season (`season.number`): the bulk (The Boys: 19 855 from 8 597 people) |
| `GET /products/{id}/seasons/watches?…` | the series form, each item adds `season {id, number}` |
| `GET /products/{id}/streamings` | `[{name, type (itunes, google_play, netflix…), subscription_required, coming_soon, link, links [web/ios/android], price {min, max, currency_code}}]` for the **caller's IP country** (no parameter changes it) |
| `GET /users/uri/{name}` | profile by handle |
| `POST /users/id/{id}/products?embed=review {ids}` | that user's status/rate/review per title |
| `POST /users/id/{id}/shows/watched_stats {ids}` | that user's series progress |

Not usable: `GET /search` (405), `/import` (writes to the account: IMDb/Letterboxd CSV import).
Images: posters `https://media.mustapp.me/must/posters/w342{poster_file_path}` (TMDB file names),
people `https://media.mustapp.me/must/persons/photo/w154{image_uri}`.

## Ids

No TMDB / IMDb / Kinopoisk ids anywhere in the answers. The worker matches by search on the
given names, then type, year (±1), exact name (en or ru) and film runtime (±5 min). Must keeps
a film and a series of the same show apart («Слово пацана» exists as both).

## In D1 (cron)

`src/mustcatalog.js`, own trigger `2-57/5 * * * *` (Workers Free: 50 subrequests a run, the
quarter-hour cron already uses its own). Each run ≤ 44 Must calls, ~8 cards: search on the Russian
name (then the original), batch, pick with a name match required, then the title and its rate count.
Tables `must_fetch` (queue: kinopub_id → must_id, found / missing / error, next_at) and `must_title`
(score, rates, IMDb/RT relayed, counters); `title_key` / `title_score` source `must`. Found titles
are read again after 30 days, misses after 60. A 403/429 pauses the crawl for an hour.
`/v1/must?kinopub=` or `imdb=` answers from D1 before any live search.

## Worth it for us

- Must score: OURS, not `rate.mustapp` (2026-12-01). `rate.mustapp` is neither the plain mean nor a fixed Bayesian average (Tough Kids: 238 rates, mean 8.12 → 7.97; Kids (101): 7.71 → 7.36; Kids (1196): 7.14 → 7.36), is null on small titles (Пацаны с Дыбенко: 27 rates, mean 8.67) and on many big ones (Anora: 10 498 rates), and Must's app does not show it (it shows a personal «Must Match», not in the public API). The worker reads every rate (films; shows: show + seasons) and scores with IMDb's published weighted formula WR = (v·R + m·C)/(v+m), m = 50, C = mean of all rates read (piratic-watch `src/mustrates.js`); per-season scores the same way. IMDb's own weighting is undisclosed: this is the public approximation.
- Reviews from viewers, many in Russian: belong under «Зрители».
- Streamings: thinner than JustWatch and tied to the worker's colo country; adds the store ids
  (iTunes `id528188765`, Netflix title id) in direct links.
