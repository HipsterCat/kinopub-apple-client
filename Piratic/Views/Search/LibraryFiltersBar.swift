//
//  LibraryFiltersBar.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend

/// What `LibraryFiltersBar` drives: a filter, the picker contents, and the apply/clear
/// verbs. `LibraryCatalog` applies picks server-side (`/v1/items`). A collection does
/// not: `/v1/collections/view` takes no parameters, so that page only offers sort.
@MainActor
protocol FilterBarDriver: ObservableObject {
  var filter: LibraryFilter { get }
  var genres: [MediaGenre] { get }
  var countries: [Country] { get }
  /// Where a typed query looks. `nil` on a page that is not a text search.
  var searchField: SearchItemsRequest.Field? { get }
  func update(_ transform: (inout LibraryFilter) -> Void)
  func updateSearchField(_ field: SearchItemsRequest.Field?)
  func clearFilters()
  /// The orders the Sort menu offers. A listing filtered on the device offers only
  /// the ones it can sort by.
  var sortOrders: [MediaSortOrder] { get }
  /// The types the Type menu offers.
  var filterTypes: [MediaType] { get }
  /// Whether the Country menu shows: a listing filtered on the device may not know them.
  var offersCountryFilter: Bool { get }
}

extension FilterBarDriver {
  var searchField: SearchItemsRequest.Field? { nil }
  func updateSearchField(_ field: SearchItemsRequest.Field?) {}
  var sortOrders: [MediaSortOrder] { MediaSortOrder.allCases }
  var filterTypes: [MediaType] { MediaType.allCases }
  var offersCountryFilter: Bool { true }
}

extension LibraryCatalog: FilterBarDriver {}

/// How much of the filter bar a page shows. `.full` is search and the library —
/// those listings accept Type / Genre / Country / Years. `.sort` is a collection
/// or a person's credits: the person endpoint does not implement those chips
/// (Sasha, 2026-11-26), and a collection cannot filter either.
enum LibraryFiltersBarChrome {
  case full
  case sort
  /// The toolbar's grid / list switch alone — no Filters / Sort.
  case layoutOnly
}

/// Sort and filter dropdowns — system `.glass` / `.glassProminent` capsules.
/// On macOS Search they sit centered in the toolbar accessory bar under the
/// trailing search field; on iOS/tvOS they scroll with the grid.
///
/// DESIGN: `CatalogPeriod` (`LibraryFilter.period`) is wired into `/v1/items` — add a
/// Period menu here when the filter chrome is designed (day/week/month/year).
struct LibraryFiltersBar<Catalog: FilterBarDriver>: View {

  @ObservedObject var catalog: Catalog
  var chrome: LibraryFiltersBarChrome = .full
  /// Mac: the menus as icons in the window toolbar (`LibraryFiltersToolbar`), where the
  /// toolbar draws their glass; the chips' own glass and titles are off.
  var iconOnly = false
  /// With `iconOnly`: the menu's name beside its glyph — the current sort, «Фильтры» —
  /// while the window has room for it (`toolbarShowsLabels`).
  var showsToolbarTitle = false
  /// Mac: the menus as submenus of one Filters menu, the system's look inside a menu.
  var asSubmenu = false

  private var years: [YearRange] {
    YearRange.decades(upTo: Calendar.current.component(.year, from: Date()))
  }

  var body: some View {
#if os(macOS)
    // Centered glass chips under the trailing toolbar search (accessory bar).
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      filterChips
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("piratic.filter-bar")
#else
    ScrollView(.horizontal, showsIndicators: false) {
      filterChips
        .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
        .padding(.vertical, LibraryFilterMetrics.verticalPadding)
    }
    .accessibilityIdentifier("piratic.filter-bar")
#endif
  }

  private var filterChips: some View {
    HStack(spacing: LibraryFilterMetrics.spacing) {
      menus
    }
    // Every chip as tall as the tallest (`filterMenu`'s label fills the row).
    .fixedSize(horizontal: false, vertical: true)
#if os(macOS)
    .padding(.horizontal, LibraryFilterMetrics.horizontalInset)
    .padding(.vertical, LibraryFilterMetrics.verticalPadding)
#endif
  }

