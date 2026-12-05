//
//  LibraryView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend

/// The Library tab on iPhone and iPad (Sasha's layout, 2026-10-30): a list of places —
/// History and each bookmark folder with its own count — then «Недосмотрено» as a
/// rail, then every bookmark as a poster grid with the folder, type and sort pickers the
/// rest of the app filters with. Watching (the followed serials) is a tab of its own.
struct LibraryView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  @StateObject private var catalog: PersonalLibraryCatalog
  /// All Bookmarks, or one folder: the same catalog the Mac and TV Library sections use.
  @StateObject private var bookmarks: LibrarySectionCatalog
  @State private var bookmarksSection: LibrarySection = .allBookmarks
  @State private var width: CGFloat = 390

  /// iPhone: Settings behind a gear in the bar, not a tab of its own.
  private let settings: AnyView?
  @State private var showsSettings = false

  init(catalog: @autoclosure @escaping () -> PersonalLibraryCatalog,
       bookmarks: @autoclosure @escaping () -> LibrarySectionCatalog,
       settings: AnyView? = nil) {
    _catalog = StateObject(wrappedValue: catalog())
    _bookmarks = StateObject(wrappedValue: bookmarks())
    self.settings = settings
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    RouteStack(tab: .library) {
      page
        .platformNavigationTitle("Library")
        .background(Color.Piratic.background)
        .task {
          cardMenu.bind(errorHandler: errorHandler)
          await catalog.fetch()
        }
        .task(id: bookmarksSection) { await bookmarks.activate(bookmarksSection) }
        .task { await cardMenu.refreshFolders() }
        .refreshable {
          await catalog.refresh()
          await bookmarks.refresh()
        }
        .mediaCardNewFolderAlert(cardMenu)
        .handleError(state: $errorHandler.state)
#if os(iOS) || os(visionOS)
        .toolbar {
          if settings != nil {
            ToolbarItem(placement: .primaryAction) {
              Button {
                showsSettings = true
              } label: {
                Label("Settings", systemImage: "gear")
              }
            }
          }
        }
        .sheet(isPresented: $showsSettings) {
          settings
            .environment(\.isSettingsSheet, true)
        }
#endif
    }
  }

  private var metrics: ShelfMetrics { .posters(width: width, typeSize: typeSize) }

  private var page: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        places
        if let continueRow {
          MediaPosterShelf<Int>(
            // «Недосмотрено», not «Продолжить»: these are kino.pub's unfinished lists as
            // they are, and the header opens them with the Все / Сериалы / Фильмы segment —
            // not the Home row's ranking (Sasha, 2026-11-30).
            title: "Library_Unfinished".localized,
            cards: continueRow.cards,
            destination: Route.unfinished,
            navigationLinkProvider: { card in BookmarksRoutes.detailsById(card.itemID) },
            onPlay: { card in cardMenu.play(card) { navigationState.push($0) } },
            contextMenuProvider: { card in contextEntries(card) },
            caption: .always
          )
        }
        allBookmarks
      }
      .padding(.vertical, 8)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  // MARK: - Places

  /// Folders that hold something. One is the grid below — no row, no picker; several
  /// are one Collections row that opens them as tiles (Sasha, 2026-10-30).
  private var folders: [Bookmark] {
    catalog.folders.filter { $0.count != "0" }
  }

  // The page is not a `List` (tried 2026-12-01): its rail and poster grid would be List
  // rows, and a row takes every link and context menu inside it as its own — one tap
  // pushed a whole grid row, every card's menu was the row's first card (simulator).
  private var places: some View {
    VStack(spacing: 0) {
      placeRow(title: "History".localized, systemImage: "clock.arrow.circlepath",
               count: nil, route: .history)
      // «Загружено», as the TV app's Library has it on iPhone: the phone has no sidebar
      // to hold Downloads, so this row is its one way in.
      if FeatureFlags.downloadsEnabled {
        Divider().padding(.leading, metrics.inset)
        placeRow(title: "Downloaded".localized, systemImage: "arrow.down.circle",
                 route: .downloads) {
          DownloadsPlaceCount()
        }
      }
      if folders.count > 1 {
        Divider().padding(.leading, metrics.inset)
        placeRow(title: "BookmarkCollections".localized, systemImage: "square.stack",
                 count: "\(folders.count)", route: .bookmarkFolders(folders))
      }
    }
  }

  /// A navigation cell: `Label` in front, the count as the trailing value, the system
  /// disclosure glyph. The whole row is the hit target and highlights while pressed,
  /// as a table cell does (Sasha, 2026-12-01).
  private func placeRow(title: String, systemImage: String, count: String?, route: Route) -> some View {
    placeRow(title: title, systemImage: systemImage, route: route) {
      if let count { Text(count) }
    }
  }

  private func placeRow<Value: View>(title: String, systemImage: String, route: Route,
                                     @ViewBuilder value: () -> Value) -> some View {
    NavigationLink(value: route) {
      HStack {
        LabeledContent {
          value()
        } label: {
          Label(title, systemImage: systemImage)
        }
        Image(systemName: "chevron.forward")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
      .padding(.vertical, 11)
      .padding(.horizontal, metrics.inset)
      .frame(maxWidth: .infinity, minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(PlaceRowButtonStyle())
  }

  private var continueRow: MediaRow? {
    catalog.rows.first { $0.id == "continue" }
  }

  // MARK: - All Bookmarks

  private var allBookmarks: some View {
    VStack(alignment: .leading, spacing: 6) {
      SectionHeader(title: "Library_AllBookmarks".localized, leadingInset: metrics.inset)
      filterRow
      bookmarksGrid
    }
  }

  /// The folder picker and the filter chips in one row that scrolls edge to edge: the
  /// page margin is the scroll content's inset, not a clip (Sasha, 2026-12-01).
  private var filterRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: LibraryFilterMetrics.spacing) {
        if folders.count > 1 {
          folderMenu
        }
        LibraryFiltersBar(catalog: bookmarks).menus
      }
      .padding(.vertical, LibraryFilterMetrics.verticalPadding)
    }
    .contentMargins(.horizontal, metrics.inset, for: .scrollContent)
    .accessibilityIdentifier("piratic.filter-bar")
  }

  /// All Bookmarks or one folder — the grid's source, as the Mac sidebar picks it.
  private var folderMenu: some View {
    Menu {
      Picker("Library_AllBookmarks".localized, selection: $bookmarksSection) {
        Text("All").tag(LibrarySection.allBookmarks)
        ForEach(folders, id: \.id) { folder in
          Text(folder.title).tag(LibrarySection.folder(folder.id))
        }
      }
    } label: {
      Label(folderTitle, systemImage: "chevron.down")
        .labelStyle(.titleAndIcon)
    }
    .modifier(LibraryFilterGlassStyle(isProminent: bookmarksSection != .allBookmarks))
  }

  private var folderTitle: String {
    guard case .folder(let id) = bookmarksSection,
          let folder = catalog.folders.first(where: { $0.id == id }) else { return "All".localized }
    return folder.title
  }

  @ViewBuilder
  private var bookmarksGrid: some View {
    if bookmarks.cards.isEmpty {
      if bookmarks.isLoading || !bookmarks.isLoaded {
        ProgressView().frame(maxWidth: .infinity).padding()
      } else {
        Text("No Results")
          .foregroundStyle(Color.Piratic.subtitle)
          .frame(maxWidth: .infinity)
          .padding()
      }
    } else {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: metrics.gutter, alignment: .top),
                               count: metrics.columns),
                spacing: metrics.gutter) {
        ForEach(bookmarks.cards) { card in
          NavigationLink(value: Route.detailsById(card.itemID)) {
            MediaCardView(card: card, caption: .always)
              .onAppear { bookmarks.loadMoreContent(after: card) }
          }
          .buttonStyle(MediaCardButtonStyle())
          .modifier(MediaCardContextMenuModifier(
            isEnabled: true,
            entriesProvider: { contextEntries(card) },
            previewCard: card,
            previewSurface: .shelf
          ))
        }
      }
      .padding(.horizontal, metrics.inset)
      // Every card here is bookmarked: the ribbon says nothing (Sasha, 2026-11-30).
      .environment(\.hidesMediaCardBookmarkSymbol, true)
      PaginationFooter(state: bookmarks.paginationState, onRetry: { bookmarks.retryPagination() })
    }
  }

  private func contextEntries(_ card: MediaCard) -> [MediaCardContextEntry] {
    MediaCardContextMenus.entries(
      for: card,
      surface: .shelf,
      menu: cardMenu,
      pushRoute: { navigationState.push($0) },
      openURL: { openURL($0) }
    )
  }
}

