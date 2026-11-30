# soap4.me

Subscription TV-series service (Sasha, 2026-11-29: «Встроим и его? Оценки оттуда, как провайдера»).
API as the TVML app [a-ignatov-parc/tvos-soap4.me](https://github.com/a-ignatov-parc/tvos-soap4.me)
calls it (`src/request/soap.js`). Probed anonymously from Sasha's Mac on 2026-11-29 (the cloud
container's proxy does not reach the soap4 hosts). Never commit a token or password.

**Verdict:** unlike SakhTV, the catalogue is public and carries **real ids** (imdb, kinopoisk, tvdb,
tvmaze), all in one call. Ratings, show reviews and per-episode ratings need no account. Films,
streams, trailers and episode comments need a signed-in token.

## Hosts and headers

- API `https://api.soap4uand.me/v2` (the old `https://api.soap4.me/v2` answers the same).
- Headers the TVML app sends: `User-Agent` and `X-User-Agent` = `ATV: soap4atv {version}`,
  `X-Api-Token: {token}` once signed in. POST bodies are `application/x-www-form-urlencoded`.
- Site `https://soap4.me/` (also `soap4youand.me`). Covers on `covers.soap4uand.me/soap/{sid}.jpg`
  and `/soap/big/{sid}.jpg`.
- Numbers arrive as **strings** (sid, year, ratings, votes); episode `rating` is a float.

## Anonymous endpoints (200 without a token)

| Endpoint | Answer |
| --- | --- |
| `GET /soap/` | Every series (2 179 on 2026-11-29, 1.28 MB): `sid, title, title_ru, year, likes, episode_runtime, country, status (0 running · 1 ended · 2 closed), network, imdb_id, imdb_votes, imdb_rating, kinopoisk_id, kinopoisk_votes, kinopoisk_rating, tvdb_id, tvmaze_id, soap_rating, soap_votes, updated (unix), trailers, genres[], covers{small,big}`. No `link`/`url_name` |
| `GET /soap/description/{sid}/` | The same plus `link` (`https://soap4youand.me/soap/{title with spaces as _}/`), `description` (ru), `4k`, `user_rating` (empty anonymously), `reviews` (count), `actors` |
| `GET /episodes/{sid}/` | `{episodes[], covers}`; episode `sid, episode, season, title_en, title_ru, spoiler (en synopsis), first_aired, rating, votes, screenshots{small,big}` (null on some). No `eid`, files or hash anonymously |
| `GET /reviews/{sid}/` | `[{id, text (ru), date (unix), review_likes, review_dislikes, user_rated, user}]` |
| `GET /search/?q=` | `{series, episodes, movies, persons}`; series hits with ratings, `score`, `watching` |
| `GET /shedule/{sid}/` | `[{short:"s08e22", title, date:"dd.mm.yyyy", season, episode}]` |
| `GET /soap/recommendations/{sid}/` | `[{sid, title_en, title, title_ru, imdb_*, kinopoisk_*, soap_rating, soap_votes, covers}]` |
| `GET /soap/genres/`, `/soap/countrys/` | Filter values |
| `GET /auth/check/` | `{loged:0, logged:0, token}`: hands out an anonymous session token |

## Signed-in endpoints (401 "unauthorized/token problems" anonymously)

| Area | Endpoint |
| --- | --- |
| Sign-in | `GET /auth/check/` first: anonymous `token` + `PHPSESSID` cookie. Then `POST /auth/ {login, password}` with that token in `X-Api-Token` and the cookie → `{ok, token, sid, till (unix), 4k, login, …}`; 403 with a JSON reason on bad credentials. Afterwards comments and files need **both** the login token and the `PHPSESSID` cookie (checked 2026-11-29). `POST /auth/logout/`. Family accounts: `/family/`, `/family/set/{fid}/` … |
| Films | `GET /movies/`, `/movies/popular/`, `/movies/description/{id}/` … |
| My shows | `GET /soap/my/`, `POST /soap/watch/{sid}/` · `/soap/unwatch/{sid}/`, `GET /shedule/my/` |
| Play | `POST /play/episode/{eid}/ {eid, hash}` with `hash = md5(token + eid + sid + file.hash)` → `{ok, stream, subs{available, …}, start_from, poster, title}`. The stream (`storage.soap4youand.me/…/{eid}/…`, 302 to `cdn-rN.soap4youand.me`) is a progressive faststart MP4 with byte ranges, **not bound to the caller's address** (the worker's link played from the Mac), so AVPlayer plays it as is; files per episode `{quality 1 SD · 2 HD · 3 FullHD · 4 UHD, translate 1 original · 2 original+subs · 3 localization+subs · 4 localization, hash}` |
| Progress | `POST /play/episode/{eid}/savets/ {eid, time}`; `/episodes/watch/{sid}/{s}/{e}/`, `/episodes/watch/full/{sid}[/{s}]/` and `unwatch` |
| Votes | `POST /rate/soap/{sid}/{n}/`, `/rate/episode/{sid}/{s}/{e}/rating/{n}/`, `/rate/review/{rid}/like|dislike/` |
| Trailers | `GET /trailers/{sid}/`, `POST /play/trailer/{tid}/` |
| Comments | `GET /comments/{sid}/{s}/{e}/` → `[{cid, parent ("0" top level), date (unix), text, rating, login, my, voted}]`. Free for any account (the site shows them without a subscription) |
| Episodes, signed in | `/episodes/{sid}/` adds `comments` (count), `files[{eid, hash, quality, translate}]` (one eid per audio × quality), `my_rating`, `start_from`, `watched` |