  // MARK: - Menus

  /// The menus side by side, unwrapped: a toolbar group takes each as an item of its own.
  @ViewBuilder
  var menus: some View {
    sortMenu
    filterMenus
  }

  /// Sort alone: the toolbar keeps it in one place, trailing, apart from the filters.
  /// Named in the Mac toolbar it is a pop-up button — the current order and the system's
  /// up/down chevrons, as the SF Symbols app's font and weight selects (Sasha,
  /// 2026-11-05); without room, the glyph menu.
  @ViewBuilder
  var sort: some View {
    if iconOnly && showsToolbarTitle {
      sortPicker
        .pickerStyle(.menu)
        .fixedSize()
        .help(Text("Sort"))
    } else {
      sortMenu
    }
  }

  private var sortPicker: some View {
    Picker("Sort", selection: Binding(
      get: { catalog.filter.sort },
      set: { order in catalog.update { $0.sort = order } }
    )) {
      ForEach(catalog.sortOrders) { order in
        Text(LocalizedStringKey(order.titleKey)).tag(order)
      }
    }
  }

  /// Whether a filter narrows the list now.
  var hasActiveFilters: Bool { catalog.filter.hasActiveFilters }

  @ViewBuilder
  var filterMenus: some View {
    if chrome == .full {
      typeMenu
      genreMenu
      if catalog.offersCountryFilter {
        countryMenu
      }
      yearMenu

      if catalog.filter.hasActiveFilters {
        if iconOnly {
          Button {
            catalog.clearFilters()
          } label: {
            Label("Clear", systemImage: "xmark")
              .labelStyle(.iconOnly)
          }
          .help(Text("Clear"))
        } else {
          Button {
            catalog.clearFilters()
          } label: {
            Label("Clear", systemImage: "xmark")
          }
        }
      }
    }
  }

  private var sortMenu: some View {
    glassMenu(
      label: LocalizedStringKey(catalog.filter.sort.titleKey),
      icon: "arrow.up.arrow.down",
      isActive: false
    ) {
      // The system draws the check (Sasha, 2026-10-30), not a glyph pasted into one
      // button's label; the checked field says its direction (Podcasts, 2026-12-06).
      SortMenuSections(fields: catalog.sortOrders,
                       field: Binding(
                         get: { catalog.filter.sort },
                         set: { order in
                           catalog.update {
                             $0.sort = order
                             $0.sortDescending = order.prefersDescending
                           }
                         }),
                       descending: Binding(
                         get: { catalog.filter.sortDescending },
                         set: { descending in catalog.update { $0.sortDescending = descending } }),
                       titleKey: \.titleKey,
                       descendingTitleKey: \.descendingTitleKey,
                       ascendingTitleKey: \.ascendingTitleKey)
    }
  }

