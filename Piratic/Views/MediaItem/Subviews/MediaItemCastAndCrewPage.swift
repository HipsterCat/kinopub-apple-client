//
//  MediaItemCastAndCrewPage.swift
//  Piratic
//
//  Full cast & crew for a title — what the cast rail's header opens on iOS / iPadOS /
//  macOS. Local filter + All / Cast / Crew, round avatars, no generic «Актёр» labels.
//  Nothing here fetches: the company travelled in the route.
//
//  Mac and iPad (regular width): Music's Artists — the people in a sidebar of the page's
//  own, sectioned as the list is, and the chosen one's heading, facts and filmography
//  beside it (`PersonItemsView` as a pane) (Sasha, 2026-12-01).
//
//  macOS: no `.searchable` — the split view owns that field for app Search
//  (`macSidebarSearch`), and a nested one stole its prompt and routed typing into catalog
//  Search. «Поиск по составу» is a field of the page's toolbar instead
//  (`MacToolbarSearchField`), as Music's «Find in Artists» (Sasha, 2026-12-06).
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMetadata

#if !os(tvOS)
struct MediaItemCastAndCrewPage: View {
  let payload: CastAndCrew
  let linkProvider: NavigationLinkProvider

  @State private var tab: CastAndCrewTab
  @State private var query = ""
  /// The person shown beside the list (split layout).
  @State private var selectedID: CastAndCrew.Entry.ID?
  /// Everyone's sections, worked out once: the ranking is not redone on every pick.
  private let allSections: [CastAndCrew.Section]
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @Environment(ErrorHandler.self) private var errorHandler
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  init(payload: CastAndCrew, linkProvider: NavigationLinkProvider) {
    self.payload = payload
    self.linkProvider = linkProvider
    _tab = State(initialValue: payload.tab)
    let sections = payload.sections(for: .all)
    allSections = sections
    // Music's Artists opens on «All Artists»; the header that opened the page still picks
    // its first person when it named one part: crew from «Режиссёр».
    let first = payload.tab == .crew ? payload.sections(for: .crew).first?.rows.first : nil
    _selectedID = State(initialValue: first?.id ?? Self.allID)
  }

  /// The «Весь состав» row above the people, as Music's «All Artists» (Sasha, 2026-12-06).
  static let allID = "piratic.cast.all"

  /// People on the left, the chosen one on the right: the Mac, and an iPad wide enough.
  private var isSplit: Bool {
#if os(macOS)
    true
#else
    horizontalSizeClass == .regular
#endif
  }

  private var visibleTabs: [CastAndCrewTab] {
    CastAndCrewTab.allCases.filter { !$0.people(in: payload).isEmpty }
  }

  private var sections: [CastAndCrew.Section] {
    payload.sections(for: tab, matching: query)
  }

  private var rowInsets: EdgeInsets {
    EdgeInsets(top: 6, leading: MediaItemLayout.horizontalInset,
               bottom: 6, trailing: MediaItemLayout.horizontalInset)
  }

  var body: some View {
    Group {
      if isSplit {
        splitBody
      } else {
        listBody
      }
    }
#if os(iOS) || os(visionOS)
    // iOS: page-local filter. The Search tab owns its own `.searchable`; this one
    // stays on the cast sheet and does not open catalog Search.
    .searchable(text: $query, prompt: Text("MediaItem_CastAndCrewSearch"))
#elseif os(macOS)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        MacToolbarSearchField(prompt: "MediaItem_CastAndCrewSearch".localized, text: $query)
      }
    }
#endif
    .platformNavigationTitle(payload.item.displayTitle)
#if os(iOS) || os(macOS)
    .navigationSubtitle("MediaItem_CastSection".localized)
