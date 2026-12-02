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

  private static let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius,
                                              style: .continuous)

  var body: some View {
    Self.shape
      .fill(TVChannelLogoPlate.plate(for: channel))
      .aspectRatio(16 / 9, contentMode: .fit)
      .overlay {
        if let url = program?.image(alias: "960x540") {
          CachedRemoteImage(url: url, contentMode: .fill) {
            TVChannelLogoPlate.logo(for: channel)
          } failure: {
            TVChannelLogoPlate.logo(for: channel)
          }
        } else {
          TVChannelLogoPlate.logo(for: channel)
        }
      }
      .clipShape(Self.shape)
      .piraticGlassRim(in: Self.shape)
  }
}

/// A channel's logo and plate colour, as its tile draws them.
enum TVChannelLogoPlate {
  @ViewBuilder
  static func logo(for channel: TVChannel) -> some View {
    switch TVChannelCatalog.bundledLogo(for: channel.id) {
    case .full(let name):
      Image.piraticUI(name).resizable().scaledToFill()
    case .mark(let logo, _):
      Image.piraticUI(logo).resizable().scaledToFit().padding(12)
    case nil:
      CachedRemoteImage(url: channel.logo.flatMap(URL.init(string:)), contentMode: .fit) {
        Text(channel.title).font(.headline).foregroundStyle(.white).padding(8)
      } failure: {
        Text(channel.title).font(.headline).foregroundStyle(.white).padding(8)
      }
      .padding(12)
    }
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

/// The red LIVE mark a live broadcast wears on its tile.
struct TVLiveBadge: View {
  var body: some View {
    Text("LIVE")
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
      TVProgrammeInfoView(channel: channel, program: program, artworkWidth: 220)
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