  private var typeMenu: some View {
    let selected = catalog.filter.contentTypes.union(catalog.filter.contentType.map { [$0] } ?? [])
    return glassMenu(
      label: typeLabel(selected),
      icon: "square.grid.2x2",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.contentType = nil
            $0.contentTypes = []
          }
        }
      ))
      ForEach(catalog.filterTypes) { type in
        Toggle(isOn: Binding(
          get: { selected.contains(type) },
          set: { isOn in
            catalog.update { filter in
              var types = filter.contentTypes
              if let one = filter.contentType { types.insert(one) }
              filter.contentType = nil
              if isOn { types.insert(type) } else { types.remove(type) }
              filter.contentTypes = types
            }
          }
        )) {
          Text(LocalizedStringKey(type.title))
        }
      }
    }
  }

  private func typeLabel(_ selected: Set<MediaType>) -> LocalizedStringKey {
    if selected.count == 1, let only = selected.first {
      return LocalizedStringKey(only.title)
    }
    return "Type"
  }

  private var genreMenu: some View {
    let selected = Set(catalog.filter.genreIDs).union(catalog.filter.genreID.map { [$0] } ?? [])
    let single = selected.count == 1
      ? catalog.genres.first { $0.id == selected.first }
      : nil
    return glassMenu(
      label: single.map { LocalizedStringKey($0.title) } ?? "Genre",
      // The filter sheet's genre glyph. The stacked squares stood taller than the other
      // chips' glyphs and made this one capsule bigger (Sasha, 2026-12-01).
      icon: "theatermasks",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.genreID = nil
            $0.genreIDs = []
          }
        }
      ))
      ForEach(catalog.genres) { genre in
        Toggle(isOn: Binding(
          get: { selected.contains(genre.id) },
          set: { isOn in
            catalog.update { filter in
              var ids = Set(filter.genreIDs)
              if let one = filter.genreID { ids.insert(one) }
              filter.genreID = nil
              if isOn { ids.insert(genre.id) } else { ids.remove(genre.id) }
              filter.genreIDs = ids.sorted()
            }
          }
        )) {
          Text(LocalizedStringKey(genre.title))
        }
      }
    }
  }

  private var countryMenu: some View {
    let selected = catalog.filter.countryIDs.union(catalog.filter.countryID.map { [$0] } ?? [])
    let single = selected.count == 1
      ? catalog.countries.first { $0.id == selected.first }
      : nil
    return glassMenu(
      label: single.map { LocalizedStringKey($0.title) } ?? "Country",
      icon: "globe",
      isActive: !selected.isEmpty
    ) {
      Toggle("Any", isOn: Binding(
        get: { selected.isEmpty },
        set: { isOn in
          guard isOn else { return }
          catalog.update {
            $0.countryID = nil
            $0.countryIDs = []
          }
        }
      ))
      ForEach(catalog.countries, id: \.id) { country in
        Toggle(isOn: Binding(
          get: { selected.contains(country.id) },
          set: { isOn in
            catalog.update { filter in
              var ids = filter.countryIDs
              if let one = filter.countryID { ids.insert(one) }
              filter.countryID = nil
              if isOn { ids.insert(country.id) } else { ids.remove(country.id) }
              filter.countryIDs = ids
            }
          }
        )) {
          Text(LocalizedStringKey(country.title))
        }
      }
    }
  }

  private var yearMenu: some View {
    glassMenu(
      label: catalog.filter.years.map { LocalizedStringKey($0.title) } ?? "Years",
      icon: "calendar",
      isActive: catalog.filter.years != nil
    ) {
      Picker("Years", selection: Binding(
        get: { catalog.filter.years },
        set: { range in catalog.update { $0.years = range } }
      )) {
        Text("Any").tag(YearRange?.none)
        ForEach(years) { range in
          Text(LocalizedStringKey(range.title)).tag(Optional(range))
        }
      }
      .pickerStyle(.inline)
    }
  }

  // MARK: - Building blocks

  /// Same path as UI Lab `UILabGlassChipStyle` — glass on the Menu itself, not bordered.
  @ViewBuilder
  private func glassMenu<Content: View>(
    label: LocalizedStringKey,
    icon: String,
    isActive: Bool,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if asSubmenu {
      // Inside the toolbar's Filters menu: a submenu named for what it narrows, the pick
      // checked inside (`LibraryFiltersToolbar`).
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
      }
    } else if iconOnly {
      // The Mac toolbar's: an icon, the pick named in the tooltip; a filled glyph
      // while it narrows the list.
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
#if os(tvOS)
          // `toolbarLabelStyle` is iOS / macOS only (below); tvOS has no listing toolbar.
          .labelStyle(.iconOnly)
#else
          .toolbarLabelStyle(showsTitle: showsToolbarTitle)
#endif
          .symbolVariant(isActive ? .fill : .none)
      }
      .menuIndicator(.hidden)
      .help(Text(label))
    } else {
      Menu {
        content()
      } label: {
        Label(label, systemImage: icon)
          .labelStyle(.titleAndIcon)
          .lineLimit(1)
          // Fills the row's height, as `filterMenu`'s label: one height for every chip.
          .frame(maxHeight: .infinity)
      }
      .modifier(LibraryFilterGlassStyle(isProminent: isActive, useSolid: false))
    }
  }

  /// Shared Menu chrome for person credits / call sites that still use the static API.
  @ViewBuilder
  static func filterMenu<Content: View>(
    label: LocalizedStringKey,
    icon: String,
    isActive: Bool,
    reduceTransparency: Bool = false,
    highContrast: Bool = false,
    @ViewBuilder content: () -> Content
  ) -> some View {
    Menu {
      content()
    } label: {
      Label(label, systemImage: icon)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        // Fills the height a row of chips settles on (`fixedSize` vertically there), so a
        // taller glyph does not leave one capsule bigger than the rest. Every row of chips
        // must be fixed vertically, or the label takes all the height it is offered.
        .frame(maxHeight: .infinity)
    }
    .modifier(LibraryFilterGlassStyle(
      isProminent: isActive,
      useSolid: false
    ))
  }

  @ViewBuilder
  static func menu<Content: View>(label: LocalizedStringKey,
                                  icon: String,
                                  isActive: Bool,
                                  @ViewBuilder content: () -> Content) -> some View {
    filterMenu(label: label, icon: icon, isActive: isActive, content: content)
  }


}

