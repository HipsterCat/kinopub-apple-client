//
//  PickerSheet.swift
//  Piratic
//
//  The title page's list sheet, one control for every "pick one of these" it asks:
//  Choose a Version, and Download's seasons → episodes (Sasha, 2026-12-03: «надо
//  переиспользовать тот же контрол, где версии на выбор предлагались, однако в виде
//  пейджа, как у Эпл»). A row is a picture, an optional eyebrow, a title, a subtitle and
//  a trailing control; a page is a system list in a navigation stack with the sheet's
//  close button, so a second page is a push with the system Back.
//
//  iOS / iPadOS / macOS. tvOS keeps its own compact version sheet.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif
import PiraticUI
import KinoPubBackend

#if !os(tvOS)

/// The picture beside a row: an episode's or a version's still, or a season's poster.
enum PickerSheetThumb {
  case still
  case poster
  /// A still that answers hover with the play circle and the time chip: tall enough for
  /// both one above the other (at 54 pt the chip ran into the circle, 2026-12-09).
  case playableStill

  /// The height both shapes share, so poster rows and still rows line up.
  static let height: CGFloat = 54
  static let playableHeight: CGFloat = 80

  var size: CGSize {
    switch self {
    case .still: CGSize(width: Self.height * 16 / 9, height: Self.height)
    case .poster: CGSize(width: Self.height * 2 / 3, height: Self.height)
    case .playableStill: CGSize(width: Self.playableHeight * 16 / 9, height: Self.playableHeight)
    }
  }

  var cornerRadius: CGFloat {
    switch self {
    case .still, .playableStill: 10
    case .poster: 6
    }
  }
}

/// One row of a picker sheet. `trailing` is the row's own control (a download button,
/// a chevron is the list's when the row is a `NavigationLink`).
struct PickerSheetRow<Trailing: View>: View {
  let thumbURL: URL?
  var thumb: PickerSheetThumb = .still
  /// Small caps above the title, as the TV app's «СЕРИЯ 1».
  var eyebrow: String? = nil
  let title: String
  var subtitle: String? = nil
  /// The hero's playback line under the title (a version: runtime, quality, sound,
  /// voicing, CC), in place of a typed subtitle.
  var facts: TitlePlaybackFacts? = nil
  /// A row that plays: its still answers the row's hover / focus as a horizontal card's
  /// does — play in the middle, the time chip and progress at the bottom.
  var playback: PickerSheetPlayback? = nil
  @ViewBuilder var trailing: () -> Trailing

  @Environment(\.pickerSheetRowHighlighted) private var isHighlighted

  /// Between the picture and the text.
  static var thumbSpacing: CGFloat { 14 }

