//
//  TVProgrammeInfoView.swift
//  Piratic
//
//  «О передаче»: what a channel is showing, laid out as the system player's Info panel on
//  iPad (Sasha, 2026-12-02) — the picture on the left; the programme, «channel · start–end»
//  with LIVE, and what the guide says it is about on the right. One view for the channel
//  tile's menu (a sheet) and the Mac's own live controls (their Info panel).
//

#if !os(tvOS)
import SwiftUI
import KinoPubBackend
import PiraticUI

struct TVProgrammeInfoView: View {
  let channel: TVChannel
  let program: EPGProgram
  /// The picture's width; its height follows at 16:9.
  var artworkWidth: CGFloat = 200
  /// Lines of description before it is cut: the player's panel keeps to the bottom of the
  /// picture, a sheet has room for all of it.
  var summaryLineLimit: Int? = nil
  /// Bigger type over the picture (the Mac player's panel), the system's sizes in a sheet.
  var large = false

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      TVProgrammeArtwork(channel: channel, program: program)
        .frame(width: artworkWidth)
      VStack(alignment: .leading, spacing: 6) {
        Text(program.displayTitle)
          .font(large ? .title2.bold() : .title3.bold())
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          if program.isLiveBroadcast {
            TVLiveBadge()
          }
          Text(verbatim: "\(channel.title) · \(Self.hours(program))")
            .foregroundStyle(.secondary)
        }
        .font(large ? .body : .subheadline)
        if let summary = program.summary {
          Text(summary)
            .font(large ? .title3 : .body)
            .lineLimit(summaryLineLimit)
            .fixedSize(horizontal: false, vertical: summaryLineLimit == nil)
            .padding(.top, 2)
            .textSelection(.enabled)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }

  static func hours(_ program: EPGProgram) -> String {
    // The viewer's own clock setting (System Settings › Language & Region).
    let start = program.start.formatted(date: .omitted, time: .shortened)
    let stop = program.stop.formatted(date: .omitted, time: .shortened)
    return "\(start)–\(stop)"
  }
}

/// The programme's picture (Yandex TV) at 16:9, over the channel's logo on its plate, which
/// stays while the picture loads and when there is none — as on the channel's tile.
struct TVProgrammeArtwork: View {
  let channel: TVChannel
  let program: EPGProgram?

  /// One decode size for every place the picture is drawn — the guide's row and list,
  /// Info, the tile's sheet — and for `warm`, so a warmed picture is the one asked for:
  /// the largest of them (Info, 240 pt), not the 960×540 file.
  static let decodeSize = CGSize(width: 240, height: 135)

  private static let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius,
                                              style: .continuous)

  var body: some View {
    Self.shape
      .fill(TVChannelLogoPlate.plate(for: channel))
      .aspectRatio(16 / 9, contentMode: .fit)
      .overlay {
        if let url = program?.image(alias: "960x540") {
          if let cached = Self.cached(url) {
            // Warmed ahead (`TVProgrammeArtwork.warm`): drawn on the first frame, no
            // placeholder in between.
            cached.resizable().aspectRatio(contentMode: .fill)
          } else {
            // Loading: the bare plate, then the picture fades in. The logo only when
            // there is no picture — flashing it first read as a different card.
            CachedRemoteImage(url: url, size: Self.decodeSize, contentMode: .fill) {
              Color.clear
            } failure: {
              TVChannelLogoPlate.logo(for: channel)
            }
          }
        } else {
          TVChannelLogoPlate.logo(for: channel)
        }
      }
      .clipShape(Self.shape)
      .piraticGlassRim(in: Self.shape)
  }

  /// Decodes the pictures of these programmes into the artwork memory cache, so a guide
  /// row or list opened later draws them on its first frame (Sasha, 2026-12-02: the
  /// cards flashed the channel's logo while loading).
  static func warm(_ programmes: [EPGProgram]) async {
    let urls = programmes.compactMap { $0.image(alias: "960x540") }
    await withTaskGroup(of: Void.self) { group in
      for url in urls where Artwork.cachedImage(for: url, size: decodeSize) == nil {
        group.addTask { _ = try? await Artwork.image(for: url, size: decodeSize) }
      }
    }
  }

  private static func cached(_ url: URL) -> Image? {
    guard let image = Artwork.cachedImage(for: url, size: decodeSize) else { return nil }
#if os(macOS)
    return Image(nsImage: image)
#else
    return Image(uiImage: image)
#endif
  }
}