## Links

`link` from the description, on soap4.me. Anonymously only House M.D. opens (a demo page); other
pages answer 404 until signed in, so the link is for subscribers.

## What we use

- Worker `src/soap4me.js`: the catalogue in D1 `soap4me_title` once a day (cron), matched by id;
  `GET /v1/soap4me?imdb=&kp=&tvdb=&tvmaze=&kinopub=` reads the description and reviews live when a
  title opens (12 h cache) and writes the fresh numbers back; `GET /v1/soap4me/{sid}/episodes`
  (12 h cache, no crawl). «Где смотреть» lists soap4.me for the series it carries.
- Sign-in from the worker with Sasha's account (secrets `SOAP4ME_LOGIN` / `SOAP4ME_PASSWORD`,
  `src/soap4meauth.js`); the session (token + cookies) is kept in KV a week and renewed on 401.
  `GET /v1/soap4me/{sid}/comments/{s}/{e}` (12 h cache).
- `GET /v1/soap4me/{sid}/play/{s}/{e}[?eid=]`: files (quality, audio kind, no hashes) and the
  stream of `eid` or the best. `POST /v1/soap4me/{sid}/progress/{s}/{e} {eid, time, watched?}`
  saves the position (`savets`) and marks the episode seen. **Bearer `ADMIN_TOKEN` only** (404
  otherwise): it is a paid account. The signed-in episode list carries each episode's files
  (no hashes) for the app's picker.
- App: «Смотреть на soap4.me» in the episode's menu (a voice / quality submenu when there is a
  choice; the pick is remembered), only on a device holding the worker's admin token. Our player
  opens the MP4 as an external video (trailer mode, kino.pub untouched), from soap4.me's
  `start_from`, and reports the position every ~30 s, on close and at the end (seen past 90 %).
- Subtitles: soap4.me has no separate subtitle files in its API; they are the files with
  `translate` 2 / 3 (an account setting on the site must allow them).
- New episodes (Sasha, 2026-11-30, through the API, not the personal RSS of torrents): the
  series catalogue is read every 3 h; a series whose `updated` moved has its cached episode list
  dropped. In the app an episode kino.pub lacks but soap4.me has files for shows Play and plays
  from soap4.me (rail card and its menu).
- Films: GET /movies/ signed in (4K plan) → D1 `soap4me_movie` daily, «Где смотреть» for films.
