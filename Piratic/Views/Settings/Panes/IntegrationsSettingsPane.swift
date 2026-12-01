//
//  IntegrationsSettingsPane.swift
//  Piratic
//
//  Settings › Integrations on macOS, iOS and iPadOS, laid out like macOS Internet
//  Accounts: one row per source with its icon and state, each opening a page to add
//  one's own key, switch it off or read about the source. The catalog is `Integration`;
//  tvOS draws the same one through TVSettingKit (`TVSettingsCatalog.dataSourcesSections`).
//
//  Rows carry no subtitle: in Internet Accounts the subtitle lists what is switched on
//  inside an account, and nothing here can be switched per item yet (Sasha, 2026-11-09).
//

import SwiftUI

#if !os(tvOS)
struct IntegrationsSettingsPane: View {
  // The rows' states are read from these; observing them redraws the list when a page
  // adds a key or switches it off.
  @AppStorage(IntegrationKeyProvider.kinopoisk.validatedDefaultsKey) private var kinopoiskValidated = false
  @AppStorage(IntegrationKeyProvider.kinopoisk.enabledDefaultsKey) private var kinopoiskEnabled = true
  @AppStorage(IntegrationKeyProvider.tmdb.validatedDefaultsKey) private var tmdbValidated = false
  @AppStorage(IntegrationKeyProvider.tmdb.enabledDefaultsKey) private var tmdbEnabled = true
  @AppStorage(IntegrationKeyProvider.omdb.validatedDefaultsKey) private var omdbValidated = false
  @AppStorage(IntegrationKeyProvider.omdb.enabledDefaultsKey) private var omdbEnabled = true
  @AppStorage(IntegrationKeyProvider.openSubtitles.validatedDefaultsKey) private var openSubtitlesValidated = false
  @AppStorage(IntegrationKeyProvider.openSubtitles.enabledDefaultsKey) private var openSubtitlesEnabled = true
  @AppStorage(IntegrationKeyProvider.subDL.validatedDefaultsKey) private var subDLValidated = false
  @AppStorage(IntegrationKeyProvider.subDL.enabledDefaultsKey) private var subDLEnabled = true
  @AppStorage(IntegrationKeyProvider.subSource.validatedDefaultsKey) private var subSourceValidated = false
  @AppStorage(IntegrationKeyProvider.subSource.enabledDefaultsKey) private var subSourceEnabled = true
  @AppStorage(TraktAccount.usernameDefaultsKey) private var traktUsername: String?
  @AppStorage(PlexAccount.usernameDefaultsKey) private var plexUsername: String?
  @AppStorage(SimklAccount.usernameDefaultsKey) private var simklUsername: String?
  @AppStorage(ShikimoriAccount.usernameDefaultsKey) private var shikimoriUsername: String?
  @AppStorage(TraktMetadataAccess.enabledDefaultsKey) private var traktData = true
  @AppStorage(DoubanMetadataAccess.enabledDefaultsKey) private var doubanData = true
  @AppStorage(WikidataMetadataAccess.enabledDefaultsKey) private var wikidataData = true
  @AppStorage(MyShowsMetadataAccess.enabledDefaultsKey) private var myShowsData = true
  @AppStorage(MustMetadataAccess.enabledDefaultsKey) private var mustData = true
  @AppStorage(YandexMetadataAccess.enabledDefaultsKey) private var yandexData = true
  @AppStorage(Soap4meMetadataAccess.enabledDefaultsKey) private var soap4meData = true
  @AppStorage(IviMetadataAccess.enabledDefaultsKey) private var iviData = true
  @AppStorage(OkkoMetadataAccess.enabledDefaultsKey) private var okkoData = true
  @AppStorage(TVmazeMetadataAccess.enabledDefaultsKey) private var tvmazeData = true
  @AppStorage(MyAnimeListMetadataAccess.enabledDefaultsKey) private var myAnimeListData = true
  @AppStorage(SkipTimesMetadataAccess.skipDBDefaultsKey) private var skipDBData = true
  @AppStorage(SkipTimesMetadataAccess.theIntroDBDefaultsKey) private var theIntroDBData = true
  @AppStorage(SkipTimesMetadataAccess.introDBAppDefaultsKey) private var introDBData = true
  @AppStorage(SkipTimesMetadataAccess.aniSkipDefaultsKey) private var aniSkipData = true
  @AppStorage(SkipTimesMetadataAccess.animeSkipDefaultsKey) private var animeSkipData = true
  @AppStorage(SkipTimesMetadataAccess.aniLibriaDefaultsKey) private var aniLibriaData = true