/// The filter capsules' metrics — a generic `LibraryFiltersBar` cannot hold static
/// stored properties, so they live here.
enum LibraryFilterMetrics {
#if os(tvOS)
  static let spacing: CGFloat = 16
  static let horizontalInset: CGFloat = 80
  static let verticalPadding: CGFloat = 16
  static let controlSize: ControlSize = .large
  static let font: Font = TypeScale.filterControl
#elseif os(macOS)
  static let spacing: CGFloat = 8
  static let horizontalInset: CGFloat = 12
  static let verticalPadding: CGFloat = 4
  static let controlSize: ControlSize = .regular
  static let font: Font = TypeScale.filterControl
  /// Around a chip's label inside its glass capsule — the toolbar items' proportions.
  static let chipHorizontalPadding: CGFloat = 12
  static let chipVerticalPadding: CGFloat = 10
#else
  static let spacing: CGFloat = 10
  static let horizontalInset: CGFloat = 16
  static let verticalPadding: CGFloat = 8
  static let controlSize: ControlSize = .regular
  static let font: Font = TypeScale.filterControl
#endif
}

/// Glass chip styling — mirrors UI Lab. Solid bordered fallback only for Reduce
/// Transparency / increased contrast.
struct LibraryFilterGlassStyle: ViewModifier {
  var isProminent: Bool
  var useSolid: Bool = false
  var controlSize: ControlSize = LibraryFilterMetrics.controlSize

  func body(content: Content) -> some View {
    Group {
      if useSolid {
        if isProminent {
          content
                .buttonStyle(.glassProminent)
//            .tint(Color.Piratic.accent)
        } else {
          content
//              /* */ .buttonStyle(.glass)
            .buttonStyle(.bordered)
        }
      } else if isProminent {
        content
          .buttonStyle(.glassProminent)
//          .tint(Color.Piratic.accent)
//          .piraticGlass(in: .capsule, tint: Color.Piratic.accent, interactive: true)
      } else {
#if os(macOS)
        // On the Mac `.buttonStyle(.glass)` over a page draws a solid light-grey slab, not
        // the dark rimmed glass the toolbar gives its Sort beside it (Sasha, 2026-12-02):
        // the glass surface itself, under a plain button.
        content
          // Borderless keeps the pop-up's ⌄ that the toolbar's Sort shows; plain lost it.
          .buttonStyle(.borderless)
          .menuIndicator(.visible)
          .padding(.horizontal, LibraryFilterMetrics.chipHorizontalPadding)
          .padding(.vertical, LibraryFilterMetrics.chipVerticalPadding)
          .contentShape(.capsule)
          .piraticGlass(in: .capsule, interactive: true)
#else
        content
          // System glass — required for accessory-bar filter chips (UI Lab path).
          .buttonStyle(.glass)
#endif
      }
    }
    .buttonBorderShape(.capsule)
    .controlSize(controlSize)
#if os(macOS)
    // A Mac `Menu` is its own bordered pop-up until it is told to be a button.
    .menuStyle(.button)
#endif
  }
}

