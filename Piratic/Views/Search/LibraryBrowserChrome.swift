//
//  LibraryBrowserChrome.swift
//  Piratic
//
//  Catalog / listing chrome: layout Menu (grid/list), Filters button, separate
//  Sort menu (arrows, trailing), and Notes-style count for `.navigationSubtitle`
//  under the title (Catalog and category screens — not the empty Search root).
//  Sort also lives in the Filter & Sort sheet (field + direction).
//

import SwiftUI
import PiraticUI
import KinoPubBackend

#if !os(tvOS)

/// Notes-style count under the page title («Всего 54 593», «Найдено 145 — 2 фильтра»).
enum LibraryBrowserSubtitle {
  static func text(resultCount: Int?,
                   isLoading: Bool,
                   isSearching: Bool,
                   activeFilterCount: Int) -> String {
    if isLoading {
      return String(localized: resultCount == nil ? "Loading" : "Updating")
    }
    guard let resultCount else { return "" }
    let formatted = resultCount.formatted(.number.grouping(.automatic))
    if isSearching {
      if activeFilterCount > 0 {
        return String(format: String(localized: "Catalog_FoundWithFilters"),
                      formatted, activeFilterCount)
      }
      return String(format: String(localized: "Catalog_Found"), formatted)
    }
    return String(format: String(localized: "Catalog_Total"), formatted)
  }

  @MainActor
  static func text(for catalog: LibraryCatalog) -> String {
    let count = text(resultCount: catalog.resultCount,
                     isLoading: catalog.isLoading,
                     isSearching: catalog.isSearching,
                     activeFilterCount: 0)
    // Podcasts: «0 Episodes (Filtered by: Unplayed)» — the filters by name, not a number
    // (Sasha, 2026-12-06: «надписи, пометка что отфильтровано»).
    let names = filterNames(catalog.filter, genres: catalog.genres, countries: catalog.countries)
    guard !names.isEmpty, !count.isEmpty else { return count }
    return count + " · " + String(format: String(localized: "Catalog_FilteredBy"),
                                  names.formatted(.list(type: .and, width: .narrow)))
  }

  /// What narrows the listing, in words: types, genres, countries, years, the rest.
  static func filterNames(_ filter: LibraryFilter, genres: [MediaGenre], countries: [Country]) -> [String] {
    var names: [String] = []
    names += filter.kinds.sorted { $0.rawValue < $1.rawValue }.map { $0.titleKey.localized }
    let types = filter.contentTypes.isEmpty ? filter.contentType.map { [$0] } ?? [] : Array(filter.contentTypes)
    names += types.sorted { $0.rawValue < $1.rawValue }.map { $0.titleKey.localized }
    let genreIDs = filter.genreIDs.isEmpty ? filter.genreID.map { [$0] } ?? [] : filter.genreIDs
    let genreNames = genreIDs.compactMap { id in genres.first { $0.id == id }?.title }
    names += genreNames
    let countryIDs = filter.countryIDs.isEmpty ? filter.countryID.map { [$0] } ?? [] : Array(filter.countryIDs)
    let countryNames = countryIDs.sorted().compactMap { id in countries.first { $0.id == id }?.title }
    names += countryNames
    if let years = filter.years {
      names.append(years.title)
    } else {
      switch (filter.yearFrom, filter.yearTo) {
      case let (from?, to?): names.append(YearRange(from: from, to: to).title)
      case let (from?, nil): names.append(String(format: "from %lld".localized, from))
      case let (nil, to?): names.append(String(format: "to %lld".localized, to))
      default: break
      }
    }
    if let quality = filter.minimumQuality { names.append(quality.title) } else if filter.want4K { names.append("4K") }
    // The rest have no short name of their own: counted, so nothing narrows unsaid.
    // A genre or country not in the loaded lists is not named: it stays in the count.
    let named = (types.isEmpty && filter.kinds.isEmpty ? 0 : 1) + (genreNames.isEmpty ? 0 : 1)
      + (countryNames.isEmpty ? 0 : 1)
      + (filter.years != nil || filter.yearFrom != nil || filter.yearTo != nil ? 1 : 0)
      + (filter.minimumQuality != nil || filter.want4K ? 1 : 0)
    let others = filter.activeFilterCount - named
    if others > 0 {
      names.append(String(format: String(localized: "Catalog_MoreFilters"), others))
    }
    return names
  }
}

/// Trailing toolbar Menu: posters / list only. Sort is a separate control.
struct LibraryViewOptionsMenu: View {
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue

  private var currentLayout: MediaGridLayout { MediaGridLayout.resolved(from: layoutRaw) }

  var body: some View {
    Menu {
      Picker(selection: layoutBinding) {
        ForEach(MediaGridLayout.allCases) { layout in
          Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage)
            .tag(layout.rawValue)
        }
      } label: {
        Text("View Options")
      }
      .pickerStyle(.inline)
    } label: {
      Label(LocalizedStringKey(currentLayout.titleKey), systemImage: currentLayout.systemImage)
        .labelStyle(.iconOnly)
    }
    .help(Text(LocalizedStringKey(currentLayout.titleKey)))
    .accessibilityLabel(Text("View Options"))
  }

  private var layoutBinding: Binding<String> {
    Binding(
      get: { MediaGridLayout.resolved(from: layoutRaw).rawValue },
      set: { layoutRaw = $0 }
    )
  }
}

/// The one Sort menu: the catalog's toolbar and a person's filmography draw this same
/// control, with the same items in the same order (Sasha, 2026-12-02).
///
/// The fields as Apple Podcasts lists them (`SortMenuSections`): the checked one says its
/// direction, and picking it again turns it round.
/// In the toolbar the glass is the toolbar's; `inPage` gives it the same glass capsule
/// over a page.
struct LibrarySortMenu<Catalog: FilterBarDriver>: View {
  @ObservedObject var catalog: Catalog
  var showsTitle = true
  /// Over a page rather than in the window toolbar: a glass capsule of its own.
  var inPage = false

