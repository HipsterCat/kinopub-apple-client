# Measuring scroll, hitch and artwork

A repeatable way to put numbers on the lag around Home scrolling and backdrops.
Research that led here: [docs/research/performance.md](../research/performance.md).
This file is the playbook. Numbers in the results table are evidence, not product rules.

**Always label the machine.** Simulator hitch ratios are not device hitch ratios. An
Apple TV 4K 1st gen and an M4 Mac are different instruments.

## 1. Build Release

Instruments and `xctrace` are only honest on a Release binary. Debug keeps the
debug dylibs, disables some inlining, and inflates hitch time.

```bash
xcodebuild \
  -project Piratic.xcodeproj \
  -scheme Piratic \
  -configuration Release \
  -destination 'platform=tvOS Simulator,name=Apple TV' \
  -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Destinations that matter:

| What you are measuring | Destination |
| --- | --- |
| Apple TV 4K (device) | `platform=tvOS,name=Apple TV 4K` (or the device UDID) |
| Apple TV simulator | `platform=tvOS Simulator,name=Apple TV` — **label as simulator** |
| iPhone | `platform=iOS,name=iPhone …` |
| iPhone simulator | `platform=iOS Simulator,name=iPhone 17 Pro` |
| Mac | `platform=macOS,arch=arm64` |

UI performance tests (`PerformanceUITests`) run in **Debug** on purpose: the
fixture roots (`-PIRATICTemplatesGallery`, `-PIRATICDetailFixture`) compile out
of Release. Use them for a CI / simulator baseline. Repeat the same walks in
Instruments on a Release device build with a real session.

## 2. Signposts

Subsystem **`com.soda.piratic.perf`**. Zero cost unless a recording or an
`XCTOSSignpostMetric` is attached (`OSSignposter.isEnabled`).

| Category | Interval name | What it covers | Where |
| --- | --- | --- | --- |
| `artwork` | `artwork.request` | Nuke fetch + decode. End message: `tier pxWxH bytesB` (`memory` / `disk` / `network` / `full` if no target size) | `Artwork.tracedResponse` |
| `artwork` | `artwork.display` | Event: the bitmap was assigned to a view | `Artwork.noteDisplayed` |
| `hero` | `hero.page` | Home hero turned to another title (tvOS `TVPageHeroBackdropView`, iOS/Mac pager) | `TVPageHero.swift`, `HomeHeroCarousel.swift` |
| `hero` | `hero.backdrop` | tvOS title-page backdrop load + crossfade | `PageBackdropHost.show` |
| `scroll` | `scroll.home` | One interval per scroll gesture: begin on first move, end on settle (`didEndDecelerating` / `didEndScrollingAnimation` / ~80 ms idle) | `TVPageCollectionViewController`, `MediaRowsView`, Mac `ScrollMemory` |
| `scroll` | `scroll.season` | One interval per gesture: Rivulet CADisplayLink fold (begin on start, end on settle) and horizontal episode/tab scroll | `RivuletSeasonRail`, numbered `TVSeasonRail` |
| `page` | `page.title` | Navigation push of a details route → first painted item | `NavigationState`, `MediaItemView` |
| `page` | `page.search` | Search tab selected → first on-screen layout | `TVSearchChrome.takePrepared` → host on-screen layout |
| `page` | `page.resize` | iPad / Mac window size bucket changed, then 0.3 s settle | `MediaRowsView` |

Instruments → **os_signpost** instrument → filter subsystem `com.soda.piratic.perf`.
The Points of Interest template only shows the `.pointsOfInterest` category; ours
are named categories, so add the os_signpost instrument (or Time Profiler with
signposts overlay).

```bash
log stream --predicate 'subsystem == "com.soda.piratic.perf"' --style compact
```

## 3. Instruments templates (Release, device)

Run each scenario below twice: **cold** (kill the app, empty artwork cache via
Settings › Storage › clear, or a fresh install) and **warm** (same walk again).

| Template | What to read | Confirms |
| --- | --- | --- |
| **Animation Hitches** | Hitch time ratio (ms/s), hitch count, longest hitch. For the worst hitch: commit vs render | User-visible jank |
| **Time Profiler** | Main thread, invert call tree. Look for `ImageIO` / `CGImageSource`, `CA::Layer::prepare_commit`, `UIVisualEffectView`, `AG::Graph` / SwiftUI body | Decode vs layout vs SwiftUI |
| **SwiftUI** | Body counts for `HeroBackdrop`, `CompactHeroPicture`, `MediaItemView`, `PageBackdropHost` during one swipe / one Down | Per-frame rebuild (H3, H5) |
| **Allocations** | Persistent growth; `CG raster data` / ImageIO peaks | Full-res decode (H1) |
| **VM Tracker** | IOSurface / dirty memory while turning the hero 10 times | H1 / H2 resident size |
| **Core Animation** | Color Offscreen-Rendered (or Simulator ▸ Debug ▸ Color Off-screen Rendered) | Shadows without `shadowPath` (H4) |

On a device, also: Xcode Debug ▸ View Debugging ▸ Rendering ▸ Color Offscreen-Rendered.

### What to write down, every run

| Field | Unit |
| --- | --- |
| Machine | `Apple TV 4K 1st gen` / `iPhone 17 Pro` / `Mac Studio 5K` / `tvOS Simulator 27.2` |
| Build | Release / Debug, git SHA |
| Cache | cold / warm |
| Hitch time ratio | ms/s (Animation Hitches) |
| Max hitch | ms, and commit vs render |
| Time to backdrop visible | ms (`hero.page` or `hero.backdrop` or `page.title`) |
| Decoded image memory | MB (`artwork.request` end `bytes`, Allocations `CG raster data`, Settings › Storage) |
| `artwork.request` tier | `memory` / `disk` / `network` on each hero turn — `disk` on every turn is a cache miss |

## 4. Scenarios

Walks are the same as `PerformanceUITests`. On a device, do them with the remote
or a finger, on a signed-in account.

### A. Home shelves — down and back up

- **tvOS:** Watch Now. Focus on a hero button. Down through five rows, Up back.
  Fixture stand-in: `-PIRATICTemplatesGallery`.
- **iPhone:** Fast vertical flick through Home, then back to the top.
- **Mac:** Trackpad scroll through Home, then back.

Signposts: `scroll.home`. Metrics: hitch ratio on device (Animation Hitches);
on tvOS XCTest, `XCTOSSignpostMetric` duration of `scroll.home` +
`artwork.request`; on iOS also `scrollingAndDecelerationMetric`.

### B. Hero carousel paging × 10

- **tvOS:** Focus Next, Select ten times (or Right past Next). Fixture:
  `-PIRATICTemplatesGallery -PIRATICTemplatesHero`.
- **iPhone / Mac:** Swipe the Home hero sideways ten titles.

Signposts: `hero.page`, `artwork.request` (look at `bytes` and `tier`).

### C. Title page open + season / episode rail

- **tvOS:** Open a series. Wait for Play. Down onto the season rail, Right along
  four episodes, Menu back to Play. Fixture: `-PIRATICDetailFixture seasonStrip`
  and, to hit the CADisplayLink slide, `-featureFlag.rivuletSeasonRail <true/>`
  (plist boolean; a string `YES` is ignored and the flag stays off).
- **iPhone:** Open a series from Home, scroll the episode row.

Signposts: `page.title`, `hero.backdrop`, `scroll.season`.

### D. Search tab first paint (tvOS)

From Watch Now, Left onto Search. Fixture: `-PIRATICSearchFixture
-PIRATICSearchFixtureStartOnWatchNow`. Signpost: `page.search` (takePrepared →
first on-screen layout). XCTest discards a warmup iteration; the test returns
to Watch Now before the measured Left so take runs inside the recorded block.
Catalog posters are not part of this interval.

### E. Mac window resize on Home

Drag the Home window from ~1600×900 to ~1200×740 and back. Signpost: `page.resize`.
Watch whether `artwork.request` fires again (it should not, once size buckets land).

## 5. Headless `xctrace`

Device must be connected and trusted. `--time-limit` is a backstop; stop the
recording when the walk is done.

```bash
# Animation Hitches, 90 s, Apple TV
xcrun xctrace record \
  --template 'Animation Hitches' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-hitches.trace

