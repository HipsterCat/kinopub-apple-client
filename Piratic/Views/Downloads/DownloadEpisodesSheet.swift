//
//  DownloadEpisodesSheet.swift
//  Piratic
//
//  What a series' Download opens: the seasons, then a season's episodes, each with its
//  own button, and «Все» for the season — the Apple TV app's download sheet (Sasha,
//  2026-12-03), built from the same picker sheet as Choose a Version (`PickerSheet`).
//
//  iPhone and iPad: a page per level, pushed. A Mac sheet has no Back in its bar, so
//  there the episodes are the page and the season is a picker over them. A series with
//  one season skips the seasons page.
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

struct DownloadEpisodesSheet: View {
  @ObservedObject var model: MediaItemModel
  /// The season the page is on (the one Play opens), for the Mac's picker.
  let initialSeason: Int?

  @Environment(\.dismiss) private var dismiss
#if os(macOS)
  @State private var selectedSeason: Int?
#endif

  private var item: MediaItem { model.mediaItem }
  private var seasons: [Season] { item.seasons ?? [] }

  var body: some View {
#if os(macOS)
    // No navigation stack on the Mac: nothing is pushed, and its bar would carry the
    // title the sheet's own header draws (`pickerSheetPage`).
    Group {
      if let season = seasons.first(where: { $0.number == (selectedSeason ?? initialSeason) }) ?? seasons.first {
        SeasonEpisodesDownloadPage(model: model, season: season, seasons: seasons,
                                   selectedSeason: Binding(
                                     get: { season.number },
                                     set: { selectedSeason = $0 }),
                                   close: { dismiss() })
      }
    }
    .frame(minWidth: 460, idealWidth: 520, minHeight: 420, idealHeight: 560)
#else
    NavigationStack {
      if seasons.count == 1, let only = seasons.first {
        SeasonEpisodesDownloadPage(model: model, season: only, close: { dismiss() })
      } else {
        seasonsPage
          .navigationDestination(for: Int.self) { number in
            if let season = seasons.first(where: { $0.number == number }) {
              SeasonEpisodesDownloadPage(model: model, season: season, close: { dismiss() })
            }
          }
      }
    }
#endif
  }

#if !os(macOS)
  private var seasonsPage: some View {
    List {
      ForEach(seasons, id: \.number) { season in
        NavigationLink(value: season.number) {
          PickerSheetRow(thumbURL: seasonPosterURL(item: item, season: season.number),
                         thumb: .poster,
                         title: SeasonText(season.number).formatted(.long),
                         subtitle: episodeCount(season.episodes.count)) {
            SeasonDownloadGlyph(itemID: item.id, season: season)
          }
        }
        .accessibilityIdentifier("piratic.downloadSheet.season.\(season.number)")
      }
      // No hairline over the first row, under the bar.
      .listSectionSeparator(.hidden, edges: .top)
    }
    .listStyle(.plain)
    .pickerSheetPage(item.localizedTitle, close: { dismiss() })
  }
#endif
}

/// A season's episodes with a download button each, under a header row with the
/// season's poster, its count and «Все».
private struct SeasonEpisodesDownloadPage: View {
  @ObservedObject var model: MediaItemModel
  let season: Season
#if os(macOS)
  let seasons: [Season]
  @Binding var selectedSeason: Int
#endif
  let close: () -> Void

  private var item: MediaItem { model.mediaItem }

  /// The page under its chrome: a modifier after `#endif` cannot follow a whole
  /// expression inside `#if`.
  @ViewBuilder
  private var rows: some View {
#if os(macOS)
    // Choose a Version's rows (`PickerSheetRowStack`): its insets, hover plate and
    // separators, the episode's still with the time chip on hover (Sasha 2026-12-09).
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        seasonHeader
          .padding(.vertical, PickerSheetLayout.cellPadding)
          .padding(.horizontal, PickerSheetLayout.sideInset)
        if seasons.count > 1 {
          Picker("Season", selection: $selectedSeason) {
            ForEach(seasons, id: \.number) { season in
              Text(verbatim: SeasonText(season.number).formatted(.long)).tag(season.number)
            }
          }
          .padding(.horizontal, PickerSheetLayout.sideInset)
          .padding(.vertical, PickerSheetLayout.cellPadding)
        }
        DownloadsHeldBackNote(center: AppContext.shared.downloadsCenter)
          .padding(.horizontal, PickerSheetLayout.sideInset)
        PickerSheetRowStack(items: season.episodes) { episode, onHighlight in
          EpisodeDownloadRow(model: model, item: item, season: season, episode: episode,
                             onHighlight: onHighlight)
            .accessibilityIdentifier("piratic.downloadSheet.episode.\(season.number).\(episode.number)")
        }
        .padding(.top, 12)
      }
      .padding(.bottom, 12)
    }
