//
//  DetailsEnrichmentItemView.swift
//  Piratic
//
//  One Details › Items row: enable + optional jump to its Integration.
//

import SwiftUI
import PiraticMetadata

#if !os(tvOS)
struct DetailsEnrichmentItemView: View {
  let item: DetailsEnrichmentItem
  @AppStorage private var isEnabled: Bool
  @AppStorage(DetailsEnrichmentPreferences.metadataFetchingKey)
  private var metadataFetching = true

  init(item: DetailsEnrichmentItem) {
    self.item = item
    _isEnabled = AppStorage(wrappedValue: true, item.enabledKey)
  }

  var body: some View {
    Form {
      Section {
        Toggle("Enabled", isOn: $isEnabled)
          .disabled(!metadataFetching)
      } footer: {
        Text(LocalizedStringKey(item.footerKey))
      }

      if item == .whereToWatch {
        WhereToWatchSettingsSections(enabled: isEnabled && metadataFetching)
      }

      if item == .sensitiveContent {
        SensitiveTopicsSettingsSections(enabled: isEnabled && metadataFetching)
      }

      if let integration = item.relatedIntegration {
        Section {
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            HStack(spacing: 10) {
              IntegrationIconView(integration: integration)
                .frame(width: SettingsLeadingIcon.width, alignment: .center)
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: integration.name)
                Text("Keys, proxy, playback options")
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
            }
          }
        } header: {
          Text("Source")
        } footer: {
          Text("Opens Integrations for this source.")
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(LocalizedStringKey(item.titleKey))
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }
}

/// «Где смотреть» › country and services (Sasha, 2026-11-29): Russia by default, any country
/// or «Все страны»; every service ticked until the viewer unticks it.
struct WhereToWatchSettingsSections: View {
  let enabled: Bool
  @Environment(\.appContext) private var appContext
  @AppStorage(WhereToWatchPreferences.countryKey)
  private var country = WhereToWatchPreferences.defaultCountry
  @State private var hidden = WhereToWatchPreferences.hiddenProviders
  @State private var providers: [WatchProvider]?

  var body: some View {
    Section {
      Picker("Settings_WhereToWatch_Country", selection: $country) {
        ForEach(WhereToWatchPreferences.countryOptions, id: \.code) { option in
          Text(verbatim: option.name).tag(option.code)
        }
      }
#if os(iOS) || os(visionOS)
      .pickerStyle(.navigationLink)
#endif
    } footer: {
      Text("Settings_WhereToWatch_CountryFooter")
    }
    .disabled(!enabled)

    Section {
      if let providers {
#if !os(macOS)
        Button(LocalizedStringKey(allTicked(providers) ? "Settings_WhereToWatch_DeselectAll" : "Settings_WhereToWatch_SelectAll")) {
          setHidden(allTicked(providers) ? Set(providers.map(\.id)) : [])
        }
#endif
        ForEach(providers) { provider in
          Toggle(isOn: ticked(provider)) {
            HStack(spacing: 10) {
              WatchProviderLogo(provider: provider, size: 28)
              Text(verbatim: provider.name)
            }
          }
        }
      } else {
        Text("Settings_WhereToWatch_Loading")
          .foregroundStyle(.secondary)
      }
    } header: {
      Text("Settings_WhereToWatch_Services")
    } footer: {
#if os(macOS)
      // A Mac button stands under the group, trailing, never inside a row's box (Sasha 2026-12-05).
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text("Settings_WhereToWatch_ServicesFooter")
        Spacer(minLength: 0)
        if let providers {
          Button(LocalizedStringKey(allTicked(providers) ? "Settings_WhereToWatch_DeselectAll" : "Settings_WhereToWatch_SelectAll")) {
            setHidden(allTicked(providers) ? Set(providers.map(\.id)) : [])
          }
        }
      }
#else
      Text("Settings_WhereToWatch_ServicesFooter")
#endif
    }
    .disabled(!enabled)
    .task(id: country) {
      providers = nil
      guard let client = appContext.metadataService.whereToWatch else { providers = []; return }
      providers = await client.providers(country: country, near: WhereToWatchPreferences.near)
    }
  }

  private func allTicked(_ providers: [WatchProvider]) -> Bool {
    !providers.contains { hidden.contains($0.id) }
  }

  private func ticked(_ provider: WatchProvider) -> Binding<Bool> {
    Binding(
      get: { !hidden.contains(provider.id) },
      set: { on in
        var next = hidden
        if on { next.remove(provider.id) } else { next.insert(provider.id) }
        setHidden(next)
      }
    )
  }

  private func setHidden(_ next: Set<String>) {
    hidden = next
    WhereToWatchPreferences.hiddenProviders = next
  }
}

