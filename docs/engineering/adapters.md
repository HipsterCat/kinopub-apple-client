# Accepted adapters

Allowed to exist, one place each, the limitation in the type's doc comment. Rule: [AGENTS.md › Constraints are not requirements](../../AGENTS.md#constraints-are-not-requirements). An adapter that stops being needed gets deleted, not kept "in case"; re-probe each one on the next SDK or package major.

- **`Date.isOnOrAfter` / `isOnOrBefore`** — `Date.>=` and `Date.<=` are weak-linked to a
  Foundation overlay the compiler calls on any OS that reports 27.2. iPad OS 27.2 seed
  24B5089g has no such symbol: the stub is null and the call lands at address 0
  (launch crash in `ContinueWatchingOrder.lastSeenByItemID`, 2026-10-26). Ordering uses
  the reference interval, which is the compiler's own fallback. Re-probe on the next SDK.
- **`TVUIKitMediaItemMetrics`** — `orthogonalLayoutSectionForMediaItems()` exposes neither its group
  nor its item, so it cannot be resized. We measure what it produces per width and rebuild an
  equivalent section at our scale; Apple keeps owning the proportions.
- **The progress bar in the media-item overlay** — `configuration.playbackProgress` only paints on
  the *focused* tile, and "started, not finished" is what an idle rail has to say.
- **`NetworkConsoleView`'s macOS branch** — `PulseUI.ConsoleView` does not exist on macOS in Pulse
  5.2.3 (the module ships `ConsoleView-ios/-tvos/-watchos`, and its public init is fenced
  `#if !os(macOS)`). Capture still runs there, so the Mac gets export-to-`.pulse`, and streaming to
  the Pulse app is the live reader. Re-probe on the next Pulse major.
- **Auto-connect in `setRemoteLoggingEnabled`** — Pulse keeps `RemoteLoggerSettingsView` internal,
  so there is no server picker to present. "First server found, then remembered" is the only
  selection model its public API offers. Re-probe if that view goes public.
- **`URLSessionResumeGuard`** — Pulse 5.2.3's resume swizzle reads `currentRequest` on every
  `URLSessionTask`. `AVAggregateAssetDownloadTask` and `AVAssetDownloadTask` mark that property
  (and `originalRequest`) `NS_UNAVAILABLE`; the getter throws `NSGenericException` (headers,
  iOS 27 / macOS 27). The HLS download resumes
  `__NSCFBackgroundAVAggregateAssetDownloadTaskNoChildTask`, which is not an
  `AVAssetDownloadTask`, so Pulse's `logTaskCreated` early return misses it. The guard calls
  the pre-Pulse `resume` for those classes and does not enter the swizzle. Re-probe on the
  next Pulse version.

- **`SidebarEditCheckmarkContrast`** (iPad sidebar Edit) — UIKit draws a shown row's circle
  as `checkmark.circle.fill` with the palette `[accessoryTintColor ?? white, accessoryBackgroundColor ?? tint]`
  (`UITableConstants_IOS defaultMultiSelectSelectedImage…`, iOS 27.3). Under our monochrome
  `.tint(.primary)` that is a white check on a white circle in Dark. No public way in: SwiftUI
  has no hook, `UICellAccessory.MultiselectOptions` from the sidebar delegate is ignored for the
  system edit accessory, and `UITabBarController.isEditing` stays false. The adapter swizzles
  the private `-[_UICollectionViewListAccessoryControl _updateImageViewIfNeeded]` and, only for
  a selected type-2 (multiselect) control inside a `_UITabSidebarCell`, sets its private
  `accessoryTintColor` = `.systemBackground` (the check) and `accessoryBackgroundColor` =
  `.label` (the circle). That is Music's look in Light, Dark and Increase Contrast. Unselected
  rings and every other list keep UIKit's drawing. Setters run only on a change, because each
  one schedules another update. If a class or selector is missing, `install()` returns and the
  circles stay as UIKit draws them. Re-probe on the next SDK.