# Time Profiler, main thread
xcrun xctrace record \
  --template 'Time Profiler' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-time.trace

# Allocations
xcrun xctrace record \
  --template 'Allocations' \
  --device 'Apple TV' \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-alloc.trace
```

Simulator (label as simulator):

```bash
UDID=$(xcrun simctl list devices available | awk -F '[()]' '/Apple TV \(/ { print $2; exit }')
xcrun simctl boot "$UDID" || true
xcrun xctrace record \
  --template 'Animation Hitches' \
  --device "$UDID" \
  --launch com.soda.kinopub \
  --time-limit 90s \
  --output /tmp/kinopub-hitches-sim.trace
```

Launch arguments for a fixture walk, appended after `--launch com.soda.kinopub --`:

```
-- -ui-testing -PIRATICTemplatesGallery -PIRATICTemplatesHero -PIRATICForceColorScheme dark
```

Export hitch stats from a trace (Instruments 26+):

```bash
xcrun xctrace export --input /tmp/kinopub-hitches.trace --xpath \
  '//trace-toc/run/info' --output /tmp/kinopub-hitches.xml
```

Prefer reading the `.trace` in Instruments; the XML is a fallback.

Agents: put `--output` in your session scratchpad rather than `/tmp`, and delete the
`.trace`/`.xml` once the numbers are pasted. A full-app trace is 0.2–1 GB, and while Instruments
or `xctrace export` is running it also holds multi-GB `*.ktrace` and `path_manager` copies under
`$TMPDIR` — quit it when done (see *Build, run, verify* in [AGENTS.md](../../AGENTS.md)).

## 5a. Title-page stalls without Instruments (`-PIRATICPerfWalk`)

Instruments recordings on the Mac fill the disk (ktrace files of several GB) and attach
poorly on macOS 27.3 betas. For a before/after on opening title pages, the app measures
itself: launch a **Release** build, signed in, with

```bash
open -g -n <DerivedData>/Build/Products/Release/<App>.app --args \
  -PIRATICPerfWalk auto -NSAppSleepDisabled YES
