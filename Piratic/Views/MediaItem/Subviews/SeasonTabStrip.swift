//
//  SeasonTabStrip.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import PiraticMedia

/// One stop in the season strip above the episode rail: a season, or a run of seasons that
/// stand in the same place.
struct SeasonTab: Identifiable, Equatable {

  /// Where the season stands. It is all the strip says about a season besides its number.
  enum Status: Equatable {
    /// kino.pub has it.
    case available
    /// Announced, not out yet — a calendar.
    case soon
    /// Out somewhere, but kino.pub does not have it — a lock.
    case unavailable

    /// The glyph after the number. None when there is something to watch.
    var symbol: String? {
      switch self {
      case .available: nil
      case .soon: "calendar"
      case .unavailable: "lock.fill"
      }
    }
  }

  /// `Season.id` for a season kino.pub has. For the rest, the id of the rail card that stands
  /// for them — negative and synthetic like every other id kino.pub did not issue, so the
  /// two never meet.
  let id: Int
  /// The real season numbers (the title-parsed ones, not kino.pub's re-numbering), `first`
  /// equal to `last` for a single season.
  let first: Int
  let last: Int
  let status: Status
  /// Announced premiere for `.soon` pills — short date after the calendar glyph.
  let premiereDate: Date?
  /// The year alone when no day is announced («30 📅 2027», Sasha 2026-12-07).
  let premiereYear: Int?
  /// Episode count for a soon chip's leading counter («8 📅 29 дек 2026»). Nil → season number.
  let episodeCount: Int?

  init(id: Int, first: Int, last: Int, status: Status,
       premiereDate: Date? = nil, premiereYear: Int? = nil, episodeCount: Int? = nil) {
    self.id = id
    self.first = first
    self.last = last
    self.status = status
    self.premiereDate = premiereDate
    self.premiereYear = premiereYear
    self.episodeCount = episodeCount
  }

  /// Short localized premiere for a soon pill («29 дек. 2026»), not template «… г.».
  /// Forced `dateFormat` keeps locale month names without the Russian year suffix.
  /// A day or a year to show, without formatting it.
  var hasPremiereLabel: Bool { premiereDate != nil || premiereYear != nil }

  var premiereDateLabel: String? {
    guard let premiereDate else { return premiereYear.map(String.init) }
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.dateFormat = "d MMM yyyy"
    return formatter.string(from: premiereDate)
  }

  /// Leading counter on a dated soon chip: episode count when known, else the season number.
  var soonCounter: String? {
    guard status == .soon, hasPremiereLabel else { return nil }
    if let episodeCount, episodeCount > 0 { return "\(episodeCount)" }
    return first == last ? "\(first)" : "\(first)–\(last)"
  }

  /// "4", or "19–20" for a run. Dated soon chips show the counter only — calendar + short
  /// date are composed beside it in `SeasonPill` / `TVSeasonTabCell` (Sasha, 2026-11-14).
  var label: String {
    if let soonCounter { return soonCounter }
    return first == last ? "\(first)" : "\(first)–\(last)"
  }

  /// The selected pill's text: «1 сезон» / "Season 1" for one season, the run as it is.
  /// Dated soon chips keep the counter form — not «N сезон» from a rename.
  /// It stands in for the word «Сезон» the line used to start with, which scrolled away
  /// with the pills (Sasha, 2026-11-10).
  var selectedLabel: String {
    if soonCounter != nil { return label }
    return first == last ? SeasonText(first).formatted(.long) : label
  }

  /// `selectedLabel` around the number — «» and « сезон», "Season " and "" — so the pill
  /// can draw the word as its own view and slide it from pill to pill while the numbers stay
  /// (Sasha, 2026-12-06: no second «1 сезон» fading out beside «2 сезон»). The space beside
  /// the number is a no-break one: a trailing plain space is not measured. Nil when the
  /// selected text has no word (runs, dated soon chips).
  var selectedWord: (prefix: String, suffix: String)? {
    let full = selectedLabel
    guard full != label, let range = full.range(of: label) else { return nil }
    let nbsp = "\u{00A0}"
    return (String(full[..<range.lowerBound]).replacingOccurrences(of: " ", with: nbsp),
            String(full[range.upperBound...]).replacingOccurrences(of: " ", with: nbsp))
  }