/// «Темы, которые меня волнуют»: every Does the Dog Die? topic, the ticked ones first, then
/// the rest by DTDD's group, with a filter field. Ticked topics lead the sensitive-scenes card.
struct SensitiveTopicsSettingsSections: View {
  let enabled: Bool
  @Environment(\.appContext) private var appContext
  @State private var watched = SensitiveTopicsPreferences.watched
  @State private var topics: [ContentTopic]?
  @State private var filter = ""

  private var language: String? { Bundle.main.preferredLocalizations.first }

  private func name(_ topic: ContentTopic) -> String { topic.displayName(language: language) }

  private var matching: [ContentTopic] {
    let needle = filter.trimmingCharacters(in: .whitespaces)
    let all = topics ?? []
    guard !needle.isEmpty else { return all }
    return all.filter { name($0).localizedCaseInsensitiveContains(needle) || $0.name.localizedCaseInsensitiveContains(needle) }
  }

  private struct TopicGroup: Identifiable {
    let id: String
    let topics: [ContentTopic]
  }

  private var groups: [TopicGroup] {
    let byName: (ContentTopic, ContentTopic) -> Bool = { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    return Dictionary(grouping: matching.filter { !watched.contains($0.id) }, by: { $0.group ?? "" })
      .map { TopicGroup(id: $0.key, topics: $0.value.sorted(by: byName)) }
      .sorted {
        SensitiveTopicsPreferences.groupName($0.id).localizedStandardCompare(SensitiveTopicsPreferences.groupName($1.id))
          == .orderedAscending
      }
  }

  var body: some View {
    Section {
      TextField("Settings_SensitiveTopics_Filter", text: $filter)
        .autocorrectionDisabled()
#if !os(macOS)
      if !watched.isEmpty {
        Button("Settings_SensitiveTopics_Clear", role: .destructive) { set([]) }
      }
#endif
    } header: {
      Text("Settings_SensitiveTopics_Title")
    } footer: {
#if os(macOS)
      // A Mac button stands under the group, trailing, never inside a row's box (Sasha 2026-12-05).
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text("Settings_SensitiveTopics_Explain")
        Spacer(minLength: 0)
        if !watched.isEmpty {
          Button("Settings_SensitiveTopics_Clear", role: .destructive) { set([]) }
        }
      }
#else
      Text("Settings_SensitiveTopics_Explain")
#endif
    }
    .disabled(!enabled)

    if let topics {
      let picked = matching.filter { watched.contains($0.id) }
      if !picked.isEmpty {
        Section {
          ForEach(picked) { row($0) }
        } header: {
          Text("Settings_SensitiveTopics_Picked")
        }
        .disabled(!enabled)
      }
      ForEach(groups) { group in
        Section {
          ForEach(group.topics) { row($0) }
        } header: {
          Text(verbatim: SensitiveTopicsPreferences.groupName(group.id))
        }
        .disabled(!enabled)
      }
      if topics.isEmpty {
        Text("Settings_SensitiveTopics_Unavailable")
          .foregroundStyle(.secondary)
      }
    } else {
      Text("Settings_WhereToWatch_Loading")
        .foregroundStyle(.secondary)
        .task {
          topics = await appContext.metadataService.contentTopics?.topics() ?? []
        }
    }
  }

  private func row(_ topic: ContentTopic) -> some View {
    Toggle(isOn: Binding(
      get: { watched.contains(topic.id) },
      set: { on in
        var next = watched
        if on { next.insert(topic.id) } else { next.remove(topic.id) }
        set(next)
      }
    )) {
      Text(verbatim: name(topic))
    }
  }

  private func set(_ next: Set<Int>) {
    watched = next
    SensitiveTopicsPreferences.watched = next
  }
}

/// One Details › Items NavigationLink with equal-width icon + On/Off before the chevron.
struct DetailsEnrichmentItemRow: View {
  let item: DetailsEnrichmentItem
  var masterEnabled: Bool
  @AppStorage private var isEnabled: Bool

  init(item: DetailsEnrichmentItem, masterEnabled: Bool) {
    self.item = item
    self.masterEnabled = masterEnabled
    _isEnabled = AppStorage(wrappedValue: true, item.enabledKey)
  }

  var body: some View {
    NavigationLink(value: SettingsDetailRoute.detailsItem(item)) {
      HStack(spacing: 10) {
        SettingsLeadingIcon(systemImage: item.systemImage)
        Text(LocalizedStringKey(item.titleKey))
        Spacer(minLength: 8)
        Text(isEnabled ? "On" : "Off")
          .foregroundStyle(.secondary)
      }
    }
    .disabled(!masterEnabled)
  }
}

/// Fixed-width SF Symbol so Image / Info rows share one leading column.
struct SettingsLeadingIcon: View {
  static let width: CGFloat = 22
  let systemImage: String

  var body: some View {
    Image(systemName: systemImage)
      .frame(width: Self.width, alignment: .center)
      .foregroundStyle(.secondary)
  }
}
#endif