log show --last 3m --predicate 'eventMessage CONTAINS "perf walk"' --style compact
```

`auto` opens the five latest listed titles (Home's), then the same five again; or pass
`<id>,<id>…`. Each step pushes `.detailsById`, waits 4 s, pops, waits 2 s, and logs
`open:` / `back:` with the longest main-thread wait and the waits over 50 ms added up
(`MainThreadStallMeter`, a background thread timing the main queue's answer). On the Mac
the window goes to the screen's corner, behind other windows; App Nap is held off for
the walk. A second copy cannot launch while Xcode is debugging the same bundle id
(RunningBoard «prevent launch»). `auto` picks different titles per run: compare
medians over runs, not title by title.

Measured 2026-12-09 (M-series MacBook Pro, Release, 10 opens per run): stalled per open
~930 ms median before the eb7dac6-era fixes, ~805 ms after; longest single stall 0.5–0.6 s
either way, and a second visit costs the same as the first (not first-use type metadata).
A 2 ms `sample` of one open: ~20 % SwiftUI transaction flushes, ~20 % AppKit window layout
(`NSToolbarView layout` ~7 %, toolbar menu representation ~2 %), ~7 % graph updates run
synchronously from the details landing in `MediaItemModel.fetchData`; the hero's own
layout and body ~2 % each.

Each line also carries `counts:` (`PerfCounters`): title-page body, hero body, toolbar
and model-change counts for that open. The walk starts with four control pushes
(History, Collections) as a yardstick for what any push into the window costs.

Weighed 2026-12-09 by leaving parts out (temporary `-PIRATICPerfOmit`, since removed),
revisits of five fixed titles, longest stall: control pages 150–280 ms; whole title page
~750 ms; without hero −~200, without the toolbar's «…» Menu −~200 (its content rebuilt
only on change made no difference: the cost is the item itself), without the season rail
−~190, ratings −~150, trailers −~100, «Где смотреть» −~30; everything out ~130 ms. A
revisit has 2 model changes and still the same stall: it is the page's first build, not
the ~50 model changes of a first visit (those add separate, shorter stalls).

Acted on 2026-12-09 (five fixed titles, each opened cold then warm; sums of the longest
stall per open): the toolbar «…» is no single item's fault — AppKit builds every item of a
toolbar menu with the window's toolbar (`updateMenuFormRepresentation`), so the count is
the cost; an empty «…» halved the sums. Now on the Mac «…» opens with the watched marks and
Remove from Recently Watched, and links, Filmix, image and folder items join 1.5 s later
(one 50–70 ms stall then, traced). The rows under the hero are built one frame after it;
building them in the same pass was worse every run (warm sum +0.8–1.3 s). Result: cold
≈1840 → ≈1160 ms, warm ≈2170 → ≈1640 ms, worst single stall 450–550 → ~400 ms. Total
stalled time is about the same: it is split into shorter stalls, not removed.

## 6. XCTest UI performance tests

`PiraticUITests/PerformanceUITests.swift`.

```bash
xcodebuild \
  -project Piratic.xcodeproj \
  -scheme Piratic \
  -destination 'platform=tvOS Simulator,name=Apple TV' \
  -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:PiraticUITests/PerformanceUITests \
  test