- **`UISearchController+GridKeyboard.swift`** (tvOS Search) — the grid keyboard (Settings →
  General → Keyboard) hides while focus is in the results and the results take the full width,
  through UIKit's private `_shouldHideGridKeyboardUnfocused` (NO by default, no public switch;
  probed on tvOS 26.5 and 27.2). Guarded by `responds(to:)`: without it the keyboard just stays.
  `TVSearchChrome.prewarm()` parks the stack in a hidden scene window at launch so
  the search views are loaded before the tab is selected. The window stays hidden
  and out of the accessibility tree — a visible / off-screen window leaked a
  second search UI into XCTest and the focus graph (results over the keyboard,
  field under the tab bar). After the tab takes the stack, later `prewarm()`
  calls do not build another. Parking is deferred a turn so Search as the
  selected tab never moves the host between windows. The keyboard still presents
  in the real tab: presenting it unfocused in the parking window and moving it
  left the grid keyboard gone. First Search body is chips so that presentation
  is not behind a poster grid.
  Since 2026-11-20 only with «Grid keyboard always visible» off (`TVSearchChrome.keepsGridKeyboardVisible`);
  on, the private switch is not touched at all — the keyboard stays and the container keeps the
  tab bar, field and suggestions in place by itself. The results then scroll beneath that
  chrome, so the page masks itself above the line its content starts at
  (`clipsAboveContentBesideGridKeyboard`, a top-only mask; no API is needed for the bar).
  Widening the results used to hang the main thread (the collection growing to the window
  fought the search container; losing focus on the rebuild showed the keyboard again).
  The page extends vertically only, and remembers the focused poster while results have it.
  The column count stays the full screen's: the keyboard shifts the collection and the
  last column clips, instead of the pane's width wrapping posters onto the next row.
  While the keyboard narrows the host below a full row, the collection stays that
  wide so the column past the edge remains a cell; the screen clips it. A mask on
  the host clipped the rails short of the screen as well. Pinning the collection to
  the window hung, above. The collection stays the scroll view the search chrome
  follows the whole time: clearing it while the keyboard was up left the keyboard
  on screen after focus moved into the results, and left the suggestions parked in
  the posters, jumping sideways on each swipe.
  On tvOS 26.x, focus coming back to the field's half scrolls that collection to
  `-safeAreaInsets.top`, without the 157 pt window extension's content inset; the tab
  bar and the field follow the offset, so the bar stayed hidden above the screen.
  `TVPageCollectionView` lands that one target on the adjusted top (27.2 already asks
  for it). Re-probe on the next SDK.
  Checked by `TVSearchLayoutUITests` (`-PIRATICSearchFixture -ForceGridKeyboard YES`).

- **`TVNavigationZoom.swift`** (tvOS push and pop) — tvOS has no public page transition but
  the crossfade: `UIViewController.Transition.zoom` and `.navigationTransition(.zoom)` have no
  effect there (Apple's docs; probed push and present on 27.2). The scale in/out of TVML apps
  lived in TVMLKit's private `_TVNavigationZoomAnimator`; driving that under SwiftUI's
  `UIHostingController` made it insert `_UIReplicantView` into the hosting view (runtime
  fault). The look is now our own scale/fade of a `UIImageView` bitmap on the navigation
  controller's view (common superview above every hosting controller), through a proxy in
  front of SwiftUI's navigation delegate (it also hides UIKit's private
  `animatorForOperation:` question). The tab bar's hide and show are a slide up and back
  down alongside (`TabBarSlide`). `-PIRATICSystemNavigationTransition YES`: system crossfade.
  Re-probe on the next SDK.
- **`TVSettingKit.swift`** (tvOS Settings) — Settings runs on Apple's private `TVSettingKit`
  (`_TSKSplitViewController`, `TSKViewController`, `TSKSettingItem`, `TSKPreviewViewController`):
  the still preview column, the list-only slide-and-crossfade on push, Apple's cells and value
  pickers have no public API, and a hand-built copy was rejected. Only that file touches private
  API; classes and selectors are checked once (`TVSettingKit.isAvailable`) and the SwiftUI
  `TVProfileSettingsView` is the fallback. Rows bind by KVC through `TSKValueStore` onto the
  existing `@AppStorage` keys and models. Full-screen tools are presented over it, each in its
  own `NavigationStack`, with the environment forwarded. Re-probe every tvOS.
  **Editable lists** (`TSKEditing`: languages, tab and section order) are Settings › Apple TV
  Languages' pattern — *Edit* in the bar, the table's own trash and ≡, *Cancel* / *Done* — on
  public `UITableView` editing, since `TSKViewController` is a `UITableViewController`. Traps
  (tvOS 27.2): the table's data source is TVSettingKit's diffable one, which answers no editing
  call and cannot be swapped out (UIKit asserts it on every snapshot apply), so that instance
  is moved to a runtime subclass adding can-edit / can-move / commit / move; no reload after a
  move (it takes focus off the ≡); `primaryAction` bar items never fire, target–action does;
  system Edit/Done/Cancel items draw as ✓/✕, so the buttons are titled. On the simulator a
  lifted row needs two Down presses per row — Apple's own page does the same.

