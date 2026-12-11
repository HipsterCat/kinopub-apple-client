//
//  SectionsSettingsView.swift
//  Piratic
//

import SwiftUI
import KinoPubBackend

#if !os(tvOS)

/// Toggle and reorder screen for `SectionVisibilityStore`. Persists immediately and updates
/// `TabsNavigationView` and `HomeCatalog` live.
struct SectionsSettingsView: View {
  var body: some View {
    Form {
      SectionsSettingsSections(showsTabs: true)
    }
    .formStyle(.grouped)
    .platformNavigationTitle(SettingsCategory.sidebarTitleKey)
  }
}

/// The sections of Settings › Sidebar (Mac, iPad) / Tabs (iPhone) under the places: the
/// tabs' order where there is no sidebar, Home's filters, Continue Watching, and the
/// Home, Movies and Series sections.
struct SectionsSettingsSections: View {
  /// iPhone and visionOS: the tab bar's order. Where there is a sidebar its ticks are the
  /// places above, so the tabs' list would say the same twice.
  var showsTabs = true
  @ObservedObject private var store = SectionVisibilityStore.shared
  @AppStorage(ContinueWatchingPreferences.weeksKey)
  private var continueWatchingWeeks = ContinueWatchingOrder.Rules.defaultWeeks
  @AppStorage(ContinueWatchingPreferences.includesBookmarksKey)
  private var continueWatchingBookmarks = true
  @AppStorage(FeatureFlag.homeBanner.defaultsKey)
  private var homeBanner = true
#if os(iOS) || os(visionOS)
  @AppStorage(PhoneSection.remembersKey)
  private var phoneSectionRemembers = false
#endif