  var body: some View {
    let _ = (kinopoiskValidated, kinopoiskEnabled, tmdbValidated, tmdbEnabled, omdbValidated, omdbEnabled,
             openSubtitlesValidated, openSubtitlesEnabled, subDLValidated, subDLEnabled, subSourceValidated, subSourceEnabled,
             traktUsername, plexUsername, simklUsername, shikimoriUsername, traktData, doubanData, wikidataData, myShowsData, mustData, yandexData, soap4meData, iviData, okkoData, tvmazeData, myAnimeListData,
         skipDBData, theIntroDBData, introDBData, aniSkipData, animeSkipData, aniLibriaData)
    Form {
      Section {
        ForEach(Integration.available) { integration in
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            IntegrationRowLabel(integration: integration, status: integration.status)
          }
        }
      } header: {
        Text("Available")
      }

      Section {
        ForEach(Integration.additional) { integration in
          // A source that cannot be connected yet: the row is there, disabled.
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            IntegrationRowLabel(integration: integration, status: integration.status)
          }
          .disabled(!integration.isSupported)
        }
      } header: {
        Text("Integrations_Section_Additional")
      }
    }
    .formStyle(.grouped)
  }
}

/// Icon and name; the state on the trailing edge for sources that work. The icon is the
/// Settings sidebar's size, as System Settings' own lists are (Sasha, 2026-11-09).
private struct IntegrationRowLabel: View {
  let integration: Integration
  /// Read by the list, which observes the stored flags: `Integration.status` reads storage
  /// directly, so a row handed only the (unchanged) integration would keep its old status.
  let status: Integration.Status

