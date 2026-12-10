//
//  MediaActionButtonStyle.swift
//  PiraticUI
//
//  Hero action controls. These are the **system** button styles with a border shape,
//  and nothing else: bordered (prominent, tinted white, for Play) on tvOS and macOS,
//  glass on iOS (Sasha, 2026-11-21).
//
//  They used to be three hand-written `ButtonStyle`s: capsule and circle plates painted
//  by hand, a hairline stroke, `Color.white.opacity(0.22)` fills, black-on-white
//  inversion, `.onHover` state, drop shadows, and a `scaleEffect` focus lift with its
//  own spring. That is a reimplementation of `.borderedProminent` / `.bordered` that
//  drifts from the platform every release — and on tvOS it also meant the focus lift,
//  the specular highlight and the press feedback were ours to keep in step with a
//  system that already does all three. `AGENTS.md`:
//  custom chrome needs a named missing API, and there was none.
//
//  What is left here is the vocabulary (which control is the primary, which is a
//  secondary, which is a circle), the icon/label metrics, and the resume bar — the one
//  piece the system genuinely does not ship.
//
//  Label/state/order live in `MediaActionCatalog`; the drawable control is
//  `MediaActionButton` / `MediaActionLabel`. This file is chrome only.
//

import SwiftUI
import KinoPubBackend

// MARK: - Metrics

public enum MediaActionMetrics {
#if os(tvOS)
  /// Floor for the Play label so the primary control keeps its weight next to a
  /// labelled Trailer button. Applied to the *label*: the button itself is system-drawn
  /// and hugs whatever it is given.
  public static let playPillMinWidth: CGFloat = 200
  /// The Home hero's UIKit glass buttons, the size Sasha prefers (2026-10-25): 29 pt
  /// medium type. The system `.small` glass with that type measures 58 pt for a pill
  /// and 59 pt for a circle (slot 39) against the hero's 59; the regular size was 68.
  /// `.small` alone drops the type a size, hence the body style at medium weight.
  public static let labelFont: Font? = .body.weight(.semibold)
  public static let controlSize: ControlSize = .regular
  public static let progressWidth: CGFloat = 96
  public static let progressHeight: CGFloat = 8
  public static let contentSpacing: CGFloat = 14
  public static let rowSpacing: CGFloat = 16
  /// Fixed glyph box inside circle chrome so `bell` → `bell.and.waves…` (or a
  /// spinner) cannot widen the button and look like row spacing grew.
  public static let circleGlyphSlot: CGFloat = 36
#else
  public static let playPillMinWidth: CGFloat = 60
  /// None: the control size picks the type, the way a system button does. A fixed
  /// `.subheadline` here held every control at the small size whatever `controlSize`
  /// said (Sasha, 2026-10-29: «увеличить, нативно»).
     public static let labelFont: Font? = .callout.weight(.semibold)
  public static let progressWidth: CGFloat = 40
  public static let progressHeight: CGFloat = 6
  public static let contentSpacing: CGFloat = 6
  public static let rowSpacing: CGFloat = 12
#if os(macOS)
  public static let controlSize: ControlSize = .extraLarge
     #endif
     #if os(iOS) || os(visionOS)
  public static let controlSize: ControlSize = .large
  /// iPhone: the resume bar as thick as ever, shorter (Sasha, 2026-11-10).
  public static let compactProgressWidth: CGFloat = 24
     #endif
#endif
  /// The download circle's ring: hairline-thin like the App Store's, and a little wider
  /// than the glyph box so the small pause inside it has air.
#if os(tvOS)
  public static let downloadRingWidth: CGFloat = 3
  public static let downloadRingOutset: CGFloat = 6
#else
  public static let downloadRingWidth: CGFloat = 2
  /// 6 pt wider than it was (4): the ring read as a small circle in the middle of the
  /// button (Sasha, 2026-12-10).
  public static let downloadRingOutset: CGFloat = 7
#endif
  /// The glyph inside the ring, against the circle's own glyph: half was a speck in the
  /// Mac's ring (Sasha, 2026-12-10: «иконка внутри крохотная»).
#if os(tvOS)
  public static let downloadRingGlyphScale: CGFloat = 0.5
#else
  public static let downloadRingGlyphScale: CGFloat = 0.75
#endif
}

#if !os(tvOS)
/// The hero controls' size. iPhone had a size down for a week; Sasha asked for the
/// regular size back (2026-11-16).
private struct MediaActionControlSize: ViewModifier {
  func body(content: Content) -> some View {
    content.controlSize(MediaActionMetrics.controlSize)
  }
}
#endif

// MARK: - Scaled icon glyphs

/// `.system(size:weight:)` for an SF Symbol glyph, but the size still tracks Dynamic
/// Type. Icons here are sized off the button's own geometry, not a text baseline, so a
/// text style would fit the wrong thing — this scales the exact point size instead, the
/// same way a semantic style would.
private struct ScaledIconFont: ViewModifier {
  @ScaledMetric private var size: CGFloat
  private let weight: Font.Weight