#else
    List {
      Section {
        seasonHeader
          // The header row is no list entry: no separator stubs around it (simulator;
          // on the Mac the short line under «Все», Sasha 2026-12-07).
          .listRowSeparator(.hidden)
      } footer: {
        DownloadsHeldBackNote(center: AppContext.shared.downloadsCenter)
      }
      .listSectionSeparator(.hidden)
      Section {
        ForEach(season.episodes, id: \.number) { episode in
          EpisodeDownloadRow(model: model, item: item, season: season, episode: episode)
            .accessibilityIdentifier("piratic.downloadSheet.episode.\(season.number).\(episode.number)")
        }
      }
    }
    .listStyle(.plain)
#endif
  }

  var body: some View {
    rows
    .pickerSheetPage(String(format: "%@, %@", item.localizedTitle,
                            SeasonText(season.number).formatted(.long)),
                     close: close)
    // A shortage asked about from here: the page's own alert sits under the sheet.
    .alert("Downloads_NoSpaceTitle".localized,
           isPresented: Binding(get: { model.downloadShortage != nil },
                                set: { if !$0 { model.downloadShortage = nil } }),
           presenting: model.downloadShortage) { shortage in
      if shortage.fitting > 0 {
        Button(String(format: "Downloads_NoSpaceStartFitting".localized, shortage.fitting)) {
          shortage.startFitting()
        }
        Button("Cancel".localized, role: .cancel) {}
      } else {
        Button("OK".localized, role: .cancel) {}
      }
    } message: { shortage in
      Text(shortage.message)
    }
  }
}

private extension SeasonEpisodesDownloadPage {
  /// The season's poster, its count and «Все».
  var seasonHeader: some View {
    PickerSheetRow(thumbURL: seasonPosterURL(item: item, season: season.number),
                   thumb: .poster,
                   title: SeasonText(season.number).formatted(.long),
                   subtitle: episodeCount(season.episodes.count)) {
      SeasonDownloadAllButton(itemID: item.id, season: season,
                              isPreparing: model.preparingSeasonDownloads.contains(season.number)) {
        model.downloadSeason(season)
      }
    }
  }
}

// MARK: - Controls

/// One episode's row: the row itself is the button (one click does what the circle
/// would: download, pause / continue), and it lights under the pointer or keyboard
/// focus like the player sidebar's episode rows (focus = hover).
private struct EpisodeDownloadRow: View {
  @ObservedObject var model: MediaItemModel
  let item: MediaItem
  let season: Season
  let episode: Episode
  /// The Mac's row stack, told when the row lights (its separators give way).
  var onHighlight: ((Bool) -> Void)? = nil

  @ObservedObject private var center = AppContext.shared.downloadsCenter

  private var key: String {
    MediaItemModel.episodeDownloadKey(season: season.number, episode: episode.number)
  }

  var body: some View {
    Button(action: primary) {
      PickerSheetRow(thumbURL: episodeStillURL(item: item, season: season.number, episode: episode),
                     thumb: Self.thumb,
                     eyebrow: EpisodeText(season: nil, number: episode.number).listItem(),
                     title: episode.fixedTitle,
                     subtitle: RuntimeText(seconds: episode.duration).formatted(.medium),
                     playback: Self.showsTimeChip ? PickerSheetPlayback(episode: episode) : nil) {
        EpisodeDownloadControl(
          itemID: item.id, season: season.number, episode: episode.number,
          isPreparing: model.preparingEpisodeDownloads.contains(key),
          onDownload: { model.downloadEpisode(episode, in: season) },
          onDelete: { model.deleteEpisodeDownload(episode, in: season) })
      }
      .modifier(RowLight(onHighlight: onHighlight))
    }
    .buttonStyle(.plain)
  }

#if os(macOS)
  /// Choose a Version's still: tall enough for the time chip under the pointer.
  static let thumb = PickerSheetThumb.playableStill
  static let showsTimeChip = true
#else
  static let thumb = PickerSheetThumb.still
  static let showsTimeChip = false
#endif

  /// In the Mac's row stack, its cell and separators; elsewhere the list's row.
  private struct RowLight: ViewModifier {
    let onHighlight: ((Bool) -> Void)?
    func body(content: Content) -> some View {
      if let onHighlight {
        content.pickerSheetStackRow(onHighlight: onHighlight)
      } else {
        content.pickerSheetRowHighlight()
      }
    }
  }

  private func primary() {
    if let activity = center.activity(itemID: item.id, season: season.number, video: episode.number) {
      if activity.phase == .interrupted {
        center.retry(activity)
      } else if activity.isActive {
        center.pause(activity)
      } else {
        center.resume(activity)
      }
    } else if center.downloadedTitle(itemID: item.id, season: season.number, video: episode.number) == nil {
      model.downloadEpisode(episode, in: season)
    }
  }
}

/// One episode's button, from the center: a down arrow to start it, a spinner while its
/// links and size are got, the ring that pauses it, and once it is on the device the
/// filled circle whose menu deletes it. Only this view redraws on progress.
struct EpisodeDownloadControl: View {
  let itemID: Int
  let season: Int
  let episode: Int
  var isPreparing = false
  let onDownload: () -> Void
  let onDelete: () -> Void