  /// What VoiceOver says for the pill: the glyph alone means nothing spoken.
  var spokenLabel: String {
    let seasons = first == last
      ? String(format: "MediaItem_SeasonSingle".localized, first)
      : String(format: "MediaItem_SeasonsRange".localized, first, last)
    switch status {
    case .available: return seasons
    case .soon:
      if let premiereDateLabel {
        return "\(seasons), \(premiereDateLabel)"
      }
      return "\(seasons), \("MediaItem_NotAvailableYet".localized)"
    case .unavailable: return "\(seasons), \("MediaItem_NotOnKinoPub".localized)"
    }
  }
}

/// Whether a season line's block — the line and its episode rail — is under the pointer or
/// holds the keyboard. Written by the block, read only by the line.
@Observable @MainActor
final class SeasonBlockEngagement {
  var isHovered = false
  var holdsKeyboard = false
  var isEngaged: Bool { isHovered || holdsKeyboard }
}

#if !os(tvOS)
/// `SeasonTabStrip`'s measures, outside it: a generic type holds no static stored properties.
enum SeasonTabMetrics {
  /// Headline text plus this above and below is a pill's height — and the line's.
     #if os(tvOS)
  static let verticalPadding: CGFloat = 10
     #endif
#if os(iOS) || os(visionOS)
     static let verticalPadding: CGFloat = 6

#endif
#if os(macOS)
     static let verticalPadding: CGFloat = 6

     #endif
  /// Each side of a pill's text, on top of the minimum width (as wide as tall): a lone digit
  /// stays about a circle, «10» and «4–7» are wider than one.
     #if os(tvOS)
     static let horizontalPadding: CGFloat = 24
     #endif
     #if os(iOS) || os(visionOS)
     static let horizontalPadding: CGFloat = 12
     #endif
     #if os(macOS)
     static let horizontalPadding: CGFloat = 10
     #endif

  /// Between the word and the first pill (Sasha, 2026-10-11).
          #if os(tvOS)
     static let labelGap: CGFloat = 10
     #endif
     #if os(iOS) || os(visionOS)
     static let labelGap: CGFloat = 8
     #endif
     #if os(macOS)
     static let labelGap: CGFloat = 6
     #endif
  /// The section headers' style («Рейтинги», «В ролях»): the strip is the episodes'
  /// header (Sasha, 2026-10-30).
  static let font: Font = TypeScale.rowHeader
}

/// The line above the episode rail on iOS and macOS (tvOS draws `TVSeasonRail`): a pill per
/// stop with none between them, the selected one reading «N сезон» (Sasha, 2026-11-10).
///
/// The line is there whatever the show has. One season is not a choice, so it reads
/// «Сезон 1» with no pills — and is exactly as tall as the same line with them, so the rail
/// under it does not move between titles. Pills are as tall as the headline text plus 10 pt
/// above and below, 24 pt of padding each side of the text, and never narrower than tall
/// (a lone digit is about a circle, «10» and «4–7» are wider). Seasons that are not on
/// kino.pub take the secondary colour and a glyph after the number: a calendar for those
/// still to come, a lock for those it lacks. The selected pill is the filled one.
///
/// The word is primary, a section header's (Sasha, 2026-11-09); with one season it is the
/// owner's (`title`: «1 сезон», «Все серии», the season's name) and carries the episode
/// count in the section headers' capsule. At rest the selected pill sits on the quaternary
/// fill and the others are secondary; while the line is engaged — under the pointer, a pill
/// focused, or a pill just pressed — the ones that can be picked turn primary and the
/// selected fill steps up to tertiary. A season pill's long press / right click is
/// `tabMenu`.
struct SeasonTabStrip<TabMenu: View>: View {

  let tabs: [SeasonTab]
  let selectedID: Int?
  /// Leading and trailing margin: the rail's, so the word starts where the first card does.
  let inset: CGFloat
  /// The word; nil keeps «Сезон» / «Сезон N».
  var title: String? = nil
  /// The section headers' count after the word (one season's episodes).
  var count: String? = nil
  /// A pill was pressed. Told even when it is already selected; the owner decides whether
  /// that moves anything.
  let onSelect: (SeasonTab) -> Void
  /// A pill's context menu.
  let tabMenu: (SeasonTab) -> TabMenu
  /// The block the line heads (its episode rail) is under the pointer or holds the
  /// keyboard: the line reads as engaged for it too, not only for its own pills (Sasha,
  /// 2026-12-07). An object, so only the line redraws when it changes.
  var block: SeasonBlockEngagement? = nil