  var body: some View {
    HStack(alignment: .center, spacing: Self.thumbSpacing) {
      CachedRemoteImage(
        url: thumbURL,
        size: thumb.size,
        contentMode: .fill,
        placeholder: { Color.secondary.opacity(0.2) },
        failure: { Color.secondary.opacity(0.2) }
      )
      .frame(width: thumb.size.width, height: thumb.size.height)
      .overlay { playChrome }
      .clipShape(RoundedRectangle(cornerRadius: thumb.cornerRadius, style: .continuous))
      .animation(.easeOut(duration: 0.15), value: isHighlighted)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        if let eyebrow {
          Text(eyebrow)
            .font(.caption)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(title)
          .font(.body)
          .foregroundStyle(.primary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
        if let facts, !facts.isEmpty {
          // What does not fit gives way as in the hero: the voicing, then all but the
          // first language.
          ViewThatFits(in: .horizontal) {
            factsRow(facts)
            factsRow(facts.trimmed(voicing: true))
            factsRow(facts.trimmed(voicing: true, languagesAfterFirst: true))
          }
          .font(.subheadline)
          .foregroundStyle(.secondary)
        } else if let subtitle {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      trailing()
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
  }

  private func factsRow(_ facts: TitlePlaybackFacts) -> some View {
    HStack(spacing: MediaItemHeroView.metaSpacing) {
      TitlePlaybackItems(facts: facts)
    }
    .lineLimit(1)
    .fixedSize()
  }

  @ViewBuilder
  private var playChrome: some View {
    if let playback {
      ZStack {
        if isHighlighted {
          Color.black.opacity(0.1)
          if playback.showsPlay {
            LandscapePlayChromeView(glyph: .play)
              .transition(.opacity.combined(with: .scale(scale: 0.92)))
          }
        }
        // As the horizontal cards: the duration bottom-leading on hover only, the watched
        // mark a white circle top-leading that opens into «✓ Просмотрено» on hover
        // (Sasha 2026-12-09: the check sat at the bottom, not round).
        if let badge = LandscapeTimeBadge(durationSeconds: playback.durationSeconds,
                                          progress: playback.progress,
                                          isWatched: false,
                                          includeDuration: isHighlighted) {
          badge
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        if playback.isWatched {
          WatchedCornerBadge(expanded: isHighlighted)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        if isHighlighted, let progress = playback.progress {
          PickerSheetProgressBar(fraction: progress)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .allowsHitTesting(false)
    }
  }
}

/// What a playable row's still shows on hover / focus.
struct PickerSheetPlayback: Hashable {
  let durationSeconds: Int
  /// `resumeFraction`: nil unless part-watched.
  let progress: Double?
  let isWatched: Bool
  /// The play circle in the middle: only where a click on the row plays. Download's
  /// episode rows download, so theirs answer hover with the time chip alone.
  var showsPlay = true

  init(_ variant: PlaybackVariant) {
    durationSeconds = variant.duration
    isWatched = variant.isWatched
    progress = variant.isWatched ? nil : variant.watchProgress.resumeFraction
  }

  /// An episode's still that does not play: the time chip and progress, no circle.
  init(episode: Episode) {
    durationSeconds = episode.duration
    isWatched = episode.showsWatched
    progress = episode.watchProgress.resumeFraction
    showsPlay = false
  }
}

/// The resume line along a still's bottom, as the horizontal cards draw it.
private struct PickerSheetProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.35))
        Capsule()
          .fill(Color.white)
          .frame(width: geometry.size.width * min(max(fraction, 0), 1))
      }
    }
    .frame(height: 3)
    .padding(.horizontal, 1)
  }
}

extension EnvironmentValues {
  /// The picker row under the pointer or keyboard focus (`pickerSheetRowHighlight`).
  @Entry var pickerSheetRowHighlighted = false
}

extension PickerSheetRow where Trailing == EmptyView {
  init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
       title: String, subtitle: String? = nil, facts: TitlePlaybackFacts? = nil,
       playback: PickerSheetPlayback? = nil) {
    self.init(thumbURL: thumbURL, thumb: thumb, eyebrow: eyebrow, title: title,
              subtitle: subtitle, facts: facts, playback: playback, trailing: { EmptyView() })
  }
}

/// A clickable row's light under the pointer or keyboard focus (focus = hover), the
/// player sidebar's episode rows' plate.
private struct PickerSheetRowHighlight: ViewModifier {
  /// Told when the light comes and goes, for a list that hides the separators beside it.
  var onChange: ((Bool) -> Void)? = nil
  @Environment(\.isFocused) private var isFocused
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      // The still answers the row: hover anywhere on it = hover on the picture.
      .environment(\.pickerSheetRowHighlighted, isHovered || isFocused)
      .padding(.horizontal, 6)
      .background(.primary.opacity(isHovered || isFocused ? 0.08 : 0),
                  in: .rect(cornerRadius: 10, style: .continuous))
      .contentShape(.rect(cornerRadius: 10, style: .continuous))
      .padding(.horizontal, -6)
      .onHover { isHovered = $0 }
      .animation(.easeOut(duration: 0.12), value: isHovered || isFocused)
      .onChange(of: isHovered || isFocused) { _, lit in onChange?(lit) }
  }
}

extension View {
  /// Lights a clickable picker row under the pointer or keyboard focus.
  func pickerSheetRowHighlight(onChange: ((Bool) -> Void)? = nil) -> some View {
    modifier(PickerSheetRowHighlight(onChange: onChange))
  }

