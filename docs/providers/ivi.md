# Иви (ivi.ru)

Sasha sent ivi's partner API doc on 2026-11-29 and asked what we can use. Measured from Sasha's Mac (Dubai) and from the worker (Cloudflare) the same day.

## Access

- Base `https://api.ivi.ru/mobileapi`. Officially `app_version` is issued by an ivi manager; the web app's own `app_version=870` (what www.ivi.ru sends) works for every catalogue command without an agreement.
- Answers abroad and to Cloudflare's addresses. The worker's RU proxy (`api.ivi.ru` in `RU_HOSTS`) is only a fallback.
- Cloud containers and the Mac's device shell are blocked by their allowlists: probe in the built-in browser on Sasha's Mac.
- Playback is not possible: `/video/get/v7` answers «session parameter is required» and also wants a request signature (`sign`). Watching means opening ivi's page or app.

## Matching

- No lookup by external id: a `kp_id` filter on `/catalogue/v7` is ignored.
- Every film (`kind` 1), compilation/series (`kind` 2) and episode carries `kp_id`. The worker searches `/search/v7/?query=<Russian name>` (then the original name) and keeps the hit whose `kp_id` is ours. `fields=` trims the answer.

## Fields we use

| Field | Meaning |
|---|---|
| `ivi_rating_10`, `ivi_rating_10_count` | ivi viewers' score out of 10; the count only above 9 votes |
| `rating.ready.{director,actors,story,pretty}` | shares (0…1) of what voters liked, not scores; `main` = `ivi_rating_10` |
| `content_paid_types` | `AVOD` free with ads, `SVOD` subscription, `TVOD` rent, `EST` buy; `[]` for unavailable |
| `share_link`, `hru` | the title's page, `https://www.ivi.ru/watch/{hru}` |
| `available_in_countries` | ISO codes (very long; not stored) |
| `kp_rating`, `imdb_rating` | copies; we have our own |

`/compilationinfo/v5/?id=` adds `seasons`, `seasons_content_total`, `has_upcoming_episodes`; `/videofromcompilation/v7/?id=&season=` lists episodes with their own paid types.

## Our code

- Worker `src/ivi.js`: `GET /v1/ivi?kp=&ru=&title=&year=&series=&kinopub=`, KV `ivi:kp:{kp}` for a day, title_key `ivi` = `compilation/{id}` or `video/{id}`. `/v1/watch` adds ivi's kinds to the «Иви» row with ivi's page.
- App `PiraticMetadata/Ivi/IviSource.swift`: the score tile in «Зрители». Settings › Integrations › Иви.

## Okko (looked at the same day)

Already listed in «Где смотреть» through poiskkino's links. okko.tv's own client calls `api.okko.tv/screenapi/v5/noauth/moviecard/web/1?elementAlias=&elementType=` with an anonymous session id; okko.tv shows an error page from Dubai. The Android-app login script Sasha linked (Numenorean/OKKOTV, 2020) signs requests with a key from the decompiled app and logs in with someone else's account: not used. Okko ratings are not done yet.