  init(size: CGFloat, weight: Font.Weight) {
    self._size = ScaledMetric(wrappedValue: size)
    self.weight = weight
  }

  func body(content: Content) -> some View {
    content.font(.system(size: size, weight: weight))
  }
}

public extension View {
  /// Apply to an `Image(systemName:)` glyph in place of `.font(.system(size:weight:))`.
  func mediaActionIconFont(size: CGFloat, weight: Font.Weight) -> some View {
    modifier(ScaledIconFont(size: size, weight: weight))
  }
}

// MARK: - System styles

public extension View {
  /// The main Play: a **solid white capsule with a dark label**, in every state and both
  /// appearances, over any picture — the Apple TV app's primary (Sasha, 2026-11-21;
  /// iOS home + title too, 2026-11-26). The prominent glass it replaced sampled the
  /// picture and the page under it, so on the light appearance it slowly turned white as
  /// focus left the hero, and on the device every focus move between the buttons
  /// repainted it.
  ///
  /// All platforms: the system's bordered prominent button tinted white — solid fill,
  /// dark label, not see-through glass.
  func mediaActionPlayPillStyle() -> some View {
#if os(tvOS)
    buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
      .controlSize(MediaActionMetrics.controlSize)
      .tint(.white)
#else
    modifier(MonochromePlayTint())
#endif
  }

#if os(tvOS)
  /// The main play control (Play / Replay) in either chrome, as **one view
  /// type**: the white capsule when it leads, a dark see-through one beside a promoted
  /// Follow. The quiet pill used to be `.bordered`, so a caught-up series — Follow takes
  /// the lead ~0.5 s after the page opens — swapped Replay's button style, SwiftUI built a
  /// new control, and the focus it held dropped onto the synopsis or nowhere (#138 CI).
  /// Same style, different tint: the control survives and keeps focus.
  func mediaActionPlayControlStyle(primary: Bool) -> some View {
    buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
      .controlSize(MediaActionMetrics.controlSize)
      .tint(primary ? Color.white : Color.white.opacity(0.16))
  }
#endif

  /// Labelled secondary capsule (Trailer, Mark Watched, a second version). tvOS and
  /// macOS: the system's bordered button — on tvOS a dark see-through platter at rest
  /// (the row is forced dark) that the focus engine turns white, the look of Rivulet and
  /// Plozaa and of this row before glass. iOS: glass.
  func mediaActionPillStyle() -> some View {
#if os(tvOS)
    buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .controlSize(MediaActionMetrics.controlSize)
#elseif os(macOS)
    buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .modifier(MediaActionControlSize())
#else
    buttonStyle(.glass)
      .buttonBorderShape(.capsule)
      .modifier(MediaActionControlSize())
#endif
  }

  /// Icon-only circle, the same family as the labelled pills; the glyph slot is fixed so
  /// a wider SF Symbol does not shove neighbours.
  ///
  /// iOS / macOS: a `Menu` (Bookmarks) is the same circle as a `Button` — no indicator,
  /// `.button` menu style so it wears the same chrome. A capsule shape here let the
  /// extra-large padding stretch every lone glyph into a pill (Sasha, 2026-10-29). On a
  /// Mac, Bookmarks is a toolbar item instead (`MediaItemView`).
  func mediaActionCircleStyle() -> some View {
#if os(tvOS)
    buttonStyle(.bordered)
      .buttonBorderShape(.circle)
      .controlSize(MediaActionMetrics.controlSize)
#else
    modifier(MediaActionCircleChrome())
#endif
  }
}

// MARK: - Resume bar

/// Thin capsule track shown inside the Play control once playback has started. The one
/// piece with no system equivalent — and the only reason this file still draws anything.
///
/// Colours are **hierarchical styles, not literals**: inside a button label they resolve
/// against whatever foreground the current style and focus state established, so the bar
/// inverts with the button instead of guessing when the button turned white. The old
/// version hard-coded black-on-white and needed a `forceFocusedColors` flag to paper
/// over the cases where the guess was wrong.
public struct MediaActionProgressTrack: View {
  public var progress: Double

  public init(progress: Double) {
    self.progress = progress
  }

  @Environment(\.mediaActionLabelColor) private var labelColor
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  private var width: CGFloat {
#if os(iOS) || os(visionOS)
    horizontalSizeClass == .compact ? MediaActionMetrics.compactProgressWidth : MediaActionMetrics.progressWidth
#else
    MediaActionMetrics.progressWidth
#endif
  }

  public var body: some View {
    let width = self.width
    return Capsule()
      .fill(labelColor.map { AnyShapeStyle($0.opacity(0.25)) } ?? AnyShapeStyle(.tertiary))
      .frame(width: width, height: MediaActionMetrics.progressHeight)
      .overlay(alignment: .leading) {
        Capsule()
          .fill(labelColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
          .frame(width: max(6, width * min(max(progress, 0), 1)),
                 height: MediaActionMetrics.progressHeight)
      }
  }
}

// MARK: - Preview mold

#if DEBUG
private struct MediaActionCatalogPreviewRow: View {
  let title: String
  let context: MediaActionContext

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      MediaActionButtonRow(MediaActionCatalog.row(for: context)) { _ in }
    }
  }
}