  init(tabs: [SeasonTab], selectedID: Int?, inset: CGFloat,
       title: String? = nil, count: String? = nil,
       onSelect: @escaping (SeasonTab) -> Void,
       @ViewBuilder tabMenu: @escaping (SeasonTab) -> TabMenu,
       block: SeasonBlockEngagement? = nil) {
    self.block = block
    self.tabs = tabs
    self.selectedID = selectedID
    self.inset = inset
    self.title = title
    self.count = count
    self.onSelect = onSelect
    self.tabMenu = tabMenu
  }

  /// The pointer is over the line (Mac, iPad).
  @State private var isHovered = false
  /// The selected pill's capsule moves from pill to pill instead of fading in each.
  @Namespace private var selection
  /// A pill was just pressed: the line answers as engaged for a moment on touch too.
  @State private var pressedAt: Date?
  @State private var isRecentlyPressed = false


  /// One season is not a choice: the word says which, and nothing is pressable.
  private var word: String {
    if let title { return title }
    guard tabs.count == 1, let only = tabs.first else { return "Season".localized }
    return String(format: "MediaItem_SeasonSingle".localized, only.first)
  }

  private var isEngaged: Bool { isHovered || isRecentlyPressed || (block?.isEngaged ?? false) }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          // Several seasons: the pills are the line, the selected one says «N сезон».
          if tabs.count <= 1 {
            Text(word)
              .font(SeasonTabMetrics.font)
              .foregroundStyle(.primary)
              .padding(.vertical, SeasonTabMetrics.verticalPadding)
              .padding(.trailing, count != nil ? SeasonTabMetrics.labelGap : 0)
          }

          if let count, tabs.count <= 1 {
            // `SectionHeader`'s count.
            Text(count)
              .font(TypeScale.rowCount)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 7)
              .padding(.vertical, 1)
              .background { Capsule().fill(.fill.secondary) }
          }

          if tabs.count > 1 {
            ForEach(tabs) { tab in
              button(for: tab)
                .id(tab.id)
            }
          }
        }
        // The page's margins where it bleeds (`PageMargins`), `inset` elsewhere.
        .pageMarginPadding(fallback: inset)
        .animation(.easeOut(duration: 0.15), value: isEngaged)
        // The word «сезон» and the capsule slide together from the old pill to the new one.
        .animation(.smooth(duration: 0.35), value: selectedID)
      }
      // A focused pill grows past its own bounds; the scroll view would shave it.
      .scrollClipDisabled()
      // The whole width of the line, not just the pills' run (Sasha, 2026-12-07).
      .onHover { isHovered = $0 }
      // The selected season is always in view: the page opening on season 25 of 29, or
      // the rail scrolled into it, brings its pill along (Sasha, 2026-10-30).
      .onChange(of: selectedID, initial: true) { old, new in
        guard let new, tabs.count > 1 else { return }
        if old == nil || old == new {
          proxy.scrollTo(new, anchor: .center)
        } else {
          withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(new, anchor: .center) }
        }
      }
    }
  }

  @ViewBuilder
  private func button(for tab: SeasonTab) -> some View {
    let isSelected = tab.id == selectedID
    Button {
      onSelect(tab)
      markPressed()
    } label: {
      SeasonPill(tab: tab, isSelected: isSelected, isEngaged: isEngaged, selection: selection)
    }
    .buttonStyle(.plain)
    .contextMenu { DeferredMenuContent { tabMenu(tab) }}
    .accessibilityLabel(tab.spokenLabel)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  /// Engaged for a moment after a press, so a tap on a phone shows the pressed line too —
  /// a pointer keeps it engaged on its own while it is over the line.
  private func markPressed() {
    let now = Date()
    pressedAt = now
    isRecentlyPressed = true
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      if pressedAt == now { isRecentlyPressed = false }
    }
  }
}

extension SeasonTabStrip where TabMenu == EmptyView {
  init(tabs: [SeasonTab], selectedID: Int?, inset: CGFloat,
       title: String? = nil, count: String? = nil,
       onSelect: @escaping (SeasonTab) -> Void) {
    self.init(tabs: tabs, selectedID: selectedID, inset: inset, title: title, count: count,
              onSelect: onSelect, tabMenu: { _ in EmptyView() })
  }
}