  @ObservedObject private var center = AppContext.shared.downloadsCenter
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 26

  var body: some View {
    Group {
      if let activity = center.activity(itemID: itemID, season: season, video: episode) {
        DownloadActivityControl(activity: activity, center: center)
      } else if center.downloadedTitle(itemID: itemID, season: season, video: episode) != nil {
        Menu {
          Button(role: .destructive, action: onDelete) {
            Label("Delete Download", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          Image(systemName: "arrow.down.circle.fill")
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.secondary)
            .frame(width: side, height: side)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Downloaded"))
      } else if isPreparing {
        ProgressView()
          .controlSize(.small)
          .frame(width: side, height: side)
      } else {
        // The ring's own circle at rest, so idle, preparing, downloading and done are one
        // size (Sasha 2026-12-07: a bordered circle read smaller than the ring beside it).
        Button(action: onDownload) {
          ZStack {
            Circle().strokeBorder(.secondary.opacity(0.3), lineWidth: 2)
            Image(systemName: "arrow.down")
              .font(.system(size: side * 0.38, weight: .bold))
              .foregroundStyle(.secondary)
          }
          .frame(width: side, height: side)
          .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Download"))
      }
    }
    .animation(.easeOut(duration: 0.2), value: phaseKey)
  }

  /// What the button is, for the cross-fade between its states.
  private var phaseKey: Int {
    if center.activity(itemID: itemID, season: season, video: episode) != nil { return 2 }
    if center.downloadedTitle(itemID: itemID, season: season, video: episode) != nil { return 3 }
    return isPreparing ? 1 : 0
  }
}

/// «↓ Все»: the season's episodes that are not on the device or on their way. Gone
/// once there is nothing left to ask for.
private struct SeasonDownloadAllButton: View {
  let itemID: Int
  let season: Season
  /// From the press until every episode has been handed over: a spinner, and a second
  /// press does nothing (it used to gather the season again, six times in a row).
  var isPreparing = false
  let action: () -> Void

  /// What is on the device or on its way, not progress: redraws on a start, a finish
  /// or a delete only.
  @ObservedObject private var badge = AppContext.shared.downloadsCenter.badge
  private var center: DownloadsCenter { AppContext.shared.downloadsCenter }

  var body: some View {
    let left = season.episodes.filter {
      center.activity(itemID: itemID, season: season.number, video: $0.number) == nil
        && center.downloadedTitle(itemID: itemID, season: season.number, video: $0.number) == nil
    }
    if isPreparing || !left.isEmpty {
      Button(action: action) {
        Label {
          Text("Downloads_All")
        } icon: {
          if isPreparing {
            ProgressView().controlSize(.mini)
          } else {
            Image(systemName: "arrow.down")
          }
        }
        .fontWeight(.semibold)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .disabled(isPreparing)
      .animation(.easeOut(duration: 0.2), value: isPreparing)
      .accessibilityIdentifier("piratic.downloadSheet.all.\(season.number)")
    }
  }
}

/// A season's row on the seasons page: the filled circle once every episode is on the
/// device, the dotted one while some are on their way.
private struct SeasonDownloadGlyph: View {
  let itemID: Int
  let season: Season

  /// What is on the device or on its way, not progress: redraws on a start, a finish
  /// or a delete only.
  @ObservedObject private var badge = AppContext.shared.downloadsCenter.badge
  private var center: DownloadsCenter { AppContext.shared.downloadsCenter }

  var body: some View {
    let numbers = season.episodes.map(\.number)
    let going = numbers.contains { center.activity(itemID: itemID, season: season.number, video: $0) != nil }
    let done = !numbers.isEmpty && numbers.allSatisfy {
      center.downloadedTitle(itemID: itemID, season: season.number, video: $0) != nil
    }
    if going || done {
      Image(systemName: going ? "arrow.down.circle.dotted" : "arrow.down.circle.fill")
        .symbolRenderingMode(.hierarchical)
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text(going ? "Downloading" : "Downloaded"))
    }
  }
}

// MARK: - Pictures and words

/// The season's poster from the worker (TMDB's season poster, else the title's).
@MainActor
func seasonPosterURL(item: MediaItem, season: Int?) -> URL? {
  AppContext.shared.metadataService.images.url(
    .poster, kinopubID: item.id, imdb: item.imdb,
    width: Int(PickerSheetThumb.poster.size.width * 3), season: season)
}

/// An episode's still, by the one rule every surface uses (`TitleImageRoute.episodeStill`).
@MainActor
func episodeStillURL(item: MediaItem, season: Int, episode: Episode) -> URL? {
  AppContext.shared.metadataService.images.episodeStill(
    kinopubID: item.id, imdb: item.imdb, season: season, episode: episode.number,
    pixelWidth: Int(PickerSheetThumb.still.size.width * 3), kinopubThumb: episode.thumbnail)
}


#endif