  /// A picker sheet page's chrome: its title in the bar and the sheet's close button, on
  /// the root and on every pushed page alike (the TV app keeps the cross on the episodes
  /// page beside Back).
  func pickerSheetPage(_ title: String, close: @escaping () -> Void) -> some View {
    modifier(PickerSheetPageChrome(title: title, close: close))
  }
}

#if os(macOS)
/// A Mac picker sheet's rows, Choose a Version's shape, shared so every sheet built on
/// `PickerSheetRow` has the same insets, hover plate and separators (Sasha 2026-12-09:
/// Download's season sheet sat in a system list with its own, tighter insets). Not a
/// `List`: rows stack at their own height, the separators start at the text's edge and
/// give way beside the lit row, as in a system list.
struct PickerSheetRowStack<Item: Identifiable, Row: View>: View {
  let items: [Item]
  /// The rows' picture, for the separators' leading edge.
  var thumb: PickerSheetThumb = .playableStill
  /// One row, already a button; its label ends with `pickerSheetStackRow(onHighlight:)`.
  @ViewBuilder let row: (Item, _ onHighlight: @escaping (Bool) -> Void) -> Row

  @State private var highlightedID: Item.ID?

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        let id = item.id
        if index > 0 {
          Divider()
            .padding(.leading, thumb.size.width + PickerSheetRow<EmptyView>.thumbSpacing)
            .opacity(highlightedID == id || highlightedID == items[index - 1].id ? 0 : 1)
        }
        row(item) { lit in
          if lit {
            highlightedID = id
          } else if highlightedID == id {
            highlightedID = nil
          }
        }
      }
    }
    .padding(.horizontal, PickerSheetLayout.sideInset)
  }
}
#endif

/// A picker sheet's insets, one set for every sheet built on `PickerSheetRow`.
enum PickerSheetLayout {
  /// The Mac sheet's side inset; anything above the rows (a header row) uses it too.
  static let sideInset: CGFloat = 16
  /// A stack row's cell around its content: the light fills it up to the separators.
  static let cellPadding: CGFloat = 4
}

extension View {
  /// A `PickerSheetRowStack` row's label: the light fills the cell up to its separators.
  func pickerSheetStackRow(onHighlight: @escaping (Bool) -> Void) -> some View {
    padding(.vertical, PickerSheetLayout.cellPadding)
      .pickerSheetRowHighlight(onChange: onHighlight)
  }
}

private struct PickerSheetPageChrome: ViewModifier {
  let title: String
  let close: () -> Void

  func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    content
      .navigationTitle(Text(verbatim: title))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(role: .close, action: close)
        }
      }
#else
    // The Info sheet's shape, as every Mac sheet of ours (Sasha 2026-12-05, again
    // 2026-12-07 on Download's season sheet): the glass xmark leading, the title centred,
    // the list scrolling under them; no «Закрыть» row at the bottom.
    content
      .scrollBounceBehavior(.basedOnSize)
      .scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top) { macHeader }
      // A click beside the sheet closes it, as beside the Info panel (Sasha, 2026-12-09).
      .modifier(SheetClosesOnOutsideClick(close: close))
#endif
  }

#if os(macOS)
  private var macHeader: some View {
    HStack {
      SheetCloseButton(action: close)
      Spacer(minLength: 0)
    }
    .overlay {
      Text(verbatim: title)
        .font(.headline)
        .lineLimit(1)
        .padding(.horizontal, 56)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
    .padding(.bottom, 6)
  }
#endif
}

#if os(macOS)
/// Closes a window sheet on a click in the window it hangs from. A system sheet blocks
/// that window, so the click would only beep; it is taken here and goes nowhere, as the
/// Info panel's Escape does. Watches only while the sheet is up.
private struct SheetClosesOnOutsideClick: ViewModifier {
  let close: () -> Void
  @State private var monitor: Any?

  func body(content: Content) -> some View {
    content
      // A finger's tap there: touches never reach the monitor below.
      .onWindowTouchTap(isActive: true, inSheetParent: true) { _ in close() }
      .onAppear {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
          // Only the window under the sheet: a click in the sheet itself, or in another
          // window, goes where it was aimed.
          guard let window = event.window, window.attachedSheet != nil else { return event }
          close()
          return nil
        }
      }
      .onDisappear {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }
  }
}
#endif

#endif
