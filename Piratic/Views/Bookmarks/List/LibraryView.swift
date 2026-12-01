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
#if os(iOS)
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

  /// A plain `List`, so History and Collections are the system's own navigation cells:
  /// the whole row taps and clicks, highlights while pressed, and carries the system
  /// disclosure (Sasha, 2026-12-01 — the hand-built row was not). The rail and the
  /// grid are rows of their own, without separators or insets; the grid goes in row by
  /// row, so the List keeps it lazy.
  private var page: some View {
    List {
      Section {
        places
      }
      .listRowInsets(EdgeInsets(top: 0, leading: metrics.inset, bottom: 0, trailing: metrics.inset))
      .listSectionSeparator(.hidden)

      if let continueRow {
        MediaPosterShelf<Int>(
          // «Недосмотрено», not «Продолжить»: these are kino.pub's unfinished lists as
          // they are, and the header opens them with the Все / Сериалы / Фильмы segment —
          // not the Home row's ranking (Sasha, 2026-11-30).
          title: "Library_Unfinished".localized,
          cards: continueRow.cards,
          // A Button, not a link: a List row takes every NavigationLink in it as the
          // row's own (all fire on a tap, each grows a disclosure chevron).
          onOpen: { navigationState.push(Route.unfinished) },
          navigationLinkProvider: { card in BookmarksRoutes.detailsById(card.itemID) },
          onPlay: { card in cardMenu.play(card) { navigationState.push($0) } },
          contextMenuProvider: { card in contextEntries(card) },
          caption: .always
        )
        .padding(.top, 28)
        .plainListRow()
      }
      allBookmarks
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  // MARK: - Places

  /// Folders that hold something. One is the grid below — no row, no picker; several
  /// are one Collections row that opens them as tiles (Sasha, 2026-10-30).
  private var folders: [Bookmark] {
    catalog.folders.filter { $0.count != "0" }
  }

  @ViewBuilder
  private var places: some View {
    placeRow(title: "History".localized, systemImage: "clock.arrow.circlepath",
             count: nil, route: .history)
    if folders.count > 1 {
      placeRow(title: "BookmarkCollections".localized, systemImage: "square.stack",
               count: "\(folders.count)", route: .bookmarkFolders(folders))
    }
  }

  /// A system navigation cell: `Label` in front, the count as the trailing value.
  private func placeRow(title: String, systemImage: String, count: String?, route: Route) -> some View {
    NavigationLink(value: route) {
      LabeledContent {
        if let count { Text(count) }
      } label: {
        Label(title, systemImage: systemImage)
      }
    }
  }

  private var continueRow: MediaRow? {
    catalog.rows.first { $0.id == "continue" }
  }

  // MARK: - All Bookmarks

  @ViewBuilder
  private var allBookmarks: some View {
    SectionHeader(title: "Library_AllBookmarks".localized, leadingInset: metrics.inset)
      .padding(.top, 28)
      .plainListRow()
    filterRow
      .plainListRow()
    bookmarksGrid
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

  /// The cards in rows of `metrics.columns`, each row a List row.
  private var gridRows: [[MediaCard]] {
    let columns = max(metrics.columns, 1)
    return stride(from: 0, to: bookmarks.cards.count, by: columns).map {
      Array(bookmarks.cards[$0..<min($0 + columns, bookmarks.cards.count)])
    }
  }

  @ViewBuilder
  private var bookmarksGrid: some View {
    if bookmarks.cards.isEmpty {
      Group {
        if bookmarks.isLoading || !bookmarks.isLoaded {
          ProgressView().frame(maxWidth: .infinity).padding()
        } else {
          Text("No Results")
            .foregroundStyle(Color.Piratic.subtitle)
            .frame(maxWidth: .infinity)
            .padding()
        }
      }
      .plainListRow()
    } else {
      ForEach(gridRows, id: \.first?.id) { row in
        HStack(alignment: .top, spacing: metrics.gutter) {
          ForEach(row) { card in
            gridCard(card)
              .frame(maxWidth: .infinity, alignment: .top)
          }
          // The last row keeps the columns' width.
          ForEach(row.count..<max(metrics.columns, 1), id: \.self) { _ in
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
          }
        }
        .padding(.horizontal, metrics.inset)
        .padding(.bottom, metrics.gutter)
        .plainListRow()
      }
      // Every card here is bookmarked: the ribbon says nothing (Sasha, 2026-11-30).
      .environment(\.hidesMediaCardBookmarkSymbol, true)
      PaginationFooter(state: bookmarks.paginationState, onRetry: { bookmarks.retryPagination() })
        .plainListRow()
    }
  }

  /// A Button that pushes, not a NavigationLink: a List row takes every link in it as
  /// the row's own, so one tap pushed the whole row's titles and each card grew a
  /// disclosure chevron (verified on the iPad simulator, 2026-12-01).
  private func gridCard(_ card: MediaCard) -> some View {
    Button {
      navigationState.push(Route.detailsById(card.itemID))
    } label: {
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

private extension View {
  /// A List row that is a block of the page: no insets, separator or row background.
  func plainListRow() -> some View {
    listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}