#Preview("Action chrome") {
  ScrollView(.vertical) {
    VStack(alignment: .leading, spacing: 28) {
      // Labels match docs/product/media-actions.md — open that file to read the matrix.
      MediaActionCatalogPreviewRow(
        title: "Movie · unwatched → Смотреть фильм",
        context: MediaActionContext(
          playback: .play(season: nil, episode: nil),
          kind: .fiction,
          isSeries: false,
          showsMarkWatched: true,
          showsTrailer: true,
          download: .idle,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Movie · watched → Пересмотреть",
        context: MediaActionContext(
          playback: .playAgain(season: nil, episode: nil),
          kind: .fiction,
          isSeries: false,
          showsTrailer: true,
          download: .idle,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Movie · in progress → Ещё … / … left",
        context: MediaActionContext(
          playback: .resume(progress: 0.35, season: nil, episode: nil, durationSeconds: 52 * 60),
          kind: .fiction,
          isSeries: false,
          showsMarkWatched: true,
          showsTrailer: true,
          download: .idle,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Movie · downloading → pause ring",
        context: MediaActionContext(
          playback: .play(season: nil, episode: nil),
          kind: .fiction,
          isSeries: false,
          showsTrailer: true,
          download: .downloading(progress: 0.45),
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Series · unwatched → Play S1, E1 / 1 сезон, 1 серия",
        context: MediaActionContext(
          playback: .play(season: 1, episode: 1),
          kind: .fiction,
          isSeries: true,
          isBookmarked: true,
          isFollowing: true,
          showsMarkWatched: true,
          showsTrailer: true,
          showsFollow: true,
          showsShuffle: true,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Series · in progress → 1 сезон, 2 серия (no · time)",
        context: MediaActionContext(
          playback: .resume(progress: 0.35, season: 1, episode: 2, durationSeconds: 42 * 60),
          kind: .fiction,
          isSeries: true,
          showsMarkWatched: true,
          showsTrailer: true,
          showsFollow: true,
          showsShuffle: true,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Series · awaiting next → Отслеживать primary",
        context: MediaActionContext(
          playback: .playAgain(season: 1, episode: 1),
          kind: .fiction,
          isSeries: true,
          showsTrailer: true,
          showsMore: true,
          promoteFollow: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Concert · unwatched → Смотреть",
        context: MediaActionContext(
          playback: .play(season: nil, episode: nil),
          kind: .concert,
          isSeries: false,
          showsMarkWatched: true,
          showsTrailer: true,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Documentary · unwatched → Смотреть фильм",
        context: MediaActionContext(
          playback: .play(season: nil, episode: nil),
          kind: .documentary,
          isSeries: false,
          showsMarkWatched: true,
          showsTrailer: true,
          showsMore: true
        )
      )
      MediaActionCatalogPreviewRow(
        title: "Loading mark-watched",
        context: MediaActionContext(
          playback: .resume(progress: 0.5, season: nil, episode: nil, durationSeconds: 90 * 60),
          kind: .fiction,
          isSeries: false,
          showsMarkWatched: true,
          showsTrailer: true,
          showsMore: true,
          loading: [.markWatched]
        )
      )
    }
    .padding(24)
    .environment(\.colorScheme, .dark)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(Color.black)
}
#endif

#if !os(tvOS)
/// The monochrome Play: bordered prominent in a solid colour — white on the hero's dark,
/// black on a light page. Glass looked soft/grey on iPad home and title banners; solid
/// white matches the Apple TV app (Sasha, 2026-11-26).
private struct MonochromePlayTint: ViewModifier {
  func body(content: Content) -> some View {
    content
      .monochromeProminentButtonStyle()
      .modifier(MediaActionControlSize())
  }
}

public extension View {
  /// The app's prominent button under its monochrome accent: bordered prominent, solid
  /// white in dark appearance, black in light. The style keeps its label white, so in
  /// dark appearance the caller colours the label dark itself (as Play does). The
  /// accent is `.primary` app-wide, and `.glassProminent` tinted with it paints a white
  /// capsule under its own white label — the blank Activate button of the kino.pub
  /// sign-in screen (Sasha, 2026-12-01).
  func monochromeProminentButtonStyle() -> some View {
    modifier(MonochromeProminentStyle())
  }
}

private struct MonochromeProminentStyle: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
      .tint(colorScheme == .dark ? Color.white : Color.black)
  }
}

private struct MediaActionCircleChrome: ViewModifier {
  func body(content: Content) -> some View {
#if os(macOS)
    content
      .buttonStyle(.bordered)
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonBorderShape(.circle)
      .modifier(MediaActionControlSize())
#else
    content
      .buttonStyle(.glass)
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .buttonBorderShape(.circle)
      .modifier(MediaActionControlSize())
#endif
  }
}
#endif
