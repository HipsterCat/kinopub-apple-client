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
#if os(iOS)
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
#if os(iOS)
      .pickerStyle(.navigationLink)
#endif
    } footer: {
      Text("Settings_WhereToWatch_CountryFooter")
    }
    .disabled(!enabled)

    Section {
      if let providers {
        Button(LocalizedStringKey(allTicked(providers) ? "Settings_WhereToWatch_DeselectAll" : "Settings_WhereToWatch_SelectAll")) {
          setHidden(allTicked(providers) ? Set(providers.map(\.id)) : [])
        }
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
      Text("Settings_WhereToWatch_ServicesFooter")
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