  var body: some View {
    HStack(spacing: 10) {
      IntegrationIconView(integration: integration)
      Text(verbatim: integration.name)
      Spacer(minLength: 8)
      if status.isShownInList {
        Text(verbatim: status.title)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// One source's page: who it is, the viewer's own key and its switch.
struct IntegrationDetailView: View {
  let integration: Integration

  @StateObject private var keyModel: IntegrationKeySettingsModel
  @AppStorage private var keyValidated: Bool
  /// Kinopoisk: use the key. TMDB: ask TMDB directly with it (the proxy switch's inverse).
  @AppStorage private var keyEnabled: Bool
  @Environment(\.openURL) private var openURL

  @State private var isEnteringKey = false
  @State private var keyDraft = ""
  /// OpenSubtitles' account, optional beside its key.
  @State private var usernameDraft = ""
  @State private var passwordDraft = ""
  /// Set when Verify failed: the alert comes back saying why.
  @State private var keyFailure: String?
  @State private var isShowingHelp = false
  @State private var isConfirmingDisconnect = false
  @State private var isSigningIn = false
  @AppStorage(TraktAccount.usernameDefaultsKey) private var traktUsername: String?
  @AppStorage(PlexAccount.usernameDefaultsKey) private var plexUsername: String?
  @AppStorage(SimklAccount.usernameDefaultsKey) private var simklUsername: String?
  @AppStorage(ShikimoriAccount.usernameDefaultsKey) private var shikimoriUsername: String?
  /// Trakt's ratings and reviews on the title page; no sign-in needed.
  @AppStorage(TraktMetadataAccess.enabledDefaultsKey) private var traktData = true
  /// Douban's scores on the title page; nothing to connect.
  @AppStorage(DoubanMetadataAccess.enabledDefaultsKey) private var doubanData = true
  @AppStorage(WikidataMetadataAccess.enabledDefaultsKey) private var wikidataData = true
  @AppStorage(MyShowsMetadataAccess.enabledDefaultsKey) private var myShowsData = true
  @AppStorage(MustMetadataAccess.enabledDefaultsKey) private var mustData = true
  @AppStorage(YandexMetadataAccess.enabledDefaultsKey) private var yandexData = true
  @AppStorage(Soap4meMetadataAccess.enabledDefaultsKey) private var soap4meData = true
  @AppStorage(IviMetadataAccess.enabledDefaultsKey) private var iviData = true
  @AppStorage(OkkoMetadataAccess.enabledDefaultsKey) private var okkoData = true
  @AppStorage(TVmazeMetadataAccess.enabledDefaultsKey) private var tvmazeData = true
  @AppStorage(MyAnimeListMetadataAccess.enabledDefaultsKey) private var myAnimeListData = true
  @AppStorage(SkipTimesMetadataAccess.skipDBDefaultsKey) private var skipDBData = true
  @AppStorage(SkipTimesMetadataAccess.theIntroDBDefaultsKey) private var theIntroDBData = true
  @AppStorage(SkipTimesMetadataAccess.introDBAppDefaultsKey) private var introDBData = true
  @AppStorage(SkipTimesMetadataAccess.aniSkipDefaultsKey) private var aniSkipData = true
  @AppStorage(SkipTimesMetadataAccess.animeSkipDefaultsKey) private var animeSkipData = true
  @AppStorage(SkipTimesMetadataAccess.aniLibriaDefaultsKey) private var aniLibriaData = true
  @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 64

  init(integration: Integration) {
    self.integration = integration
    let provider = integration.keyProvider ?? .kinopoisk
    _keyModel = StateObject(wrappedValue: IntegrationKeySettingsModel(keyProvider: provider, integration: integration))
    _keyValidated = AppStorage(wrappedValue: false, provider.validatedDefaultsKey)
    _keyEnabled = AppStorage(wrappedValue: true, provider.enabledDefaultsKey)
  }

  private var hasKey: Bool { integration.keyProvider != nil && keyValidated }
  private var isAccount: Bool { integration.connection == .account }
  /// A key added, or an account signed in to.
  private var isConnected: Bool {
    guard isAccount else { return hasKey }
    switch integration {
    case .plex: return plexUsername != nil
    case .simkl: return simklUsername != nil
    case .shikimori: return shikimoriUsername != nil
    default: return traktUsername != nil
    }
  }

  private var status: Integration.Status {
    _ = (keyValidated, keyEnabled, traktUsername, plexUsername, simklUsername, shikimoriUsername, traktData, doubanData, wikidataData, myShowsData, mustData, yandexData, soap4meData, iviData, okkoData,
         tvmazeData, myAnimeListData, skipDBData, theIntroDBData, introDBData, aniSkipData, animeSkipData, aniLibriaData)
    return integration.status
  }

  var body: some View {
    Form {
      // The header card of a System Settings pane: the mark large and centred, the name,
      // what the source is, Learn More (Sasha, 2026-11-09). No mark, no picture.
      Section {
        header
        ForEach(integration.notes, id: \.self) { note in
          Text(verbatim: note.text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      // What the source brings, a small mark or symbol each; the connect buttons under it.
      Section {
        ForEach(integration.provides, id: \.self) { item in
          Label {
            Text(LocalizedStringKey(item.titleKey))
          } icon: {
            IntegrationProvidedIcon(item: item)
          }
        }
      } header: {
        if !integration.provides.isEmpty {
          Text("Integration_Provides")
        }
      } footer: {
        if integration != .tmdb, !integration.hasDataSwitch, !hasKey || isAccount {
          actions
        }
      }

      if integration.hasDataSwitch {
        Section {
          Toggle(LocalizedStringKey(integration.dataToggleTitle),
                 isOn: dataSwitch)
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(integration.dataToggleFooter))
            actions
          }
        }
      } else if integration == .tmdb {
        Section {
          Toggle("TMDB Proxy", isOn: proxyBinding)
            .disabled(!hasKey)
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text(hasKey ? "Integration_TMDB_ProxyFooter" : "Integration_TMDB_ProxyFooter_NoKey")
            actions
          }
        }
      } else if hasKey, !isAccount {
        Section {
          Toggle("Integration_Status_APIKey", isOn: $keyEnabled)
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text("Integration_KeyToggle_Footer")
            actions
          }
        }
      }
    }
    .formStyle(.grouped)
    .alert(String(format: "Connect %@".localized, integration.name), isPresented: $isEnteringKey) {
      SecureField("API key", text: $keyDraft)
#if os(iOS)
        .textContentType(.password)
#endif
      if integration == .openSubtitles {
        TextField("Integration_OpenSubtitles_Username", text: $usernameDraft)
#if os(iOS)
          .textContentType(.username)
          .textInputAutocapitalization(.never)
#endif
          .autocorrectionDisabled()
        SecureField("Integration_OpenSubtitles_Password", text: $passwordDraft)
#if os(iOS)
          .textContentType(.password)
#endif
      }
      Button("Cancel", role: .cancel) {
        keyFailure = nil
      }
      Button("Verify", role: .confirm) {
        Task { await verify() }
      }
      .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    } message: {
      Text(verbatim: keyFailure ?? keyPrompt)
    }
    .confirmationDialog(
      String(format: (isAccount ? "Sign out of %@?" : "Disconnect %@?").localized, integration.name),
      isPresented: $isConfirmingDisconnect
    ) {
      if isAccount {
        Button("Sign Out", role: .destructive) {
          integration.account?.signOut()
        }
      } else {
        Button("Disconnect", role: .destructive) {
          keyModel.disconnect()
        }
      }
    } message: {
      Text(isAccount ? "Integration_SignOut_Message" : "Integration_Disconnect_Message")
    }
    .sheet(isPresented: $isSigningIn) {
      AccountSignInView(integration: integration)
    }
  }

  /// The page's own data switch: Trakt's, Douban's, Wikidata's, MyShows', or MAL's.
  private var dataSwitch: Binding<Bool> {
    switch integration {
    case .douban: $doubanData
    case .wikidata: $wikidataData
    case .myShows: $myShowsData
    case .must: $mustData
    case .yandex: $yandexData
    case .soap4me: $soap4meData
    case .ivi: $iviData
    case .okko: $okkoData
    case .tvmaze: $tvmazeData
    case .myAnimeList: $myAnimeListData
    case .skipDB: $skipDBData
    case .theIntroDB: $theIntroDBData
    case .introDB: $introDBData
    case .aniSkip: $aniSkipData
    case .animeSkip: $animeSkipData
    case .aniLibria: $aniLibriaData
    default: $traktData
    }
  }

  /// The TMDB proxy switch: on is the default path; off asks TMDB with the viewer's key.
  private var proxyBinding: Binding<Bool> {
    Binding(
      get: { !hasKey || !keyEnabled },
      set: { keyEnabled = !$0 }
    )
  }

  // MARK: Header

  private var header: some View {
    // Metrics of System Settings' own pane headers: 64 pt icon, spacing 5, bold title,
    // callout description with 2.5 line spacing, 8 above and 10 below.
    VStack(spacing: 5) {
      if integration.markImage != nil {
        IntegrationIconView(integration: integration, size: iconSize)
      }
      Text(verbatim: integration.name)
        .font(.title.weight(.bold))
      Text(verbatim: integration.about)
        .font(.callout)
        .lineSpacing(2.5)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 6) {
        // Secondary only on the status text: set on the whole row it also greyed the
        // «Learn More…» link, which keeps the system link/tint colour.
        Group {
          if keyModel.validationState == .checking {
            ProgressView()
              .controlSize(.small)
            Text("Checking…")
          } else {
            Text(verbatim: statusLine)
          }
          Text(verbatim: "·")
        }
        .foregroundStyle(.secondary)
        Button("Learn More…") { openURL(integration.website) }
#if os(macOS)
          .buttonStyle(.link)
#else
          .buttonStyle(.borderless)
#endif
#if os(iOS)
          // The app tint is monochrome on iOS (.tint(.primary), 2026-10-30); a link
          // still reads as a link, so this one takes the system link colour.
          .tint(Color(uiColor: .link))
#endif
          .help(integration.website.absoluteString)
      }
      .font(.callout)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.top, 8)
    .padding(.bottom, 10)
  }

  private var statusLine: String {
    if status == .apiKey, keyModel.validationState == .validButQuotaExceeded {
      return "Integration_Status_APIKey_Quota".localized
    }
    return status.title
  }

  // MARK: Actions

  /// Under the last group, as Internet Accounts puts Delete Account… and its "?".
  private var actions: some View {
    HStack {
      if integration.connection == .builtIn {
        // Nothing to connect: the switch above is the whole page.
      } else if isAccount {
        if isConnected {
          Button("Sign Out…") { isConfirmingDisconnect = true }
        } else {
          Button("Sign In…") { isSigningIn = true }
            .disabled(!integration.isSupported)
        }
      } else if hasKey {
        Button("Change Key…") { beginKeyEntry() }
        Button("Disconnect…") { isConfirmingDisconnect = true }
      } else {
        Button("Add Key…") { beginKeyEntry() }
          .disabled(!integration.isSupported || keyModel.validationState == .checking)
      }
      Spacer()
      helpButton
    }
    .padding(.top, 8)
  }

  @ViewBuilder
  private var helpButton: some View {
#if os(macOS)
    HelpLink { isShowingHelp = true }
      .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) { help }
#else
    Button {
      isShowingHelp = true
    } label: {
      Image(systemName: "questionmark")
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.circle)
    .accessibilityLabel("Help")
    .popover(isPresented: $isShowingHelp) {
      help.presentationCompactAdaptation(.popover)
    }
#endif
  }

  private var help: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: integration.name)
        .font(.headline)
      Text(verbatim: integration.connectHelp)
        .fixedSize(horizontal: false, vertical: true)
      if let keyURL = integration.keyURL {
        Link(String(format: "Get a key at %@".localized, keyURL.host() ?? integration.host),
             destination: keyURL)
      }
      Link(integration.host, destination: integration.website)
    }
    .padding()
    .frame(idealWidth: 340, maxWidth: 380, alignment: .leading)
  }

  private var keyPrompt: String {
    switch integration {
    case .kinopoisk: "Integration_Kinopoisk_KeyPrompt".localized
    case .tmdb: "Integration_TMDB_KeyPrompt".localized
    case .omdb: "Integration_OMDb_KeyPrompt".localized
    case .openSubtitles: "Integration_OpenSubtitles_KeyPrompt".localized
    case .subDL, .subSource: "Integration_SubtitleService_KeyPrompt".localized
    default: integration.connectHelp
    }
  }

  private func beginKeyEntry() {
    keyFailure = nil
    keyDraft = ""
    usernameDraft = integration == .openSubtitles ? keyModel.storedUsername : ""
    passwordDraft = ""
    isEnteringKey = true
  }

  private func verify() async {
    guard integration.keyProvider != nil else { return }
    await keyModel.check(key: keyDraft, username: usernameDraft, password: passwordDraft)
    if let failure = keyModel.failureText {
      // Back to the alert, the key still in the field, with why it failed.
      keyFailure = failure
      isEnteringKey = true
    } else {
      keyFailure = nil
      keyDraft = ""
      passwordDraft = ""
    }
  }
}
#endif