#if DEBUG
#Preview("Library filters") {
  LibraryFiltersBar(
    catalog: LibraryCatalog(
      itemsService: VideoContentServiceMock(),
      authState: AuthState(
        authService: AuthorizationServiceMock(),
        accessTokenService: AccessTokenServiceMock()
      ),
      errorHandler: ErrorHandler()
    )
  )
  .background(Color.Piratic.background)
  // .preferredColorScheme(.dark)
}
#endif

#if !os(tvOS)
/// The listing pages' toolbar: layout Menu, Filters, then Sort (arrows) farthest
/// trailing — Mac-style. Attach before `.catalogGridChrome()`.
struct LibraryFiltersToolbar<Catalog: FilterBarDriver>: ToolbarContent {
  @ObservedObject var catalog: Catalog
  var chrome: LibraryFiltersBarChrome = .full
  @Binding var showingFilters: Bool
  @Environment(\.toolbarShowsLabels) private var showsLabels

  var body: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      LibraryViewOptionsMenu()
    }
    if chrome == .full {
#if !os(visionOS)
      ToolbarSpacer(.fixed, placement: .primaryAction)
#endif
      ToolbarItem(placement: .primaryAction) {
        LibraryFiltersButton(
          activeCount: catalog.filter.activeFilterCount,
          action: { showingFilters = true },
          showsTitle: showsLabels
        )
      }
    }
    if chrome != .layoutOnly {
#if !os(visionOS)
      ToolbarSpacer(.fixed, placement: .primaryAction)
#endif
      ToolbarItem(placement: .primaryAction) {
        LibrarySortMenu(catalog: catalog, showsTitle: showsLabels)
      }
    }
  }
}

extension EnvironmentValues {
  /// Whether the listing toolbar's menus name themselves beside their glyphs. Set by
  /// `catalogGridChrome()` from the page's width.
  @Entry var toolbarShowsLabels = false
}

extension View {
  /// A toolbar menu's label: glyph and name with room, glyph alone without.
  @ViewBuilder
  func toolbarLabelStyle(showsTitle: Bool) -> some View {
    if showsTitle {
      labelStyle(.titleAndIcon)
    } else {
      labelStyle(.iconOnly)
    }
  }

  /// What a listing page with `LibraryFiltersToolbar` needs around its grid: the chosen
  /// posters / list layout, and whether its toolbar has room for names.
  func catalogGridChrome() -> some View {
    modifier(CatalogGridChrome())
  }
}

private struct CatalogGridChrome: ViewModifier {
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  @State private var showsLabels = false

  /// The page's width past which the toolbar shows «Фильтры» beside its glyph;
  /// below it, the glyph alone. Unused on macOS — the window's
  /// `windowToolbarLabelStyle` decides icon vs title (KP-105).
  nonisolated private static let labelledToolbarWidth: CGFloat = 760

  func body(content: Content) -> some View {
    content
      .environment(\.mediaGridLayout, MediaGridLayout.resolved(from: layoutRaw))
#if os(macOS)
      // Always put a title on the Label; `.windowToolbarLabelStyle` (and View ›)
      // choose whether the system shows it beside the glyph.
      .environment(\.toolbarShowsLabels, true)
#else
      .onGeometryChange(for: Bool.self) { proxy in
        proxy.size.width >= Self.labelledToolbarWidth
      } action: { fits in
        showsLabels = fits
      }
      .environment(\.toolbarShowsLabels, showsLabels)
#endif
  }
}
#endif
