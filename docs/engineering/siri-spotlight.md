# Siri, Spotlight and Siri Suggestions

How Piratic gives the system its titles, what Apple recommends (WWDC24–WWDC26, iOS/macOS/tvOS
27 SDK), and what is built. Code: `Piratic/Services/SystemIntegration/`.

## Apple guidance, in short

| Goal | Apple's tool | Notes |
| --- | --- | --- |
| Titles in system Spotlight with poster + meta line (Infuse, Showline, Konsensus) | App Intents `AppEntity` + `IndexedEntity`, `CSSearchableIndex(name:).indexAppEntities(_:)` | Spotlight draws title / subtitle / image from `displayRepresentation` and prefers it over `attributeSet`. Use a **named** index. Index what the person interacts with, update on change, delete on removal. The image must be readable from the index (a local file), not a remote URL. |
| Tap on a result opens the title | `OpenIntent` whose `target` is the entity (one per entity type) | The system foregrounds the app, then runs `perform()`. `TargetContentProvidingIntent` (26.0, not macOS) only routes to a scene. |
| Siri / Apple Intelligence know the title on screen | `NSUserActivity.appEntityIdentifier` on a page dedicated to one item; 27 adds view annotations (`.appEntityIdentifier(_:)`, collection `.appEntityIdentifier(forSelectionType:)`) | Onscreen awareness. Not search-eligible when the entity is already indexed (duplicates). |
| «Resume X» Siri Suggestions in Spotlight and on the Lock Screen (Apple TV app) | Donate the action the viewer took in the UI: `IntentDonationManager.shared.donate(intent:)` | Donate only UI-initiated actions, never what Siri ran; excessive donations are ignored. Apple TV's own rows come from its TV-provider integration, which third-party apps do not get. |
| Spoken / typed names → entity | `EntityStringQuery.entities(matching:)`; `IntentValueQuery` for server-side catalogues | `suggestedEntities()` feeds Shortcuts and App Shortcut phrases. |
| Apple Intelligence understands the app as a video app (27) | `.video` app schema domain: entities `movie`, `tvShow`, `tvSeason`, `tvEpisode`, `freeformVideo`, `contentCreator`, `person`; intents `playContent`, `playTrailer`, `addToWatchList`, `removeFromWatchList`. Use-case group = `playContent` + an `IntentValueQuery`. | `@AppEntity(schema: .video.movie)` / `@AppIntent(schema: .video.playContent)`; Xcode templates via `video_`. Entity schemas feed the Spotlight *semantic* index with attribution. Needs the 27 SDK and `@available(… 27, *)`. |
| Now Playing (27) | `NowPlaying` framework: `MediaSession`, `MovieContent` | Replaces `MPNowPlayingInfoCenter` pushes; not adopted yet — the player uses AVKit's own. |

Sources: WWDC26 sessions 240 (App Schemas), 343 (advanced App Intents for Siri and Apple
Intelligence), 345 (new App Intents capabilities), 312 (NowPlaying); Apple docs *Making app
entities available in Spotlight*, `OpenIntent`, `TargetContentProvidingIntent`, *App schema
domains › Video*.

## What is built

- **`TitleEntity`** — a title by kino.pub id; name, original names, `MediaCard.listMetaLine`
  (the catalogue list row's meta line, never a new format), synopsis, poster file.
  `IndexedEntity` on iOS and macOS (Core Spotlight has no system search on tvOS).
- **`TitleSpotlightIndex`** — after each `ContentStore` save (coalesced 3 s), indexes the
  personal rows: Continue Watching, watchlist, unfinished series, bookmarks (all folders),
  history; at most 300 titles. Posters are copied to `Application Support/SpotlightPosters`.
  Unchanged sets write nothing; titles that left every row are deleted. Sign-out clears the
  index and the posters.
- **`OpenTitleIntent`** (`OpenIntent`) — Spotlight result → `SystemRoute` → `TopShelfRouter`
  (`.title`), the same path as a Top Shelf card and a notification tap.
- **`ResumeTitleIntent`** — donated when the viewer starts a `.media` play from the app
  (`PlaybackSession.play` with a route token); running it resumes like the Continue Watching
  card (`TopShelfRouter`, `.play`). App Shortcuts phrases: «Resume / Continue <title> in
  Piratic». Sign-out deletes the donations.
- **`TitleUserActivity`** — the title page's `NSUserActivity` (`com.soda.kinopub.title`):
  `appEntityIdentifier`, prediction, Handoff; not search-eligible.
- `piratic://title/<id>` and `piratic://play/<id>` now open on every platform, not only tvOS.

## Not yet

- `.video` schemas (`@AppEntity(schema: .video.movie / .tvShow)`, `playContent` +
  `IntentValueQuery`) once the 27 SDK's required properties are checked against the
  interface; gated `@available(iOS 27, macOS 27, tvOS 27, *)`.
- `IndexedEntityQuery` (27) so the system can ask for a re-index.
- View annotations (27) on Home / Library cards.
- Russian App Shortcut phrases (`AppShortcuts.xcstrings`).
