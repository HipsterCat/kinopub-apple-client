# Worker moved

The Cloudflare worker (`workers/tmdb-proxy`), its deploy workflow and the data tools
(`tools/home-curator`, `kinopoisk-metadata`, `kinopub-snapshot`, `metadata-ingest`, `sakhtv`, `tvoe`)
live in the private repo **HipsterCat/piratic-watch** since 2026-11-30, at the same paths and
with their history. Paths like `workers/tmdb-proxy/src/must.js` in code comments and docs refer
to that repo. Worker changes go there; pushing to its `main` deploys.

The app only knows the deployed URL (`TMDBProxyBaseURL` in `Piratic/Info.plist`); nothing here
builds or deploys the worker any more. The worker keeps its own copy of
`Packages/PiraticMedia/Sources/PiraticMedia/Resources/genres.json`: when you change the app's
table, copy it to `workers/tmdb-proxy/src/genres.json` there too.

The app reaches the worker at **https://api.piratic.app** (`TMDBProxyBaseURL` in `Piratic/Info.plist`,
since 2026-11-30). The old `kinopub-tmdb-proxy.traneblow1nd.workers.dev` stays on for older builds.