/// A season pill: the number (or run), then the glyph if the season is not on kino.pub.
/// Filled when selected, and the number becomes «N сезон» (`SeasonTab.selectedLabel`; the
/// word slides over from the old pill, `morphLabel`); no chrome of its own at rest otherwise.
///
/// A season kino.pub has is primary; one it does not have is secondary — the glyph says
/// the rest.
struct SeasonPill: View {

  let tab: SeasonTab
  let isSelected: Bool
  /// The line is under the pointer, focused or just pressed.
  var isEngaged: Bool = false
  /// The strip's namespace: the selected capsule is one view that moves between pills.
  var selection: Namespace.ID? = nil

  @Environment(\.isFocused) private var isFocused

  /// Primary when it is the selected one or the line is engaged; a season kino.pub lacks
  /// stays tertiary — the glyph says the rest.
  private var textStyle: HierarchicalShapeStyle {
    guard tab.status == .available else { return .tertiary }
    return isSelected || isEngaged || isFocused || isHovered ? .primary : .secondary
  }

  /// The glyph is a character of the text, not an `Image` view, so it sits on the text's
  /// baseline at the text's size.
  private var label: Text {
    let text = isSelected ? tab.selectedLabel : tab.label
    guard let symbol = tab.status.symbol else { return Text(verbatim: text) }
    // Dated soon: «8 📅 29 дек 2026» — counter, calendar, short date (Sasha, 2026-11-14).
    if tab.status == .soon, let date = tab.premiereDateLabel {
      return Text("\(text) \(Image(systemName: symbol)) \(date)")
    }
    // Same font as the number: a smaller one sat on its own baseline, a second label
    // (Sasha, 2026-10-30). `.imageScale(.small)` on the pill keeps it a mark, not a word.
    return Text("\(text) \(Image(systemName: symbol))")
  }

  /// Every pill but a dated soon chip: one number view that keeps its identity whether the
  /// pill is selected or not, with the selected pill's word on either side as views of their
  /// own, matched across pills. Pressing «2» slides «сезон» from after «1» to after «2»; the
  /// numbers never fade, so nothing is drawn twice.
  private var morphLabel: some View {
    let word = isSelected ? tab.selectedWord : nil
    return HStack(alignment: .firstTextBaseline, spacing: 0) {
      if let prefix = word?.prefix, !prefix.isEmpty {
        matchedWord(prefix, id: "prefix")
      }
      Text(verbatim: tab.label)
      if let suffix = word?.suffix, !suffix.isEmpty {
        matchedWord(suffix, id: "suffix")
      }
      if let symbol = tab.status.symbol {
        Text(" \(Image(systemName: symbol))")
      }
    }
  }

  /// The word as one moving object: the copy leaving the old pill and the one arriving in
  /// the new pill share a frame through the strip's namespace, so both ride from the old
  /// place to the new one with the capsule. The leaving copy has to stay for the animation:
  /// removed at once (`.identity`), there was no frame to start from and the word jumped
  /// ahead of the capsule. At full strength in flight it was drawn over the numbers it
  /// passed («се2он»), so it dims as it leaves and comes back as it lands (checked frame by
  /// frame on the Mac, 2026-12-06).
  @ViewBuilder
  private func matchedWord(_ text: String, id: String) -> some View {
    if let selection {
      Text(verbatim: text)
        .matchedGeometryEffect(id: id, in: selection)
        .transition(.asymmetric(
          insertion: .opacity.animation(.easeIn(duration: 0.15).delay(0.12)),
          removal: .opacity.animation(.easeOut(duration: 0.07))))
    } else {
      Text(verbatim: text)
    }
  }

  private var labelFont: Font {
    tab.status == .soon && tab.hasPremiereLabel ? TypeScale.rowCount : SeasonTabMetrics.font
  }

  /// The pointer is over it (Mac, iPad): the system fill says it can be pressed.
  @State private var isHovered = false

  /// Calendar+date soon chips wrap like section-header counters (smaller type, capsule),
  /// not a single-digit circle stretched across «27 июля 2027» (Sasha / KP-23).
  private var isCalendarDateChip: Bool {
    tab.status == .soon && tab.hasPremiereLabel
  }

