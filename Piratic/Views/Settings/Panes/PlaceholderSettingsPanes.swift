//
//  PlaceholderSettingsPanes.swift
//  Piratic
//
//  Demo panes: interactive System Settings–style chrome, @State only (no persistence).
//

import SwiftUI
import UserNotifications
import PiraticUI

#if !os(tvOS)

/// Downloads settings that do something: the switches here were a demo that saved nothing
/// (Wi‑Fi only, quality, delete after watching). Quality follows Playback › Quality —
/// the HLS download asks for that rung (`HLSAssetDownloadManager`).
struct DownloadsSettingsPane: View {
  @ObservedObject private var center = AppContext.shared.downloadsCenter
  @AppStorage(AutoDownloads.wifiOnlyKey) private var autoWifiOnly = true

  var body: some View {
    Form {
      Section {
        Toggle("Simultaneous Downloads", isOn: $center.simultaneous)
      } footer: {
        Text("Off: one download at a time, the rest wait their turn.")
      }
      Section {
        Toggle("New Episodes over Wi‑Fi Only", isOn: $autoWifiOnly)
      } footer: {
        Text("AutoDownloads_SettingsFooter")
      }
    }
    .formStyle(.grouped)
  }
}

struct AppearanceSettingsPane: View {
  @AppStorage(AppearancePreference.storageKey)
  private var appearanceRaw = AppearancePreference.system.rawValue
  @AppStorage(TitlePageBackdropPreference.storageKey)
  private var blurredTitleBackdrop = TitlePageBackdropPreference.isBlurred
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn
  @AppStorage(MediaCardDisplayPreferences.ratingPlacementKey)
  private var ratingPlacement = MediaCardDisplayPreferences.defaultRatingPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.ratingSourceKey)
  private var ratingSource = MediaCardDisplayPreferences.defaultRatingSource.rawValue
  @AppStorage(MediaCardDisplayPreferences.ratingVisibilityKey)
  private var ratingVisibility = MediaCardDisplayPreferences.defaultRatingVisibility.rawValue
  @AppStorage(MediaCardDisplayPreferences.showVoteCountKey)
  private var showVoteCount = MediaCardDisplayPreferences.defaultShowVoteCount
  @AppStorage(MediaCardDisplayPreferences.showIMDbRatingKey)
  private var showIMDbRating = MediaCardDisplayPreferences.defaultShowIMDbRating
  @AppStorage(MediaCardDisplayPreferences.showKinopoiskRatingKey)
  private var showKinopoiskRating = MediaCardDisplayPreferences.defaultShowKinopoiskRating
  @AppStorage(MediaCardDisplayPreferences.sortRatingsByVotesKey)
  private var sortRatingsByVotes = MediaCardDisplayPreferences.defaultSortRatingsByVotes
  @AppStorage(MediaCardDisplayPreferences.fadedRatingIconsKey)
  private var fadedRatingIcons = MediaCardDisplayPreferences.defaultFadedRatingIcons
  @AppStorage(MediaCardDisplayPreferences.capabilityPlacementKey)
  private var capabilityPlacement = MediaCardDisplayPreferences.defaultCapabilityPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.show4KKey)
  private var show4K = MediaCardDisplayPreferences.defaultShow4K
  @AppStorage(MediaCardDisplayPreferences.showHDRKey)
  private var showHDR = MediaCardDisplayPreferences.defaultShowHDR
  @AppStorage(MediaCardDisplayPreferences.showHDKey)
  private var showHD = MediaCardDisplayPreferences.defaultShowHD
  @AppStorage(MediaCardDisplayPreferences.show3DKey)
  private var show3D = MediaCardDisplayPreferences.defaultShow3D
  @AppStorage(MediaCardDisplayPreferences.showCCKey)
  private var showCC = MediaCardDisplayPreferences.defaultShowCC
  @AppStorage(MediaCardDisplayPreferences.editorialPlacementKey)
  private var editorialPlacement = MediaCardDisplayPreferences.defaultEditorialPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.showTitleKey)
  private var showTitle = MediaCardDisplayPreferences.defaultShowTitle
  @AppStorage(MediaCardDisplayPreferences.showOriginalTitleKey)
  private var showOriginalTitle = MediaCardDisplayPreferences.defaultShowOriginalTitle
  @AppStorage(MediaCardDisplayPreferences.railStyleKey)
  private var railStyle = MediaCardDisplayPreferences.defaultRailStyle.rawValue
  @AppStorage(MediaCardDisplayPreferences.showYearKey)
  private var showYear = MediaCardDisplayPreferences.defaultShowYear
  @AppStorage(MediaCardDisplayPreferences.showDurationKey)
  private var showDuration = MediaCardDisplayPreferences.defaultShowDuration
  @AppStorage(MediaCardDisplayPreferences.showGenreKey)
  private var showGenre = MediaCardDisplayPreferences.defaultShowGenre
  @AppStorage(MediaCardDisplayPreferences.showCountryKey)
  private var showCountry = MediaCardDisplayPreferences.defaultShowCountry
  @AppStorage(MediaCardDisplayPreferences.showBookmarkSymbolKey)
  private var showBookmarkSymbol = MediaCardDisplayPreferences.defaultShowBookmarkSymbol
  @AppStorage(MediaCardDisplayPreferences.progressVisibilityKey)
  private var progressVisibility = MediaCardDisplayPreferences.defaultProgressVisibility.rawValue
  @AppStorage(MediaCardDisplayPreferences.watchedStyleKey)
  private var watchedStyle = MediaCardDisplayPreferences.defaultWatchedStyle.rawValue
  /// Read so the picker refreshes when the key is written. The selection itself
  /// goes through `coverLanguage`, which keeps an unset value following the app language.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguageToken = ""

  private var coverLanguage: Binding<String> {
    Binding(
      get: { CoverArtworkPreferences.language.rawValue },
      set: { raw in
        guard let language = CoverArtworkLanguage(rawValue: raw) else { return }
        CoverArtworkPreferences.set(language)
      }
    )
  }

  private var titlePageBackground: Binding<TitlePageBackgroundStyle> {
    Binding(
      get: { TitlePageBackgroundStyle(blurred: blurredTitleBackdrop, colors: colorBackdrop) },
      set: { style in
        blurredTitleBackdrop = style != .none
        colorBackdrop = style == .colors
      }
    )
  }

  var body: some View {
    let _ = coverLanguageToken
    Form {
      Section {
        Picker("Theme", selection: $appearanceRaw) {
          ForEach(AppearancePreference.allCases) { preference in
            Text(preference.titleKey).tag(preference.rawValue)
          }
        }
#if os(iOS) || os(visionOS)
        .pickerStyle(.navigationLink)
#else
        .pickerStyle(.menu)
#endif
      }

#if !os(tvOS)
      // One choice, two stored switches: the colour mesh replaces the blur, so it only
      // means something with the blur on (Sasha, 2026-12-04: «выглядели как одно»).
      Section {
        Picker("Title page background", selection: titlePageBackground) {
          ForEach(TitlePageBackgroundStyle.allCases) { style in
            Text(style.titleKey).tag(style)
          }
        }
        .pickerStyle(.menu)
      } footer: {
        Text("Settings_Tip_TitlePageBackground")
      }
#endif

      Section {
        Picker("Covers and images", selection: coverLanguage) {
          ForEach(CoverArtworkLanguage.allCases) { language in
            Text(LocalizedStringKey(language.titleKey)).tag(language.rawValue)
          }
        }
      } footer: {
        Text("Settings_Tip_Covers")
      }

      Section {
        if FeatureFlags.combinedRatingEnabled {
          Picker("Rating", selection: $ratingPlacement) {
            ForEach(MediaCardChromePlacement.allCases) { placement in
              Text(LocalizedStringKey(placement.titleKey)).tag(placement.rawValue)
            }
          }
          Picker("Rating source", selection: $ratingSource) {
            ForEach(MediaCardRatingSource.allCases) { source in
              Text(LocalizedStringKey(source.titleKey)).tag(source.rawValue)
            }
          }
          .disabled(ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        }
        Picker("When to show", selection: $ratingVisibility) {
          ForEach(MediaCardRatingVisibility.allCases) { visibility in
            Text(LocalizedStringKey(visibility.titleKey)).tag(visibility.rawValue)
          }
        }
        .disabled(FeatureFlags.combinedRatingEnabled
          && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        Toggle("Show vote count", isOn: $showVoteCount)
          .disabled(FeatureFlags.combinedRatingEnabled
            && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        Toggle("Show IMDb", isOn: $showIMDbRating)
          .disabled(FeatureFlags.combinedRatingEnabled
            && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        Toggle("Show Kinopoisk", isOn: $showKinopoiskRating)
          .disabled(FeatureFlags.combinedRatingEnabled
            && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        Toggle("Sort by vote count", isOn: $sortRatingsByVotes)
          .disabled(FeatureFlags.combinedRatingEnabled
            && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
        Toggle("Faded rating icons", isOn: $fadedRatingIcons)
          .disabled(
            (FeatureFlags.combinedRatingEnabled
              && ratingPlacement == MediaCardChromePlacement.hidden.rawValue)
            || (FeatureFlags.combinedRatingEnabled
              && ratingPlacement == MediaCardChromePlacement.onArtwork.rawValue)
          )
      } header: {
        Text("Poster score")
      } footer: {
        Text("On poster uses the coloured plaque. Under title shows IMDb / Kinopoisk logos separately. High ratings are green or gold.")
      }

      Section {
        Picker("Quality badges", selection: $capabilityPlacement) {
          ForEach(MediaCardChromePlacement.allCases) { placement in
            Text(LocalizedStringKey(placement.titleKey)).tag(placement.rawValue)
          }
        }
        Toggle("4K", isOn: $show4K)
        Toggle("HDR", isOn: $showHDR)
        Toggle("HD", isOn: $showHD)
        Toggle("3D", isOn: $show3D)
        Toggle("CC", isOn: $showCC)
        Picker("Unwatched episode count", selection: $editorialPlacement) {
          ForEach(MediaCardChromePlacement.allCases) { placement in
            Text(LocalizedStringKey(placement.titleKey)).tag(placement.rawValue)
          }
        }
        Toggle("Bookmark on artwork", isOn: $showBookmarkSymbol)
      } header: {
        Text("Badges")
      } footer: {
        Text("Unwatched episode count is for subscribed series only — on the poster or under the title like on Apple TV. Bookmark sits top-trailing, right of the quality chips.")
      }

      Section {
        MediaCardStylePreview(style: MediaCardRailStyle(rawValue: railStyle) ?? .posters)
        Picker("Rails", selection: $railStyle.animation(.smooth)) {
          ForEach(MediaCardRailStyle.allCases) { style in
            Text(LocalizedStringKey(style.titleKey)).tag(style.rawValue)
          }
        }
        .pickerStyle(.segmented)
        Toggle("Card title", isOn: $showTitle)
        Toggle("Original title", isOn: $showOriginalTitle)
        Toggle("Year", isOn: $showYear)
        Toggle("Genre", isOn: $showGenre)
        Toggle("Country", isOn: $showCountry)
      } header: {
        Text("Posters and cards")
      } footer: {
        Text("Horizontal rails show each title’s wide cover in the cover language. Continue Watching is always horizontal and never shows the original title.")
      }

      Section {
        Toggle("Duration chip", isOn: $showDuration)
        Picker("Progress bar", selection: $progressVisibility) {
          ForEach(MediaCardProgressVisibility.allCases) { visibility in
            Text(LocalizedStringKey(visibility.titleKey)).tag(visibility.rawValue)
          }
        }
        Picker("Watched", selection: $watchedStyle) {
          ForEach(MediaCardWatchedStyle.allCases) { style in
            Text(LocalizedStringKey(style.titleKey)).tag(style.rawValue)
          }
        }
      } header: {
        Text("Landscape cards")
      } footer: {
        Text("Duration chip pins bottom-leading. New-episode counts (+N) render as a caption label, not a title chip. Watched dim/checkmark is for vertical posters.")
      }

      Section {
        NavigationLink("Sections", value: SettingsDetailRoute.sections)
      } footer: {
        Text("Choose which tabs show up.")
      }
    }
    .formStyle(.grouped)
  }
}

/// The Appearance › cards preview, as Apple's settings show what a switch changes: real
/// titles already on Home, drawn by the rails' own `MediaCardView`, in the chosen rail
/// view. The card reads the same settings snapshot, so every switch shows here at once.
private struct MediaCardStylePreview: View {
  let style: MediaCardRailStyle
  @State private var samples: [MediaCard] = []
  @State private var width: CGFloat = 0

  /// Cards across: a rail's proportions, not a fixed size — three posters or two covers.
  private var columns: Int { style == .wide ? 2 : 3 }
  private let spacing: CGFloat = 12

  private var cardWidth: CGFloat {
    guard width > 0 else { return 0 }
    return (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
  }

  var body: some View {
    HStack(alignment: .top, spacing: spacing) {
      ForEach(samples.prefix(columns)) { card in
        MediaCardView(card: style == .wide ? card.asWideTitleCard() : card)
          .frame(width: cardWidth > 0 ? cardWidth : nil)
      }
    }
    .frame(maxWidth: .infinity, alignment: .center)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .padding(.vertical, 8)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Preview"))
    .onAppear { if samples.isEmpty { samples = Self.pickSamples() } }
  }

  /// Titles from the rails in memory with something to show in every caption line —
  /// an original title, a year, a genre, a score — newest first so the shot is familiar.
  @MainActor
  private static func pickSamples() -> [MediaCard] {
    var seen = Set<Int>()
    let candidates = AppContext.shared.contentStore.allCards.filter { card in
      !card.isLandscape && !card.opensCollection && card.itemID > 0
        && card.posterURL.contains("/item/") && card.year != nil && !card.genres.isEmpty
        && seen.insert(card.itemID).inserted
    }
    func richness(_ card: MediaCard) -> Int {
      var score = 0
      if let subtitle = card.subtitle, !subtitle.isEmpty, subtitle != card.title { score += 2 }
      if card.rating != nil { score += 1 }
      return score
    }
    let picked = candidates.sorted {
      (richness($0), $0.year ?? 0, $0.itemID) > (richness($1), $1.year ?? 0, $1.itemID)
    }
    if picked.count >= 3 { return Array(picked.prefix(3)) }
    let fallback = (0..<3).map { index in
      MediaCard(id: -100 - index, posterURL: "", title: String(localized: "Card title"),
                subtitle: "Original Title", year: 2026)
    }
    return Array((picked + fallback).prefix(3))
  }
}

struct SidebarSettingsPane: View {
  @State private var showFolders = true
  @State private var compactIcons = false

  var body: some View {
    Form {
      Section {
        Toggle("Show bookmark folders", isOn: $showFolders)
        Toggle("Compact sidebar icons", isOn: $compactIcons)
        Text("Customize tabs from the sidebar’s Edit menu when available.")
          .foregroundStyle(.secondary)
          .font(.callout)
      } footer: {
        Text("Demo controls — tab customization already uses system TabViewCustomization.")
      }
    }
    .formStyle(.grouped)
  }
}

struct NotificationsSettingsPane: View {
  @Environment(\.appContext) private var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var permission = NotificationPermission.shared
  /// The system's settings read can go unanswered (fresh simulator); after a moment the
  /// section shows the not-asked state, whose button works without that read.
  @State private var permissionReadTimedOut = false
  @AppStorage(AppIconBadgePreferences.enabledKey)
  private var badgeEnabled = AppIconBadgePreferences.enabledByDefault
  @AppStorage(AppIconBadgePreferences.modeKey)
  private var badgeMode = AppIconBadgePreferences.Mode.unwatchedEpisodes.rawValue
  @AppStorage(NewEpisodesNotifier.enabledKey) private var newEpisodes = true

  var body: some View {
    Form {
      permissionSection
#if !os(tvOS)
      Section {
        Toggle("New Episodes and Seasons", isOn: $newEpisodes)
          .onChange(of: newEpisodes) { _, isOn in
            guard isOn else { return }
            Task { await permission.request() }
          }
      } footer: {
        Text("NewEpisodes_SettingsFooter")
      }
#endif
      Section {
        Toggle("App Icon Badge", isOn: $badgeEnabled)
          .onChange(of: badgeEnabled) { _, isOn in
            Task {
              if isOn { await permission.request() }
              await refreshAppIconBadge()
            }
          }
        Picker("Display the number of", selection: $badgeMode) {
          ForEach(AppIconBadgePreferences.Mode.allCases) { mode in
            Text(LocalizedStringKey(mode.titleKey)).tag(mode.rawValue)
          }
        }
        .disabled(!badgeEnabled)
        .onChange(of: badgeMode) { _, _ in
          Task { await refreshAppIconBadge() }
        }
      } footer: {
#if os(macOS)
        Text("AppIconBadge_FooterMac")
#else
        Text("Home Screen icon only. The Watchlist tab keeps its own count.")
#endif
      }
    }
    .formStyle(.grouped)
    // Read on open and again on return from system Settings, where it may have changed.
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      await permission.refresh()
    }
    .task {
      try? await Task.sleep(for: .seconds(1.5))
      permissionReadTimedOut = true
    }
  }

  /// What the system allows: ask here when never asked, else a way to system Settings
  /// (HIG: the app cannot ask twice; a denied person changes it there).
  @ViewBuilder
  private var permissionSection: some View {
    if let status = permission.status ?? (permissionReadTimedOut ? .notDetermined : nil) {
      Section {
        LabeledContent("Notifications_Permission") {
          Text(LocalizedStringKey(Self.statusKey(status)))
            .contentTransition(.opacity)
        }
#if !os(macOS)
        permissionButton(status)
#endif
      } footer: {
#if os(macOS)
        // A Mac button stands under the group, trailing, never inside a row's box (Sasha 2026-12-05).
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          permissionFooterText(status)
          Spacer(minLength: 0)
          permissionButton(status)
        }
#else
        permissionFooterText(status)
#endif
      }
      .animation(.default, value: status)
    }
  }

  @ViewBuilder
  private func permissionButton(_ status: UNAuthorizationStatus) -> some View {
    if status == .notDetermined {
      Button("Notifications_Allow") {
        Task { await permission.request() }
      }
    } else if let url = NotificationPermission.systemSettingsURL {
      Button(status == .denied ? "Notifications_TurnOnInSettings" : "Notifications_OpenSettings") {
        openURL(url)
      }
    }
  }

  @ViewBuilder
  private func permissionFooterText(_ status: UNAuthorizationStatus) -> some View {
    if status == .denied {
      Text("Notifications_DeniedFooter")
    } else if status == .notDetermined {
      Text("Notifications_NotAskedFooter")
    }
  }

  private static func statusKey(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "Notifications_StatusAllowed"
    case .provisional: return "Notifications_StatusQuiet"
    case .denied: return "Notifications_StatusOff"
    default: return "Notifications_StatusNotAsked"
    }
  }

  private func refreshAppIconBadge() async {
    if !badgeEnabled {
      AppIconBadgeController.refreshFromPreferences()
      return
    }
    do {
      let serials = try await WatchingListCache.shared.serials(
        subscribedOnly: true,
        using: appContext.contentService
      )
      AppIconBadgeController.apply(serials: serials)
    } catch {
      AppIconBadgeController.refreshFromPreferences()
    }
  }
}

struct DetailsSettingsPane: View {
  @AppStorage(DetailsEnrichmentPreferences.metadataFetchingKey)
  private var metadataFetching = true
  @AppStorage(DetailsEnrichmentPreferences.paneKey)
  private var paneRaw = DetailsEnrichmentPreferences.Pane.items.rawValue
  @AppStorage(MediaItemDisplayPreferences.showAgeRatingBadgeKey)
  private var showAgeRatingBadge = true
  @AppStorage(DetailsEnrichmentPreferences.hideDescriptionsKey)
  private var hideDescriptions = false
  @AppStorage(DetailsEnrichmentPreferences.hideTitlesKey)
  private var hideTitles = false
  @AppStorage(DetailsEnrichmentPreferences.blurPreviewsKey)
  private var blurPreviews = false

  private var pane: Binding<DetailsEnrichmentPreferences.Pane> {
    Binding(
      get: { DetailsEnrichmentPreferences.Pane(rawValue: paneRaw) ?? .items },
      set: { paneRaw = $0.rawValue }
    )
  }

  var body: some View {
    // One Form = one scroll view. The segmented control is a clear row inside it
    // (Trackpad-style, full width between sections). Two Forms in a VStack split the
    // page into two scroll areas; sizing them to fit grew the content-sized Settings
    // window past the screen (c155187e, reverted).
    Form {
      Section {
        Toggle("Metadata Fetching", isOn: $metadataFetching)
      } footer: {
        Text("Off stops outside metadata on title pages. kino.pub data still loads.")
      }

      Section {
        Picker("Details", selection: pane) {
          ForEach(DetailsEnrichmentPreferences.Pane.allCases) { value in
            Text(LocalizedStringKey(value.titleKey)).tag(value)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!metadataFetching)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
      }

      if pane.wrappedValue == .items {
        Section {
          ForEach(DetailsEnrichmentItem.imageItems) { item in
            DetailsEnrichmentItemRow(item: item, masterEnabled: metadataFetching)
          }
        } header: {
          Text("Images")
        }

        Section {
          ForEach(DetailsEnrichmentItem.infoItems) { item in
            DetailsEnrichmentItemRow(item: item, masterEnabled: metadataFetching)
          }

          NavigationLink(value: SettingsDetailRoute.titleInfoStrip) {
            HStack(spacing: 10) {
              SettingsLeadingIcon(systemImage: "checkmark.seal.fill")
              Text("Age rating badge")
              Spacer(minLength: 8)
              Text(showAgeRatingBadge ? "On" : "Off")
                .foregroundStyle(.secondary)
            }
          }
          .disabled(!metadataFetching)
        } header: {
          Text("Info")
        }
      } else {
        Section {
          ForEach(DetailsEnrichmentSource.rows) { integration in
            NavigationLink(value: SettingsDetailRoute.integration(integration)) {
              HStack(spacing: 10) {
                IntegrationIconView(integration: integration)
                  .frame(width: SettingsLeadingIcon.width, alignment: .center)
                Text(verbatim: integration.name)
                Spacer(minLength: 8)
              }
            }
            .disabled(!metadataFetching)
          }
        } footer: {
          Text("Opens the same pages as Integrations — keys, proxy, data and playback.")
        }
      }

      Section {
        Toggle("Hide descriptions", isOn: $hideDescriptions)
        Toggle("Hide titles", isOn: $hideTitles)
        Toggle("Blur previews", isOn: $blurPreviews)
      } header: {
        Text("Spoilers")
      } footer: {
        Text("Facts, stills and titles that can spoil — including when rewatching.")
      }
    }
    .formStyle(.grouped)
  }
}

struct BackupsSettingsPane: View {
  @State private var iCloudSync = false
  @State private var includeWatchHistory = true
  @State private var includeSettings = true

  var body: some View {
    Form {
      Section {
        Toggle("iCloud Sync", isOn: $iCloudSync)
        Toggle("Include watch history", isOn: $includeWatchHistory)
          .disabled(!iCloudSync)
        Toggle("Include settings", isOn: $includeSettings)
          .disabled(!iCloudSync)
      } footer: {
        Text("Aspirational — after local DB foundation. Demo controls are not saved.")
      }
    }
    .formStyle(.grouped)
  }
}

struct NetworkSettingsPane: View {
  @State private var useProxy = false
  @State private var preferIPv6 = false

  var body: some View {
    Form {
      Section {
        LabeledContent("Status", value: "Online")
        Toggle("Use proxy", isOn: $useProxy)
        Toggle("Prefer IPv6", isOn: $preferIPv6)
        Button("Run Speed Test") {}
          .disabled(true)
      } footer: {
        Text("Demo controls — not saved yet.")
      }
    }
    .formStyle(.grouped)
  }
}

#endif