/// A channel's logo and plate colour, as its tile draws them.
enum TVChannelLogoPlate {
  /// `size`: the plate's box, to decode a remote logo at it (`.zero`: full size);
  /// `inset`: the margin a mark keeps from the plate's edge.
  @MainActor @ViewBuilder
  static func logo(for channel: TVChannel, size: CGSize = .zero, inset: CGFloat = 12) -> some View {
    switch TVChannelCatalog.bundledLogo(for: channel.id) {
    case .full(let name):
      Image.piraticUI(name).resizable().scaledToFill()
    case .mark(let logo, _):
      Image.piraticUI(logo).resizable().scaledToFit().padding(inset)
    case nil:
      // No logo: a quiet glyph on the plate — the name is already the caption under it.
      CachedRemoteImage(url: channel.logo.flatMap(URL.init(string:)), size: size, contentMode: .fit) {
        noLogo
      } failure: {
        noLogo
      }
      .padding(inset)
    }
  }

  @MainActor private static var noLogo: some View {
    Image(systemName: "tv")
      .font(.title)
      .foregroundStyle(.white.opacity(0.45))
      .accessibilityHidden(true)
  }

  static func plate(for channel: TVChannel) -> Color {
    guard let hex = TVChannelCatalog.plateHex(for: channel.id) else { return Color(white: 0.16) }
    return Color(red: Double((hex >> 16) & 0xFF) / 255,
                 green: Double((hex >> 8) & 0xFF) / 255,
                 blue: Double(hex & 0xFF) / 255)
  }
}

/// Over the bottom of a programme's picture while it is on: «Ещё N мин» and how far in it
/// is — the badge and bar a half-watched episode's still wears (Sasha, 2026-12-02).
struct TVProgrammeProgress: View {
  let program: EPGProgram
  let now: Date

  var body: some View {
    let length = program.stop.timeIntervalSince(program.start)
    let fraction = length > 0 ? min(max(now.timeIntervalSince(program.start) / length, 0), 1) : 0
    VStack(alignment: .leading, spacing: 4) {
      if let badge = LandscapeTimeBadge(durationSeconds: Int(length), progress: fraction,
                                        isWatched: false) {
        badge
      }
      GeometryReader { proxy in
        Capsule()
          .fill(.white.opacity(0.3))
          .overlay(alignment: .leading) {
            Capsule().fill(.white).frame(width: proxy.size.width * fraction)
          }
      }
      .frame(height: 3)
    }
    .padding(6)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// «Прямой эфир»: the programme itself is broadcast live (`EPGProgram.isLiveBroadcast`) —
/// not to be confused with the player's LIVE, which says the picture is at the live edge.
struct TVLiveBadge: View {
  var body: some View {
    Text("Live Broadcast".localized)
      .font(.caption2.weight(.bold))
      .foregroundStyle(.white)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(Color.red, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
  }
}

/// The channel tile's «О передаче»: the info, and Play.
struct TVProgrammeInfoSheet: View {
  let channel: TVChannel
  let program: EPGProgram
  let play: (() -> Void)?

  @Environment(\.dismiss) private var dismiss

  var body: some View {
#if os(macOS)
    VStack(alignment: .leading, spacing: 20) {
      // A long description scrolls; Done and Play stay put under it.
      ViewThatFits(in: .vertical) {
        TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 220)
        ScrollView {
          TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 220)
        }
      }
      .frame(maxHeight: 420)
      HStack {
        Spacer()
        Button("Done".localized) { dismiss() }
          .keyboardShortcut(.cancelAction)
        if let play {
          Button {
            dismiss()
            play()
          } label: {
            Label("Play".localized, systemImage: "play.fill")
          }
          .keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(20)
    .frame(width: 560)
#else
    NavigationStack {
      ScrollView {
        TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 160)
          .padding()
      }
      .navigationTitle("About the Programme".localized)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done".localized) { dismiss() }
        }
        if let play {
          ToolbarItem(placement: .confirmationAction) {
            Button {
              dismiss()
              play()
            } label: {
              Label("Play".localized, systemImage: "play.fill")
            }
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
#endif
  }
}
#endif