  var body: some View {
    if inPage {
      menu
        .fixedSize()
        .modifier(LibraryFilterGlassStyle(isProminent: false))
    } else {
      menu
    }
  }

  private var menu: some View {
    Menu {
      SortMenuSections(fields: catalog.sortOrders,
                       field: sortBinding,
                       descending: descendingBinding,
                       titleKey: \.titleKey,
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey)
    } label: {
      if showsTitle {
        Label(LocalizedStringKey(catalog.filter.sort.titleKey),
              systemImage: "arrow.up.arrow.down")
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
      } else {
        Label("Sort_By", systemImage: "arrow.up.arrow.down")
          .labelStyle(.iconOnly)
      }
    }
    .help(Text("Sort_By"))
  }

  private var descendingBinding: Binding<Bool> {
    Binding(
      get: { catalog.filter.sortDescending },
      set: { descending in catalog.update { $0.sortDescending = descending } }
    )
  }

  private var sortBinding: Binding<MediaSortOrder> {
    Binding(
      get: { catalog.filter.sort },
      set: { order in
        catalog.update {
          $0.sort = order
          $0.sortDescending = order.prefersDescending
        }
      }
    )
  }
}

/// Native `.searchScopes` under the Search field: Everywhere / Titles / People.
/// Maps onto `LibraryCatalog.searchField` (`nil` / `.title` / `.cast`).
enum LibrarySearchScope: String, CaseIterable, Identifiable, Hashable {
  case everywhere
  case titles
  case people

  var id: String { rawValue }

  /// Short labels for the scope bar (not the long tvOS chip menu copy).
  var titleKey: String {
    switch self {
    case .everywhere: return "Scope_Bar_Everywhere"
    case .titles: return "Scope_Bar_Titles"
    case .people: return "Scope_Bar_People"
    }
  }

  var field: SearchItemsRequest.Field? {
    switch self {
    case .everywhere: return nil
    case .titles: return .title
    case .people: return .cast
    }
  }

  static func from(_ field: SearchItemsRequest.Field?) -> LibrarySearchScope {
    switch field {
    case .title: return .titles
    case .cast, .director: return .people
    case nil: return .everywhere
    }
  }
}

/// Native toolbar Filters control.
/// Idle: plain three-line glyph. Active: filled circle + system badge.
/// No nested capsule, no `.glass` / `.bordered`.
struct LibraryFiltersButton: View {
  let activeCount: Int
  let action: () -> Void
  var showsTitle = true

  private var symbol: String {
    activeCount > 0
      ? "line.3.horizontal.decrease.circle.fill"
      : "line.3.horizontal.decrease"
  }

  var body: some View {
    Button(action: action) {
      if showsTitle {
        Label("Filters", systemImage: symbol)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
          // A Mac toolbar draws a Button's title semibold but a Menu's regular;
          // keep «Фильтры» the same weight as the Sort menu beside it.
          .fontWeight(.regular)
      } else {
        Label("Filters", systemImage: symbol)
          .labelStyle(.iconOnly)
      }
    }
    .badge(activeCount > 0 ? activeCount : 0)
    .help(Text("Filters"))
    .accessibilityValue(activeCount > 0
                        ? Text("\(activeCount)")
                        : Text("None"))
  }
}

extension View {
  /// Native scope bar under `.searchable` — Everywhere / Titles / People.
  func librarySearchScopes(_ scope: Binding<LibrarySearchScope>) -> some View {
    searchScopes(scope) {
      ForEach(LibrarySearchScope.allCases) { item in
        Text(LocalizedStringKey(item.titleKey)).tag(item)
      }
    }
  }
}

#endif

/// A Sort menu's items, for any list that sorts — as Apple Podcasts' Library sorts its
/// shows (Sasha, 2026-12-06): one flat list of fields whose names never change; the
/// current one is checked and says its direction underneath («Сначала новые», «А → Я»),
/// and picking it again turns the direction round. Another field starts in its own
/// direction (the caller's `field` binding resets it). A `Toggle` per field, so the
/// system draws the check and reports a press on the checked item too — an inline
/// `Picker` stays silent when its current pick is picked again. The label's second
/// `Text` is the menu item's subtitle (`NSMenuItem.subtitle` on the Mac, `UIMenuElement`
/// subtitle on iOS). The catalog's Sort (`LibrarySortMenu`), Downloads, «Подборки» and
/// the lists put these same items in their menus.
struct SortMenuSections<Field: Hashable>: View {
  let fields: [Field]
  @Binding var field: Field
  @Binding var descending: Bool
  let titleKey: (Field) -> String
  let descendingTitleKey: (Field) -> String
  let ascendingTitleKey: (Field) -> String
  /// Off for an order that has no direction — a list's own order, as Podcasts' «Manual»:
  /// no second line, and picking it again changes nothing.
  var hasDirection: (Field) -> Bool = { _ in true }

  var body: some View {
    ForEach(fields, id: \.self) { option in
      Toggle(isOn: Binding(
        get: { option == field },
        set: { _ in
          if option == field {
            if hasDirection(option) { descending.toggle() }
          } else {
            field = option
          }
        }
      )) {
        Text(LocalizedStringKey(titleKey(option)))
        if option == field && hasDirection(option) {
          Text(LocalizedStringKey(descending ? descendingTitleKey(option) : ascendingTitleKey(option)))
        }
      }
    }
  }
}