#endif
    .background(Color.Piratic.background.ignoresSafeArea())
    .onAppear {
      if !visibleTabs.contains(tab), let first = visibleTabs.first {
        tab = first
      }
    }
  }

  // MARK: - Split (Mac, iPad)

  /// The sidebar's sections, narrowed by the filter. All of them: the sections already
  /// say cast or crew, as Music's sidebar has no tabs over it.
  private var splitSections: [CastAndCrew.Section] {
    query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? allSections
      : payload.sections(for: .all, matching: query)
  }

  private var selectedEntry: CastAndCrew.Entry? {
    guard let selectedID else { return nil }
    for section in allSections {
      if let entry = section.rows.first(where: { $0.id == selectedID }) { return entry }
    }
    return nil
  }

  private var splitBody: some View {
    InnerSidebarSplit {
      peopleColumn
    } detail: {
      personPane
    }
  }

  private var peopleColumn: some View {
    List(selection: $selectedID) {
      Label("MediaItem_CastAll", systemImage: "person.2")
        .tag(Self.allID)
      ForEach(splitSections) { section in
        Section(section.titleWithCount) {
          ForEach(section.rows) { entry in
            CastAndCrewSidebarRow(entry: entry)
              .tag(entry.id)
          }
        }
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
  }

  @ViewBuilder
  private var personPane: some View {
    if selectedID == Self.allID {
      CastAndCrewAllPane(sections: splitSections,
                         title: payload.item.displayTitle,
                         onPick: { selectedID = $0 })
    } else if let entry = selectedEntry {
      PersonItemsView.make(person: entry.person,
                           linkProvider: linkProvider,
                           context: appContext,
                           authState: authState,
                           errorHandler: errorHandler,
                           presentation: .pane)
        // A new person is a new page: their own listing, metadata and scroll.
        .id(entry.id)
    } else {
      Color.clear
    }
  }

  // MARK: - List (iPhone)

  private var listBody: some View {
    List {
      if visibleTabs.count > 1 {
        Section {
          Picker(selection: $tab) {
            ForEach(visibleTabs) { tab in
              Text(tab.title(count: tab.people(in: payload).count)).tag(tab)
            }
          } label: {
            EmptyView()
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .listRowInsets(EdgeInsets(top: 8, leading: MediaItemLayout.horizontalInset,
                                    bottom: 8, trailing: MediaItemLayout.horizontalInset))
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
        }
      }

#if os(macOS)
      Section {
        macFilterField
          .listRowInsets(EdgeInsets(top: 4, leading: MediaItemLayout.horizontalInset,
                                    bottom: 4, trailing: MediaItemLayout.horizontalInset))
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
      }
#endif

      ForEach(sections) { section in
        Section {
          ForEach(section.rows) { entry in
            NavigationLink(value: linkProvider.person(for: entry.person)) {
              CastAndCrewRow(entry: entry)
            }
            .listRowInsets(rowInsets)
          }
        } header: {
          Text(section.titleWithCount)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MediaItemLayout.horizontalInset)
            .textCase(nil)
        }
      }
    }
    .listStyle(.plain)
#if os(iOS) || os(visionOS)
    .listSectionSpacing(12)
#endif
  }

#if os(macOS)
  /// Explicit field — never `.searchable` on macOS (sidebar Search steals it).
  private var macFilterField: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
      TextField("MediaItem_CastAndCrewSearch".localized, text: $query)
        .textFieldStyle(.plain)
        .labelsHidden()
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
#endif
}

/// «Весь состав»: everyone at once, a face, the name and the part, under the list's own
/// sections — what Music's «All Artists» is to its artists. A face opens that person in
/// the pane, as picking them in the list does.
private struct CastAndCrewAllPane: View {
  let sections: [CastAndCrew.Section]
  let title: String
  let onPick: (CastAndCrew.Entry.ID) -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var containerWidth: CGFloat = 0
  /// A face's column grows with the type, as the faces do.
  @ScaledMetric(relativeTo: .body) private var minimumColumn: CGFloat = 132

  private var inset: CGFloat {
    ShelfMetrics.posters(width: containerWidth, typeSize: dynamicTypeSize).gridInset(in: containerWidth)
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
        ForEach(sections) { section in
          VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: section.title, count: "\(section.rows.count)")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumColumn), spacing: 16, alignment: .top)],
                      alignment: .leading, spacing: 20) {
              ForEach(section.rows) { entry in
                Button { onPick(entry.id) } label: {
                  VStack(spacing: 6) {
                    CastAvatarView(name: entry.person.name, photoURL: entry.person.photoURL, style: .circle)
                    Text(entry.person.name)
                      .font(.callout.weight(.semibold))
                      .foregroundStyle(Color.Piratic.text)
                      .lineLimit(2)
                      .multilineTextAlignment(.center)
                    if let role = entry.roleLine {
                      Text(role)
                        .font(.footnote)
                        .foregroundStyle(Color.Piratic.subtitle)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    }
                  }
                  .frame(maxWidth: .infinity)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
      }
      .padding(.horizontal, inset)
      .padding(.vertical, MediaItemLayout.sectionSpacing / 2)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
  }
}

/// A person in the split layout's sidebar: a small round face, the name, the part.
private struct CastAndCrewSidebarRow: View {
  let entry: CastAndCrew.Entry
  /// The face grows with the type, as a sidebar row does.
  @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 32

  var body: some View {
    HStack(spacing: 10) {
      CastAvatarView(name: entry.person.name, photoURL: entry.person.photoURL,
                     style: .circle, diameter: diameter)
      VStack(alignment: .leading, spacing: 1) {
        Text(entry.person.name)
          .lineLimit(1)
        if let role = entry.roleLine, !role.isEmpty {
          Text(role)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.vertical, 2)
  }
}

private struct CastAndCrewRow: View {
  let entry: CastAndCrew.Entry

  var body: some View {
    HStack(spacing: 14) {
      CastAvatarView(name: entry.person.name, photoURL: entry.person.photoURL,
                     style: .circle, diameter: 56)

      VStack(alignment: .leading, spacing: 2) {
        Text(entry.person.name)
          .font(.body.weight(.semibold))
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(1)

        if let role = entry.roleLine, !role.isEmpty {
          Text(role)
            .font(.subheadline)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(2)
        }

        if let episodes = entry.episodeLine {
          Text(episodes)
            .font(.subheadline)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 4)
  }
}

#Preview {
  NavigationStack {
    MediaItemCastAndCrewPage(
      payload: CastAndCrew(item: MediaItem.mock(),
                           cast: [
                             CastMember(name: "Jason Sudeikis", character: "Ted Lasso",
                                        episodeCount: 34, order: 0),
                             CastMember(name: "Hannah Waddingham", character: "Rebecca Welton",
                                        episodeCount: 34, order: 1),
                             CastMember(name: "Extra Player", character: "Bar Patron",
                                        episodeCount: 2, order: 40)
                           ],
                           crew: [
                             CastMember(name: "Bill Lawrence", character: "Creator",
                                        department: "Writing"),
                             CastMember(name: "Han Yan", character: "Director",
                                        department: "Directing"),
                             CastMember(name: "Han Yan", character: "Writer",
                                        department: "Writing")
                           ]),
      linkProvider: AppRoutesLinkProvider()
    )
  }
}
#endif
