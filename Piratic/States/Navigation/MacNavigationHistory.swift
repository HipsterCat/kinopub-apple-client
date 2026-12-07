//
//  MacNavigationHistory.swift
//  Piratic
//
//  The main window's Back / Forward, as Finder's and Safari's: one history for the whole
//  window, across sidebar places, Search and pushed pages — not a stack per place
//  (Sasha, 2026-11-29: switching place or searching lost where you were). Absent until
//  there is somewhere to go; a click steps, a press and hold (or right click) lists the
//  steps, as Finder's do. Public SwiftUI only: `Menu(primaryAction:)` with its
//  indicator hidden is AppKit's click-and-hold pull-down.
//

import SwiftUI
import KinoPubBackend

#if os(macOS)
/// Where the window is: its sidebar place and what was pushed there.
struct NavigationLocation: Hashable {
  var tab: NavigationTabs
  var path: [Route]
}

/// The window's steps. `back` runs oldest first, `forward` nearest last, the way the
/// Settings window's `SettingsHistory` keeps them.
@Observable
final class MacNavigationHistory {
  private(set) var back: [NavigationLocation] = [] { didSet { noteSteps() } }
  private(set) var forward: [NavigationLocation] = [] { didSet { noteSteps() } }
  /// There is somewhere to go back or forward to. Stored, and written only when it flips,
  /// so the window's toolbar (which shows the buttons or not) does not re-run on every
  /// step the way a read of `back` would make it.
  private(set) var hasSteps = false
  /// The move Back / Forward is making: when it lands it is not a new step.
  @ObservationIgnored private var expected: NavigationLocation?
  /// Title page names seen this session, for the history menus (a route holds an id).
  @ObservationIgnored private var titles: [Int: String] = [:]
  /// A sidebar place's name and glyph, as the sidebar shows them — set by the window's
  /// shell, which knows the places (bookmark folders among them).
  @ObservationIgnored var placeLabel: (NavigationTabs) -> (title: String, systemImage: String) = { _ in
    ("Home".localized, "house")
  }
  /// Enough for a long evening; the oldest steps go first.
  static let limit = 60

  var canGoBack: Bool { !back.isEmpty }
  var canGoForward: Bool { !forward.isEmpty }
  private func noteSteps() {
    let has = !back.isEmpty || !forward.isEmpty
    if has != hasSteps { hasSteps = has }
  }

  /// The window moved: a place picked, a page pushed or popped, Search opened.
  func didMove(from old: NavigationLocation, to new: NavigationLocation) {
    if let expected {
      self.expected = nil
      if expected == new { return }
    }
    guard old != new else { return }
    // The stack's own pop to where Back would go (a reselected sidebar row going to its
    // root) is Back, not a step: Forward still returns to the page.
    if old.tab == new.tab, new.path.count < old.path.count,
       Array(old.path.prefix(new.path.count)) == new.path, back.last == new {
      back.removeLast()
      forward.append(old)
      return
    }
    back.append(old)
    if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    forward.removeAll()
  }

  /// The step `steps` back (1 = Back), with the history moved there. Nil past the end.
  func goBack(_ steps: Int = 1, from current: NavigationLocation) -> NavigationLocation? {
    guard steps >= 1, steps <= back.count else { return nil }
    let index = back.count - steps
    let target = back[index]
    // What is skipped over, and where the window is now, become Forward — nearest last.
    forward.append(current)
    forward.append(contentsOf: back[(index + 1)...].reversed())
    back.removeSubrange(index...)
    expected = target
    return target
  }

  /// The step `steps` forward (1 = Forward), with the history moved there.
  func goForward(_ steps: Int = 1, from current: NavigationLocation) -> NavigationLocation? {
    guard steps >= 1, steps <= forward.count else { return nil }
    let index = forward.count - steps
    let target = forward[index]
    back.append(current)
    back.append(contentsOf: forward[(index + 1)...].reversed())
    forward.removeSubrange(index...)
    expected = target
    return target
  }

  /// A title page's name, once it has one.
  func remember(title: String, for itemID: Int) {
    guard !title.isEmpty else { return }
    titles[itemID] = title
  }

  func title(for itemID: Int) -> String? { titles[itemID] }
}

extension NavigationState {
  /// The place on screen and its path.
  var currentLocation: NavigationLocation {
    NavigationLocation(tab: selectedTab, path: self[path: selectedTab])
  }

  /// Puts the window back at `location`: its place, then its path (a path written to a
  /// place not selected yet would be read as that stack tearing down).
  func restore(_ location: NavigationLocation) {
    if selectedTab != location.tab { selectedTab = location.tab }
    self[path: location.tab] = location.path
  }

  func goBack(_ steps: Int = 1) {
    guard let target = macHistory.goBack(steps, from: currentLocation) else { return }
    restore(target)
  }

  func goForward(_ steps: Int = 1) {
    guard let target = macHistory.goForward(steps, from: currentLocation) else { return }
    restore(target)
  }
}

/// Watches the window's place and writes each move into the history. A view of its own,
/// so only it — not the shell — re-runs on every push and switch.
struct MacNavigationHistoryRecorder: View {
  @Environment(NavigationState.self) private var navigationState

  var body: some View {
    Color.clear
      .accessibilityHidden(true)
      .onChange(of: navigationState.currentLocation) { old, new in
        navigationState.macHistory.didMove(from: old, to: new)
      }
  }
}

extension View {
  /// Back / Forward at the toolbar's leading end while the window has steps. On every
  /// pushed page as well as on the places' roots: a pushed page's toolbar does not carry
  /// the shell's items (the title page showed no Back at all).
  func macNavigationHistoryToolbar() -> some View {
    modifier(MacNavigationHistoryToolbar())
  }
}