```

| Test | Platform | Fixture / skip |
| --- | --- | --- |
| `testHomeShelfScroll` | tvOS | `-PIRATICTemplatesGallery` |
| `testHeroCarouselPaging` | tvOS | + `-PIRATICTemplatesHero` |
| `testTitlePageOpen` | tvOS | `-PIRATICDetailFixture list`, Select `awaiting` |
| `testSeasonRailScroll` | tvOS | `seasonStrip` + `-featureFlag.rivuletSeasonRail <true/>` |
| `testHomeShelfScroll` | iOS | live session, else `XCTSkip` |
| `testHeroCarouselPaging` | iOS | live session, else `XCTSkip` |
| `testTitlePageOpen` | iOS | live session, else `XCTSkip` |
| `testHomeShelfScroll` | Mac | live session, else `XCTSkip` |
| `testHomeWindowResize` | Mac | live session, else `XCTSkip` |

Pull numbers out of the xcresult:

```bash
xcrun xcresulttool get test-results summary --path "$RESULT" --compact
```

`XCTOSSignpostMetric` for our intervals reports duration (the number XCTest can
record on every platform). An empty signpost metric **fails the test**
(`RequiredOSSignpostMetric`); XCTest would otherwise drop it and stay green.
`XCTMemoryMetric(application:)` is the app's physical memory, not the test
runner's. iOS also records `scrollingAndDecelerationMetric` (system hitch
during a pan).

`scroll.home` / `scroll.season` close between remote presses: the walk sleeps
~0.8 s after each gesture so deceleration can finish. A duration equal to the
whole measure block means the interval did not settle.

tvOS has no Apple hitch metric in XCTest — focus moves are not pan gestures, so
`scrollDecelerationMetric` / `scrollingAndDecelerationMetric` record nothing.
The tvOS hitch stand-in is `XCTOSSignpostMetric` on `scroll.home`,
`scroll.season`, `hero.page`, and `artwork.request` (interval duration while
the walk is in flight). Hitch **ratio** (ms/s) still comes from Instruments
Animation Hitches on a Release device. Simulator rows in the table are
durations, not hitch ratios.

`XCTClockMetric` is not used: the walks wait for the remote / animation to
settle, and a clock metric would measure those waits.

## 7. Results

Fill a row per run. Simulator rows stay tagged **simulator**.

Simulator rows are **interval durations** (`XCTOSSignpostMetric`), not hitch
ratio. Hitch ms/s is a Release device, Animation Hitches.

| Date | SHA | Machine | Build | Cache | Scenario | Hitch ms/s | Max hitch ms | Backdrop ms | Decode MB | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 2026-11-20 | *(this change)* | tvOS Simulator 27.x | Debug | fixture | Home shelves | *duration, not hitch* | | | | `PerformanceUITests.testHomeShelfScroll` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Hero paging | *duration, not hitch* | | | | `testHeroCarouselPaging` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Title open | *duration, not hitch* | | | | `testTitlePageOpen` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Season rail | *duration, not hitch* | | | | `testSeasonRailScroll` |
| 2026-11-20 | | tvOS Simulator 27.x | Debug | fixture | Search tab first paint | *duration, not hitch* | | | | `testSearchTabFirstPaint` (`page.search`) |
| | | iOS Simulator | Debug | session? | Home scroll | skip unless session | | | | |
| | | Apple TV 4K | Release | cold | Hero ×10 | | | | | device, not yet |
| | | iPhone | Release | cold | Home flick | | | | | device, not yet |
| | | Mac | Release | cold | Home resize | | | | | device, not yet |

Paste the xcresult clock / memory / signpost durations into the *CI xcresult*
cells when the Test app job finishes. Do not copy them onto a device row.

## 8. Hypotheses this playbook is for

From the 2026-11-20 static reading. Treat as unconfirmed until a row above
has numbers:

1. ~~Backdrops and title logos decode at full source resolution.~~ **Shipped (Part B):** thumbnail decode at the drawn / platform-bucket size; worker `w` snapped onto TMDB 780/1280 (logos) or ≤1920 (else). See §9.
2. ~~tvOS decoded-image cache is a flat 64 MB.~~ **Shipped (Part B):** RAM-scaled budget (192 MB on a 3 GB Apple TV 4K).
3. iOS/Mac Home hero rebuilds every page every scroll frame (SwiftUI instrument, `HeroBackdrop`). **Follow-up — changes UI behaviour, not this PR.**
4. Hero text/logo shadows without `shadowPath` (Color Offscreen-Rendered). **Follow-up.**
5. Season rail CADisplayLink + fold blur (`scroll.season` vs native scroll). **Follow-up.**
6. Catalog-rail prefetch is still bytes-only when the controller does not know the tile size. Hero warmup / season-rail cells now decode at drawn size. Remaining catalog first-paint disk→decode is a **follow-up**, not a UI rewrite.

## 9. Title logos and decode buckets (Part B)

Verified 2026-11-20, then implemented. `Artwork.makeRequest` with `size == .zero` is still a bare `ImageRequest` (full decode) and should be rare.

**Request / decode today is full-size.** `Artwork.makeRequest` with `size == .zero` builds a bare `ImageRequest(url:)` — no Nuke thumbnail processors (`ArtworkPipeline.swift`). Every title-logo load uses that default:

- `ArtworkTitleLogoImages` (`TitleLogoSession.swift`): `cachedImage(for:)` and `imageWithSource(for: url)` — no size.
- `TitleLogoSlot` paints `Artwork.cachedImage(for: $0)` with the same default, so the slot and the session share a key.
- `HomeHeroWarmup.warm` loads neighbour logos with `size: .zero` (`HomeHero.swift`). The comment says “decoded at the size they will be drawn”; that is true for backdrops (`backdropSize`) and false for logos.
- `RivuletSeasonRail.setLogo` calls `Artwork.image(for: url)` — same default. The slot is 110 pt high, 520 pt max wide (`RivuletSeasonRailMetrics`).

**Worker `w` is not the slot.** `ArtworkPixelWidth.logo` is `screen × 680/1920` on tvOS (1360 px on a 4K Apple TV, 680 on 1080p) and `screen / 2` on iPhone / iPad / Mac. A 5K iMac (`5120` native) therefore asks `w=2560`. The worker’s TMDB ladder for logos is `[45 … 780, 1280, 1920]` (`workers/tmdb-proxy/src/title.js` `TMDB_WIDTHS`); `tmdbSized` with a target above 1920 has no bucket and falls through to `/original` because `logo` is in `TMDB_ORIGINAL_IF_WIDTH_UNKNOWN`. That is a 2000–4000 px PNG. `w=780/1280/1920` stay on those tokens (`title.test.js` “stamped logo snaps w onto 780 / 1280 / 1920”).

**Slots are hundreds of points, not the screen.** Title-page `MediaItemHeroView.logoMaxWidth`: 680 tvOS, 440 macOS, 360 iPhone. Home tvOS UIKit hero: 28 % × 8.5 % of width (`TVPageHero.sizeLogo`, ~538 × 163 pt at 1920). SwiftUI Home on a wide page uses 40 % of the container (`HomeHeroCarousel.mark`). Season rail: 520 × 110 pt. Drawn pixels are `slot × displayScale` — on the order of 680–1360 px, not `/original`.

**`TitleLogoFit` only reads `image.size`.** `TitleLogoFit.size(of:pixelWidth:maxWidth:maxHeight:displayScale:)` (`TitleLogoSlot.swift`) fits the bitmap in the box and caps upscale at 1.25× native pixels. Call sites pass `image.size` and `image.size.width * image.scale`. A smaller decode changes the bitmap’s size; the fitter does not need a second code path.

Logo-first presentation (`TitleLogoPresentationPolicy.whenResolved`) and `TitleLogoFit` are unchanged. `Artwork.image(for:size:mode:)` threads `.fit` for logos; `Artwork.cachedLogo` / `logoWithSource` / `logoImage` are the one key.

| Platform | Logo slot (pt) | Worker `w` | Decode cap (px) | Backdrop worker `w` | RAM cache |
| --- | --- | --- | --- | --- | --- |
| tvOS | 680×170 | 1280 | 1280 `.fit` | 1920 | 64–192 MB (RAM/16; 192 on 3 GB 4K) |
| iPhone | 360×96 | 1280 | 1280 `.fit` | ≤1920 | 128–256 MB |
| Mac | 440×120 | 1280 | 1280 `.fit` | 1920 (was native on 5K) | 256–512 MB |

Remeasure after this change: `artwork.request` end should show `px1280×…` / `px1920×…` rather than `full`, `tier=memory` on a neighbour hero turn, and `XCTMemoryMetric` on `testHomeHeroTurn` / `testTitleOpenFromHome` should drop on tvOS 4K (a 1920×1080×4 backdrop is ~8 MB vs a 4K original ~33 MB). Season-rail cells should no longer log `full` on first appear.

## 10. Cache eviction

What was already true (Nuke defaults + our limits, before this slice):

| Layer | Limit | TTL | Sweep |
| --- | --- | --- | --- |
| Memory `ImageCache` | RAM-scaled cost (64–192 MB tvOS) + count 1500/2000 | `nil` (never expire) | CLOCK/LRU when over budget. `DispatchSourceMemoryPressure` → `removeAll`. iOS/tvOS background → trim to 10 % (Nuke). `entryCostLimit` 0.1 (unset). |
| Disk `DataCache` | 128 MB tvOS / 512 MB else | none | LRU by `contentAccessDate` only when over size, down to 70 %. First sweep ~5 s after init on Nuke's utility queue, then every 30 min. |

What we set:

| Layer | Change |
| --- | --- |
| Memory | `ttl` = `memoryEntryTTL` (15 min from **insert**, not last access — Nuke has no idle TTL). `entryCostLimit` = 0.2 so an 8 MB 1080p backdrop fits at the 64 MB floor. UIKit memory-warning → `removeAll`; background → trim to 10 % (same as Nuke, so a warning that missed the DispatchSource still fires). |
| Disk | Size LRU unchanged. `diskEntryMaxAge` = 7 days: files not accessed that long are deleted even under the byte cap. Age + size sweeps run off the main thread at launch and on background. |
