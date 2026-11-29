# Okko (okko.tv)

Sasha asked for Okko's ratings on 2026-11-29 («окко да давай через русский»). Measured that day through the worker's RU proxy (exit 46.150.246.110).

## Access

- okko.tv answers only Russian addresses. From Dubai it shows an error page, and it answers the RU proxy exit with 403 «Отключите VPN или расширения» (Servicepipe, `x-sp-crid`).
- Its API `api.okko.tv/screenapi` answers that same exit **keyless and without a session**: `GET /screenapi/v5/noauth/moviecard/web/1?elementAlias={alias}&elementType=SERIAL|MOVIE&minProducts=true`. Status `0` = found, `205` = unknown alias. About 400 KB a card.
- Cloud containers, the Mac's device shell and (from Dubai) the built-in browser can't reach it: probe with the worker's `GET /v1/okko/probe?u=https://api.okko.tv/…&grep=&ctx=`.
- The Android script Sasha linked (Numenorean/OKKOTV, 2020) signs requests with a key from the decompiled app and logs in with someone else's account. It isn't used.

## Fields

| Field | Meaning |
|---|---|
| `element.averageRating` | Okko viewers' average out of 10, no vote count anywhere |
| `element.imdbRating` | a copy of IMDb's |
| `element.reviews[]` | `author`, `date` (ms), `verdict` (headline), `text`, `authorRating` 1…10, `likes`, `dislikes`, `reviewType` |
| `element.inSubscription`, `contentState.purchaseRequiredStates` | e.g. `["SVOD"]` |

There are no Kinopoisk or IMDb ids in the card. The alias comes from Kinopoisk's own Okko link (poiskkino `watchability`: `okko.tv/serial/metod-frejjda`). Titles Kinopoisk doesn't link to Okko aren't found. Collections inside the card carry `averageRating` of their own, so the worker picks the element whose `alias` is ours.

## Our code

- Worker `src/okko.js`: `GET /v1/okko?kp=` → `{ alias, type, url, title, score, imdb, inSubscription, paid, reviews }`, KV `okko:kp:{kp}` a day.
- App `PiraticMetadata/Okko/OkkoSource.swift`: score tile in «Зрители» (`/ 10`, no votes), reviews after soap4.me's. Settings › Integrations › Okko.