  var body: some View {
    Group {
      if showsTabs {
      Section {
        ForEach(Array(store.orderedBrowseTabs.enumerated()), id: \.element.id) { idx, spec in
          HStack {
            Toggle(spec.titleKey, isOn: tabBinding(for: spec))
              .disabled(!spec.canHide)
            Button {
                store.moveTabUp(id: spec.id)
              } label: {
                Image(systemName: "arrow.up")
              }
              .buttonStyle(.borderless)
              // Kept, invisible, on the first row so every switch lines up.
              .opacity(idx > 0 ? 1 : 0)
              .disabled(!(idx > 0))
            Button {
                store.moveTabDown(id: spec.id)
              } label: {
                Image(systemName: "arrow.down")
              }
              .buttonStyle(.borderless)
              .opacity(idx < store.orderedBrowseTabs.count - 1 ? 1 : 0)
              .disabled(!(idx < store.orderedBrowseTabs.count - 1))
          }
        }
        .onMove { indices, newOffset in
          store.moveTabs(fromOffsets: indices, toOffset: newOffset)
        }
      } header: {
        Text("Settings_Tabs")
      } footer: {
        Text("Settings_Sections_TabsFooter")
      }
      }

      Section("Settings_Sections_HomeFilters") {
        Toggle("Settings_Sections_NoConcerts", isOn: $store.excludeConcertsOnHome)
        Toggle("Settings_Sections_HomeBanner", isOn: $homeBanner)
      }

#if os(iOS) || os(visionOS)
      if UIDevice.current.userInterfaceIdiom == .phone, FeatureFlags.phoneSectionMenuEnabled {
        Section {
          Toggle("Settings_Sections_RememberSection", isOn: $phoneSectionRemembers)
        } footer: {
          Text("Settings_Sections_RememberSectionFooter")
        }
      }
#endif

      Section {
        Picker("Settings_Sections_CWWeeks", selection: $continueWatchingWeeks) {
          ForEach(ContinueWatchingOrder.Rules.weekOptions, id: \.self) { weeks in
            Text(verbatim: "\(weeks)").tag(weeks)
          }
        }
        Toggle("Settings_Sections_CWBookmarks", isOn: $continueWatchingBookmarks)
      } header: {
        Text("Settings_Sections_CWHeader")
      } footer: {
        Text("Settings_Sections_CWFooter")
      }
      .onChange(of: continueWatchingWeeks) { _, weeks in ContinueWatchingPreferences.setWeeks(weeks) }
      .onChange(of: continueWatchingBookmarks) { _, isOn in ContinueWatchingPreferences.setIncludesBookmarks(isOn) }

      Section {
        ForEach(Array(store.orderedHomeSections.enumerated()), id: \.element.id) { idx, section in
          HStack {
            Toggle(isOn: homeSectionBinding(for: section)) {
              Text(section.title)
            }
            Button {
                store.moveHomeSectionUp(id: section.id)
              } label: {
                Image(systemName: "arrow.up")
              }
              .buttonStyle(.borderless)
              // Kept, invisible, on the first row so every switch lines up.
              .opacity(idx > 0 ? 1 : 0)
              .disabled(!(idx > 0))
            Button {
                store.moveHomeSectionDown(id: section.id)
              } label: {
                Image(systemName: "arrow.down")
              }
              .buttonStyle(.borderless)
              .opacity(idx < store.orderedHomeSections.count - 1 ? 1 : 0)
              .disabled(!(idx < store.orderedHomeSections.count - 1))
          }
        }
        .onMove { indices, newOffset in
          store.moveHomeSections(fromOffsets: indices, toOffset: newOffset)
        }
      } header: {
        Text("Settings_Sections_Home")
      }

      Section {
        ForEach(Array(store.orderedMovieSections.enumerated()), id: \.element.id) { idx, section in
          HStack {
            Toggle(isOn: movieSectionBinding(for: section)) {
              Text(section.title)
            }
            Button {
                store.moveMovieSectionUp(id: section.id)
              } label: {
                Image(systemName: "arrow.up")
              }
              .buttonStyle(.borderless)
              // Kept, invisible, on the first row so every switch lines up.
              .opacity(idx > 0 ? 1 : 0)
              .disabled(!(idx > 0))
            Button {
                store.moveMovieSectionDown(id: section.id)
              } label: {
                Image(systemName: "arrow.down")
              }
              .buttonStyle(.borderless)
              .opacity(idx < store.orderedMovieSections.count - 1 ? 1 : 0)
              .disabled(!(idx < store.orderedMovieSections.count - 1))
          }
        }
        .onMove { indices, newOffset in
          store.moveMovieSections(fromOffsets: indices, toOffset: newOffset)
        }
      } header: {
        Text("Settings_Sections_Movies")
      }

      Section {
        ForEach(Array(store.orderedSeriesSections.enumerated()), id: \.element.id) { idx, section in
          HStack {
            Toggle(isOn: seriesSectionBinding(for: section)) {
              Text(section.title)
            }
            Button {
                store.moveSeriesSectionUp(id: section.id)
              } label: {
                Image(systemName: "arrow.up")
              }
              .buttonStyle(.borderless)
              // Kept, invisible, on the first row so every switch lines up.
              .opacity(idx > 0 ? 1 : 0)
              .disabled(!(idx > 0))
            Button {
                store.moveSeriesSectionDown(id: section.id)
              } label: {
                Image(systemName: "arrow.down")
              }
              .buttonStyle(.borderless)
              .opacity(idx < store.orderedSeriesSections.count - 1 ? 1 : 0)
              .disabled(!(idx < store.orderedSeriesSections.count - 1))
          }
        }
        .onMove { indices, newOffset in
          store.moveSeriesSections(fromOffsets: indices, toOffset: newOffset)
        }
      } header: {
        Text("Settings_Sections_Series")
      } footer: {
#if os(macOS)
        // System Settings: the pane's button under its last group, not a row of its own.
        SettingsGroupFooter {
          EmptyView()
        } buttons: {
          Button("Settings_Sections_Reset", role: .destructive) {
            store.resetToDefaults()
          }
        }
#endif
      }

#if !os(macOS)
      Section {
        Button("Settings_Sections_Reset", role: .destructive) {
          store.resetToDefaults()
        }
      }
#endif
    }
  }

  private func tabBinding(for spec: BrowseTabSpec) -> Binding<Bool> {
    Binding(
      get: { store.isTabVisible(spec.tab) },
      set: { store.setTabVisible($0, id: spec.id) }
    )
  }

  private func homeSectionBinding(for section: HomeSectionMeta) -> Binding<Bool> {
    Binding(
      get: { store.isHomeSectionVisible(section.id) },
      set: { store.setHomeSectionVisible($0, id: section.id) }
    )
  }

  private func movieSectionBinding(for section: HomeSectionMeta) -> Binding<Bool> {
    Binding(
      get: { store.isMovieSectionVisible(section.id) },
      set: { store.setMovieSectionVisible($0, id: section.id) }
    )
  }

  private func seriesSectionBinding(for section: HomeSectionMeta) -> Binding<Bool> {
    Binding(
      get: { store.isSeriesSectionVisible(section.id) },
      set: { store.setSeriesSectionVisible($0, id: section.id) }
    )
  }
}

#Preview {
  NavigationStack {
    SectionsSettingsView()
  }
}

#endif