- **`PlayerChromeMonitor`** (iOS and macOS skip chip) — `playerViewController(_:willTransitionToVisibilityOfTransportBar:)` is tvOS-only (`API_UNAVAILABLE` on iOS and macOS; headers, iOS 27 / macOS 27). There is no public “controls are visible” callback on the platforms that draw the chip. macOS `AVPlayerView` publishes the private KVO keys `controlsHidden` and `showsControlsPane`, and `setCanHideControls:` keeps the chrome up (probed on the macOS 27.2 SDK: pinning leaves the pane up, unpinning lets it hide; `setValue` for `controlsHidden` throws). iOS has neither key, so the chrome view is found by class name and its public `alpha` / `isHidden` are what we watch. A subtitle, audio, or speed menu pins the chrome so it cannot hide out from under the menu. Re-probe on the next SDK.

- **tvOS Skip / transport bar** — AVKit presents `contextualActions` only while the transport bar is hidden (Apple docs). Auto-Skip uses the same public delegate (`willTransitionToVisibilityOfTransportBar`) plus a view-tree poll for Speed / Subtitles / Audio menus (`TVPlayerChrome` / `PlayerTransportMenu`), and clears `contextualActions` while suspended so the countdown cannot fire with nothing on screen to cancel it. iOS / macOS keep the inverse rule (chip follows chrome) in `PlayerChromeMonitor`.

- **`RenditionNames`** (`PlayerManager.swift`) — `AVMetadataItem.stringValue` is deprecated
  (16) for the async `load(.stringValue)`, while `AudioRenditions` reads a rendition's `NAME=`
  synchronously and is tested with no asset. The player awaits the names right after each
  `loadMediaSelectionGroup`; the rules keep their shape. `displayName` is never a substitute —
  it reads «Russian» for every Russian dub.

- **`AppLanguage` / `ShellRemount`** (`Services/Configuration/`) — Foundation pins
  `Bundle.main.preferredLocalizations` / `Locale.current` for the process; writing
  `AppleLanguages` alone does not refresh them. The app owns the interface locale:
  SwiftUI `\.locale`, `String.localized` via `String(localized:locale:)`,
  `selectedLanguage` for artwork / metadata. `ShellRemount` is the shared blocking
  loader + root remount used by language change and launch-time feature flags
  (`FeatureFlag.applyPending`). Re-probe if a future SDK exposes a public
  process-locale refresh.
- **`AppLanguage.locale(for:)` hands SwiftUI `Locale.current`** whenever it already speaks the
  chosen language. Any other `\.locale` (a pinned `ru_RU` on a `ru_US` Mac was enough) sends
  every `Text(LocalizedStringKey)` through `CFBundle`'s explicit-localization lookup, which
  re-reads and re-parses the whole `Localizable.strings` per label, uncached: ~1.4 ms a label
  in a `swiftc` probe, 14% of the main thread scrolling a title page (Instruments,
  2026-11-28, macOS 27.3). Right after an in-app switch the slow path is back until the
  next launch. Re-probe on the next SDK.
- **`SizeIndependentOfContent`** (macOS library window, each Mac tab, the sidebar shell's
  detail column — each is a hosting view of its own) — a scene's
  `windowResizability` makes the window's `NSHostingView` ask the content for its min / max
  size on every layout pass; `.frame(minWidth:minHeight:)` passed that question down to the
  whole page, scroll content included (~20% of the main thread scrolling a title page,
  2026-11-28). The layout answers with the fixed minimum itself. Re-probe on the next SDK.