/// Every bookmark folder as a tile — its name and how many titles it holds — each
/// opening the folder. Pushed from the Library's Collections row.
struct BookmarkFoldersView: View {
  let folders: [Bookmark]
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 390

  private var metrics: ShelfMetrics { .posters(width: width, typeSize: typeSize) }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: metrics.gutter)],
                spacing: metrics.gutter) {
        ForEach(folders, id: \.id) { folder in
          NavigationLink(value: Route.bookmark(folder)) {
            VStack(alignment: .leading, spacing: 4) {
              Spacer(minLength: 0)
              Text(folder.title)
                .font(.headline)
                .foregroundStyle(Color.Piratic.text)
                .lineLimit(2)
              Text(folder.count)
                .font(.subheadline)
                .foregroundStyle(Color.Piratic.subtitle)
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .bottomLeading)
            .padding()
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(MediaCardButtonStyle())
        }
      }
      .padding(.horizontal, metrics.inset)
      .padding(.vertical, 8)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
    .platformNavigationTitle("BookmarkCollections".localized)
    .background(Color.Piratic.background)
  }
}

/// A table cell's press: the system fill behind the whole row while it is held, and the
/// pointer's highlight on iPad.
private struct PlaceRowButtonStyle: ButtonStyle {
  // Spelled out: the app's own `Configuration` protocol shadows the style's.
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
      .foregroundStyle(Color.Piratic.text)
      .background(configuration.isPressed ? AnyShapeStyle(.fill) : AnyShapeStyle(.clear))
#if os(iOS) || os(visionOS)
      .hoverEffect(.highlight)
#endif
  }
}

/// The Downloads row's count, observed here so a download starting or finishing redraws
/// this text and not the Library page.
private struct DownloadsPlaceCount: View {
  @ObservedObject private var badge = AppContext.shared.downloadsCenter.badge

  var body: some View {
    if badge.count > 0 {
      Text(badge.count, format: .number)
        .contentTransition(.numericText())
        .animation(.default, value: badge.count)
    }
  }
}
