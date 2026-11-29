# YouTube videos in our player

Title page «Трейлеры и видео»: TMDB's YouTube videos opened the YouTube app (tvOS) or site
(iOS, Mac). Sasha (2026-11-29) wants them in the same system player as everything else, on
every platform, quick to start, with a glass Play + spinner on the card while it resolves and
later a circular progress like the App Store's downloads. This note compares the ways to get
a YouTube video into `AVPlayer` and records what the prototype does.

Prototype: `FeatureFlag.youTubeInAppPlayer` (Settings › Diagnostics, off by default).
`YouTubeStreamResolver` (PiraticMetadata) → `ExternalVideo` (KinoPubBackend, a
`PlayableItem`) → `Route.trailerPlayer` / the Mac player window → `PlayerManager` trailer mode
→ `HLSMasterResourceLoader` with `YouTubeHLSMaster.filtered`. A failure or 10 s without an
answer opens YouTube as before.

## What the reference apps do (checked in their sources, 2026-11-29)

| App | YouTube playback |
| --- | --- |
| Plozz | Opens `youtube://` / the web page; no built-in playback, alert when YouTube is missing. Same as ours before. |
| Rivulet | No YouTube; trailers are Plex extras. |
| Yattee | Never talks to YouTube itself: an Invidious / Piped instance or its own Yattee Server (yt-dlp) returns stream URLs; playback is MPV (MPVKit), which plays DASH. |
| SmartTubeIOS | Own InnerTube layer. tvOS: the **VISIONOS** client first (yt-dlp's JS-less Apple client) — after seeding a watch-page session it returns `hlsManifestUrl`, H.264 to 1080p, no PO token; the master is filtered to H.264 ≤ 1080p because tvOS picks VP9 variants it then cannot decode. iOS/macOS add WKWebView extraction, BotGuard PO tokens (JavaScriptCore), muxed 360p fallback. |
| Unwatched | Copies SmartTube's layer. iOS/Mac default to the YouTube web player in a WKWebView; AVPlayer is a debug option. Its tvOS resolver uses iOS/Android clients only and ends at **360p muxed**: without a PO token the HD adaptive streams are throttled to about a third of realtime and need closed byte ranges AVFoundation does not send (`TvStreamResolver.swift`). It predates the VISIONOS client. |

## Approaches

| Approach | tvOS | System player | Quality / start | Cost and risk |
| --- | --- | --- | --- | --- |
| Open the YouTube app / site (before) | yes | no | YouTube's | Leaves the app; RU needs VPN anyway |
| IFrame Player API / embed in WKWebView | **no** (no WebKit) | no, YouTube's controls | good | The only path within YouTube's terms. iOS/Mac only; same RU block, and proxying a whole web page is harder than a stream |
| Invidious / Piped instance | yes | yes for HLS / 360p muxed; DASH needs composing | instance-dependent | Public instances come and go and are blocked by YouTube; reliable only self-hosted. `local=true` proxies the video through the instance — that is a Russia answer if we ever host one |
| Own server running yt-dlp | yes | yes | good | A VPS (Workers cannot run yt-dlp). URLs are bound to the server's IP, so the server must also relay the video |
| **On-device InnerTube, VISIONOS → HLS** (chosen) | yes | **yes, native HLS + ABR** | 1080p H.264, first frame after the first segment | ~300 lines, no dependency. Private API: client names/versions move and get fixed after yt-dlp. Against YouTube's terms; fine for personal/TestFlight builds (AGENTS › distribution), an App Store risk |
| Same, iOS / Android clients → adaptive DASH in `AVMutableComposition` | yes | yes | throttled without PO token | Unwatched's fallback; not worth it while VISIONOS answers |
| DASH → synthetic HLS via resource loader | yes | yes | good | Large (SIDX parsing, byte-range segments) and still needs unthrottled URLs. Only if HLS disappears |

AVPlayer cannot play DASH or YouTube's SABR; it can play YouTube's own HLS master. That is
why the VISIONOS client is the one that matters: it is the only token-free client that
still gets an HLS master for ordinary uploads.

## Resolving (what the prototype does)

1. `GET https://www.youtube.com/watch?v=<id>&bpctr=9999999999&has_verified=1` with the
   consent cookie `SOCS=CAI` and a Safari UA → `VISITOR_DATA` from `ytcfg`. Without it the
   player call answers `LOGIN_REQUIRED` («confirm you're not a bot») for public videos. Once
   per app run.
2. `POST https://www.youtube.com/youtubei/v1/player` as `VISIONOS 1.02` (client 101) with
   `X-Goog-Visitor-Id` → `streamingData.hlsManifestUrl`, `expiresInSeconds` (~6 h).
3. If that has no HLS: the `IOS` client on `youtubei.googleapis.com`.
4. The master goes through `HLSMasterResourceLoader` (`piratic-hls://`) and
   `YouTubeHLSMaster.filtered`: H.264 (`avc1`) variants ≤ 1080p, `EXT-X-MEDIA` audio kept,
   URIs absolute. Variants and segments go straight to googlevideo with the client's
   User-Agent (`AVURLAssetHTTPUserAgentKey`). SmartTube reports that the UA matters and that
   `AVURLAssetHTTPHeaderFieldsKey` did not carry it reliably, so it proxies variant playlists
   through its loader too (`YTHLSProxyLoader`); if segments 403, do the same.

Resolved streams are cached per video until 60 s before expiry; concurrent asks share one
request, so a hover/focus prefetch (`YouTubeStreamResolver.prefetch`) and the press that
follows cost one resolve.

**Not verified yet:** the network probe on Sasha's Mac was blocked by its automatic safety
check (the script poses as YouTube's clients). Whether VISIONOS still answers from his network,
how long seed → player → master → first segment takes, whether the UA is enforced and
whether the URL carries the resolving IP — all open until the probe or the app runs.

## Russia

YouTube and googlevideo are slowed/blocked in Russia, and the iframe API is no exception.
The stream URL carries the address that resolved it (`/ip/<addr>/` in the manifest path), so
**resolve and playback must leave through the same egress**. Options, cheapest first:

1. **The viewer's VPN** (system-wide, many kino.pub users have one): works with the prototype
   as is. A failure falls back to the YouTube app, which needs the same VPN.
2. **App-level proxy setting** (HTTP/SOCKS host:port): `URLSessionConfiguration
   .connectionProxyDictionary` covers the resolve, but `AVURLAsset` has no proxy option, so
   every playlist *and segment* would go through the resource loader on a proxied session.
   For trailers (a few MB) that is affordable; it is the same loader we have, extended to
   variant and segment URIs.
3. **Worker relay** (`workers/tmdb-proxy`, or a separate one on piratic.watch): the worker
   resolves and relays all video bytes. Cloudflare egress IPs vary between requests (IP
   binding breaks), Cloudflare's terms restrict serving video from Workers, and the whole
   bitrate passes through it. Not recommended; a small VPS (Invidious with `local=true`, or a
   yt-dlp relay) is the honest version of this.

## Card UX

- Now: the press turns the card's YouTube button into the glass Play with the system spinner
  (`LandscapePlayGlyph.loading`; tvOS `TVUIKitMediaItemOverlayView.centerSpinner`), shown at rest
  too until the player opens.
- Next (Sasha will send the reference): a determinate ring like the App Store download
  button. Its honest measure is the buffer: build the `AVPlayerItem` off-screen, show
  `loadedTimeRanges` against the seconds AVPlayer needs to start
  (`preferredForwardBufferDuration`, or `isPlaybackLikelyToKeepUp`), then hand the *same*
  item to the player so nothing reloads. That needs `PlayerManager` to accept a prepared
  item instead of building its own.