  var body: some View {
    let chip = Group {
      if isCalendarDateChip { label } else { morphLabel }
    }
      .font(labelFont)
      .imageScale(isCalendarDateChip ? .small : .medium)
      .foregroundStyle(textStyle)
      .contentTransition(.interpolate)
      .lineLimit(isCalendarDateChip ? 2 : 1)
      .multilineTextAlignment(.center)
      .padding(.vertical, isCalendarDateChip ? 3 : SeasonTabMetrics.verticalPadding)
      .padding(.horizontal, isCalendarDateChip ? 7 : SeasonTabMetrics.horizontalPadding)
    Group {
      if isCalendarDateChip {
        // Section-header count capsule: natural width, no forced circle.
        chip
      } else {
        PillWidth { chip }
      }
    }
    .background {
      if isSelected {
        selectedCapsule
      } else if isHovered || isFocused {
        Capsule().fill(.fill.secondary)
      }
    }
    .contentShape(Capsule())
    .onHover { isHovered = $0 }
    .animation(.easeOut(duration: 0.15), value: isHovered)
  }

  @ViewBuilder
  private var selectedCapsule: some View {
    // Engaged, the selected capsule steps up past a hovered pill's `.fill.secondary`
    // (Sasha, 2026-12-07: «выделение светлее… активное»).
    let capsule = Capsule().fill(isEngaged || isFocused ? AnyShapeStyle(.fill) : AnyShapeStyle(.fill.tertiary))
    if let selection {
      capsule.matchedGeometryEffect(id: "selected", in: selection)
    } else {
      capsule
    }
  }
}

/// Lays its one child out at its own size, but never narrower than it is tall — what turns
/// "a number with padding" into a pill whose one-digit form is a circle. A frame cannot say
/// it: `minWidth` wants the height as a number, and the height is the text's, which moves
/// with Dynamic Type.
private struct PillWidth: Layout {

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let size = content.sizeThatFits(proposal)
    return CGSize(width: max(size.width, size.height), height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let content = subviews.first else { return }
    content.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
  }
}

// MARK: - Previews

#if DEBUG
private enum SeasonTabPreviewFixtures {
  static func tab(_ id: Int, _ first: Int, _ last: Int? = nil, _ status: SeasonTab.Status = .available) -> SeasonTab {
    SeasonTab(id: id, first: first, last: last ?? first, status: status)
  }

  static let oneSeason = [tab(1, 1)]
  static let allAvailable = (1...6).map { tab($0, $0) }
  /// kino.pub has 1–3; 4–7 are out and not on it; 8 is announced.
  static let everyStatus = [tab(1, 1), tab(2, 2), tab(3, 3),
                            tab(-1, 4, 7, .unavailable), tab(-2, 8, 8, .soon)]
  /// Two runs of the same kind, side by side with a long one.
  static let runs = [tab(1, 1), tab(2, 2), tab(-1, 4, 35, .unavailable), tab(-2, 36, 37, .soon)]
  /// Enough to scroll, and two-digit numbers.
  static let long = (1...24).map { tab($0, $0) } + [tab(-1, 25, 26, .soon)]
}

private struct SeasonTabStripPreview: View {
  let tabs: [SeasonTab]
  @State private var selectedID: Int?

  init(_ tabs: [SeasonTab], selected: Int? = nil) {
    self.tabs = tabs
    _selectedID = State(initialValue: selected ?? tabs.first?.id)
  }

  var body: some View {
    SeasonTabStrip(tabs: tabs, selectedID: selectedID, inset: 24) { selectedID = $0.id }
  }
}

#Preview("Season strip · one season") {
  SeasonTabStripPreview(SeasonTabPreviewFixtures.oneSeason)
}

#Preview("Season strip · every status") {
  SeasonTabStripPreview(SeasonTabPreviewFixtures.everyStatus, selected: 2)
}

#Preview("Season strip · joined runs") {
  SeasonTabStripPreview(SeasonTabPreviewFixtures.runs, selected: -1)
}

#Preview("Season strip · long, scrolling") {
  SeasonTabStripPreview(SeasonTabPreviewFixtures.long, selected: 12)
}

#Preview("Season strip · Dynamic Type") {
  VStack(alignment: .leading, spacing: 16) {
    SeasonTabStripPreview(SeasonTabPreviewFixtures.oneSeason)
    SeasonTabStripPreview(SeasonTabPreviewFixtures.everyStatus, selected: -1)
  }
  .dynamicTypeSize(.accessibility2)
}
#endif
#endif