/// The page under the toolbar is dark-forced and its rows are under the toolbar (the
/// title page over its blurred picture, scrolled): Back / Forward draw their glyphs for
/// that dark glass. Set by the page, read by the window's history items.
struct MacToolbarOverDarkPageKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

private struct MacNavigationHistoryToolbar: ViewModifier {
  @Environment(NavigationState.self) private var navigationState
  @State private var overDarkPage = false

  func body(content: Content) -> some View {
    // Off a clear overlay, as the Settings gear (`MacSettingsGear`), so the pair's glass
    // is the gear's.
    content
      .onPreferenceChange(MacToolbarOverDarkPageKey.self) { overDarkPage = $0 }
      .overlay {
        Color.clear
          .allowsHitTesting(false)
          .accessibilityHidden(true)
          .toolbar {
            if navigationState.macHistory.hasSteps {
              ToolbarItem(placement: .navigation) {
                MacNavigationHistoryButtons(overDarkPage: overDarkPage)
              }
            }
          }
      }
  }
}

/// Back and Forward in one capsule at the toolbar's leading end, as Finder's. Each is a
/// pull-down: a click steps once, a press and hold lists where it goes.
struct MacNavigationHistoryButtons: View {
  /// Over a dark-forced page's rows (`MacToolbarOverDarkPageKey`). A Menu's glyph does not
  /// follow the glass under it as a plain button's does: the chevrons stayed black on the
  /// dark glass beside the gear's white (Sasha, 2026-12-05). Dark on the group alone; on
  /// the inner labels it did nothing, on light glass at the top it drew white on white.
  var overDarkPage = false
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let history = navigationState.macHistory
    // The system's navigation pair (Finder's): one capsule with a hairline between.
    ControlGroup {
      Menu {
        // Nearest first, as Finder lists them.
        ForEach(Array(history.back.reversed().enumerated()), id: \.offset) { offset, location in
          entry(location) { navigationState.goBack(offset + 1) }
        }
      } label: {
        Label("Back", systemImage: "chevron.left")
      } primaryAction: {
        navigationState.goBack()
      }
      .disabled(!history.canGoBack)
      .help(Text("Back"))
      .accessibilityLabel(Text("Back"))

      Menu {
        ForEach(Array(history.forward.reversed().enumerated()), id: \.offset) { offset, location in
          entry(location) { navigationState.goForward(offset + 1) }
        }
      } label: {
        Label("Forward", systemImage: "chevron.right")
      } primaryAction: {
        navigationState.goForward()
      }
      .disabled(!history.canGoForward)
      .help(Text("Forward"))
      .accessibilityLabel(Text("Forward"))
    }
    .controlGroupStyle(.navigation)
    .menuIndicator(.hidden)
    .labelStyle(.iconOnly)
    .environment(\.colorScheme, overDarkPage ? .dark : colorScheme)
  }

  private func entry(_ location: NavigationLocation, action: @escaping () -> Void) -> some View {
    let label = label(for: location)
    return Button(action: action) {
      Label(label.title, systemImage: label.systemImage)
    }
  }

  /// The page's name: the top of the path, or the place itself at its root.
  private func label(for location: NavigationLocation) -> (title: String, systemImage: String) {
    let place = navigationState.macHistory.placeLabel(location.tab)
    guard let top = location.path.last else { return place }
    let history = navigationState.macHistory
    switch top {
    case .details(let item):
      return (item.displayTitle, item.isSeries ? "tv" : "film")
    case .detailsById(let id), .detailsFromBanner(let id, _):
      return (history.title(for: id) ?? place.title, "film")
    case .person(let person):
      return (person.name, "person")
    case .collection(let collection) where !collection.title.isEmpty:
      return (collection.title, "rectangle.stack")
    case .shortcutItems(_, _, let title), .filteredShelf(_, let title),
         .shortcutShelf(_, _, let title), .tmdbList(_, let title, _):
      return (title, "square.grid.2x2")
    case .bookmark(let bookmark):
      return (bookmark.title, "bookmark")
    case .season(let season):
      return (season.title.isEmpty ? place.title : season.title, "tv")
    case .ratingsAndReviews(let payload):
      return (payload.item.displayTitle, "star")
    case .sourceReviews(let payload):
      return (payload.source.name, "text.bubble")
    case .castAndCrew(let payload):
      return (payload.item.displayTitle, "person.2")
    case .awards(let payload):
      return (payload.item.displayTitle, "trophy")
    case .titleVideos(let payload):
      return (payload.item.displayTitle, "play.rectangle")
    case .history:
      return ("History".localized, "clock.arrow.circlepath")
    case .continueWatching:
      return ("Library_Unfinished".localized, "play.circle")
    case .watchlist:
      return ("Library_Subscriptions".localized, "bell")
    default:
      return place
    }
  }
}
extension FocusedValues {
  /// The front library window's navigation, for the Go menu.
  @Entry var macNavigation: NavigationState?
}

/// Finder's Go menu: Back ⌘[ and Forward ⌘] for the front window.
struct MacNavigationCommands: Commands {
  @FocusedValue(\.macNavigation) private var navigation: NavigationState?

  var body: some Commands {
    CommandMenu("Go") {
      Button("Back") { navigation?.goBack() }
        .keyboardShortcut("[", modifiers: .command)
        .disabled(navigation?.macHistory.canGoBack != true)
      Button("Forward") { navigation?.goForward() }
        .keyboardShortcut("]", modifiers: .command)
        .disabled(navigation?.macHistory.canGoForward != true)
    }
  }
}
#endif
