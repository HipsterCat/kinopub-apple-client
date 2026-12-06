//
//  TVSourceSheet.swift
//  Piratic
//
//  Adding one of the viewer's own TV sources from the TV page's «+» menu: a form sheet per
//  kind, as Settings › Accounts asks for an account — system Form, close X / Add in the
//  bar (on the Mac the Info sheet's header: glass xmark, title, glass checkmark), the
//  error under the field that caused it. Plex signs in with its PIN on the shared
//  code screen (`AccountSignInView`), Jellyfin with name + password or Quick Connect.
//

import SwiftUI
import PiraticUI

struct TVSourceSheet: View {
  let kind: TVSource.Kind
  /// Called once a source was added, after this sheet closed: «Добавить источник»
  /// closes with it, as Internet Accounts' sheet does (`AddSourceSheet`).
  var onAdded: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    SourceFormSheet(title: String(format: "TVSource_Add_Title".localized, kind.title)) {
      switch kind {
      case .playlist: PlaylistSourceForm(done: added)
      case .jellyfin: JellyfinSourceForm(done: added)
      case .plex: PlexSourceForm(done: added)
      }
    }
  }

  private func added() {
    dismiss()
    onAdded?()
  }
}

/// A source's sign-in or add form in a sheet: on the Mac the Info sheet's header (glass
/// xmark leading, title centred, the form's glass checkmark trailing), elsewhere a
/// navigation bar with the system close X and the confirm button. Shared by the TV
/// page's «+» forms and «Добавить источник» (soap4.me's sign-in).
struct SourceFormSheet<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  @Environment(\.dismiss) private var dismiss
#if os(macOS)
  @State private var confirm: TVSourceConfirm?
#endif

  var body: some View {
#if os(macOS)
    // The Info sheet's shape (Sasha 2026-12-05): the glass xmark leading, the title
    // centred, the confirm checkmark trailing, in a header bar the form scrolls under;
    // no Cancel / Add row at the bottom.
    form
      .scrollBounceBehavior(.basedOnSize)
      // A grouped Form on the Mac draws the hard edge effect: a divider line through the
      // glass xmark and checkmark. The Info sheet's ScrollView gets the soft one.
      .scrollEdgeEffectStyle(.soft, for: .top)
      .safeAreaBar(edge: .top) { macHeader }
      .onPreferenceChange(TVSourceConfirmKey.self) { confirm = $0 }
      .frame(width: 480)
      .frame(minHeight: 360)
#else
    NavigationStack {
      form
        .navigationTitle(title)
#if os(iOS) || os(visionOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .toolbar {
          // The system's glass X, not a Cancel word (Sasha 2026-12-05: «кенсел не нравится»).
          ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
          }
        }
    }
#endif
  }

  private var form: some View {
    content.formStyle(.grouped)
  }

#if os(macOS)
  private var macHeader: some View {
    HStack {
      SheetCloseButton { dismiss() }
      Spacer(minLength: 0)
      if let confirm {
        TVSourceConfirmButton(confirm: confirm)
      }
    }
    .overlay {
      Text(verbatim: title)
        .font(.headline)
        .lineLimit(1)
        .padding(.horizontal, 56)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
  }
#endif
}

/// A form's confirm step (Add, Continue, Sign In): a toolbar button on iOS, the header's
/// glass checkmark on the Mac (`SourceFormSheet.macHeader`).
struct TVSourceConfirm: Equatable {
  let title: String
  let isEnabled: Bool
  let isBusy: Bool
  let action: @MainActor () -> Void

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.title == rhs.title && lhs.isEnabled == rhs.isEnabled && lhs.isBusy == rhs.isBusy
  }
}

struct TVSourceConfirmKey: PreferenceKey {
  static let defaultValue: TVSourceConfirm? = nil
  static func reduce(value: inout TVSourceConfirm?, nextValue: () -> TVSourceConfirm?) {
    value = nextValue() ?? value
  }
}

#if os(macOS)
/// The checkmark on the same interactive glass circle as `SheetCloseButton`; a spinner
/// in its place while the step runs. Return triggers it.
private struct TVSourceConfirmButton: View {
  let confirm: TVSourceConfirm

  private var isActive: Bool { confirm.isEnabled && !confirm.isBusy }

  var body: some View {
    Button { confirm.action() } label: {
      ZStack {
        Label(confirm.title, systemImage: "checkmark")
          .labelStyle(.iconOnly)
          .font(.title3.weight(.semibold))
          .opacity(confirm.isBusy ? 0 : 1)
        if confirm.isBusy { ProgressView().controlSize(.small) }
      }
      // Prominent while it can run (a sheet's confirm action is the accent-filled
      // button); the plain glass circle of the xmark while the form isn't ready.
      .foregroundStyle(isActive ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .padding(9)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .piraticGlass(in: Circle(), tint: isActive ? .accentColor : nil, interactive: true)
    .disabled(!confirm.isEnabled || confirm.isBusy)
    .opacity(confirm.isEnabled || confirm.isBusy ? 1 : 0.4)
    .keyboardShortcut(.defaultAction)
    .help(confirm.title)
  }
}
#endif

extension View {
  /// Publishes the form's confirm step: the header checkmark on the Mac, a confirmation
  /// toolbar button elsewhere.
  @ViewBuilder
  func tvSourceConfirm(_ title: String, isEnabled: Bool, isBusy: Bool,
                       action: @escaping @MainActor () -> Void) -> some View {
#if os(macOS)
    preference(key: TVSourceConfirmKey.self,
               value: TVSourceConfirm(title: title, isEnabled: isEnabled, isBusy: isBusy, action: action))
#else
    toolbar {
      ToolbarItem(placement: .confirmationAction) {
        if isBusy {
          ProgressView().controlSize(.small)
        } else {
          Button(title, action: action).disabled(!isEnabled)
        }
      }
    }
#endif
  }
}

// MARK: - Playlist

private struct PlaylistSourceForm: View {
  let done: () -> Void
  @State private var name = ""
  @State private var playlist = ""
  @State private var guide = ""
  @State private var isChecking = false
  @State private var error: String?

  var body: some View {
    Form {
      Section {
        ForEach(PlaylistPreset.all) { preset in
          Button { pick(preset) } label: {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: preset.title)
                Text(verbatim: preset.subtitle)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer(minLength: 8)
              if URL.typedHTTP(playlist) == preset.playlist {
                Image(systemName: "checkmark").foregroundStyle(.tint)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      } header: {
        Text("TVSource_Presets_Header")
      } footer: {
        Text("TVSource_Presets_Footer")
      }
      Section {
        TextField("TVSource_PlaylistURL".localized, text: $playlist, prompt: Text(verbatim: "https://…/playlist.m3u8"))
          .urlField()
        TextField("TVSource_GuideURL".localized, text: $guide, prompt: Text("TVSource_GuideURL_Prompt"))
          .urlField()
        TextField("TVSource_Name".localized, text: $name, prompt: Text("TVSource_Name_Prompt"))
      } footer: {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(issues) { issue in
            Label(issue.text, systemImage: issue.blocks ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
              .foregroundStyle(issue.blocks ? .red : .orange)
          }
          if let error {
            Text(error).foregroundStyle(.red)
          } else {
            Text("TVSource_Playlist_Footer")
          }
        }
      }
    }
    .disabled(isChecking)
    .onChange(of: playlist) { error = nil }
    .onChange(of: guide) { error = nil }
    .tvSourceConfirm("TVSource_Add".localized, isEnabled: canAdd, isBusy: isChecking) {
      Task { await add() }
    }
  }

  /// A ready-made playlist fills the fields; the checkmark still adds it, so the address
  /// can be looked at (or the name changed) first.
  private func pick(_ preset: PlaylistPreset) {
    playlist = preset.playlist.absoluteString
    guide = preset.guide.absoluteString
    name = preset.title
    error = nil
  }

  private var playlistURL: URL? { URL.typedHTTP(playlist) }
  private var guideText: String { guide.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var guideURL: URL? { URL.typedHTTP(guide) }

  /// Playlist set and a real address; the guide either empty or a real address.
  private var canAdd: Bool { playlistURL != nil && (guideText.isEmpty || guideURL != nil) }

  /// Shown as soon as something is typed: a wrong address blocks the checkmark, an
  /// address that doesn't look like M3U / XMLTV only warns (the playlist is read before
  /// saving anyway).
  private var issues: [FieldIssue] {
    var list: [FieldIssue] = []
    if !playlist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if let url = playlistURL {
        if !url.looksLikeM3U { list.append(FieldIssue(text: "TVSource_Playlist_NotM3U".localized, blocks: false)) }
      } else {
        list.append(FieldIssue(text: "TVSource_Playlist_BadURL".localized, blocks: true))
      }
    }
    if !guideText.isEmpty {
      if let url = guideURL {
        if !url.looksLikeXMLTV { list.append(FieldIssue(text: "TVSource_Guide_NotXMLTV".localized, blocks: false)) }
      } else {
        list.append(FieldIssue(text: "TVSource_Guide_BadURL".localized, blocks: true))
      }
    }
    return list
  }

  /// Reads the playlist once before saving it, so a wrong address says so here.
  private func add() async {
    guard let url = URL.typedHTTP(playlist) else { return }
    isChecking = true
    defer { isChecking = false }
    do {
      var request = URLRequest(url: url)
      request.timeoutInterval = 30
      let (data, response) = try await URLSession.shared.data(for: request)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw JellyfinClient.ClientError.http(http.statusCode)
      }
      let parsed = try M3UPlaylist.decode(data)
      guard !parsed.entries.isEmpty else { throw M3UPlaylist.ParseError.notAPlaylist }
      let title = name.trimmingCharacters(in: .whitespaces)
      TVSourceStore.shared.add(TVSource(kind: .playlist,
                                        name: title.isEmpty ? TVSourceStore.defaultName(for: url) : title,
                                        url: url,
                                        guideURL: URL.typedHTTP(guide)))
      done()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

/// Open playlists offered in the form (Sasha 2026-12-06): iptv-org's public lists of
/// free-to-air streams, with the iptv.online XMLTV guide. The viewer's own country first
/// (the system region), then Russia, then everything grouped by category or by country.
struct PlaylistPreset: Identifiable {
  let id: String
  let title: String
  let subtitle: String
  let playlist: URL
  let guide: URL

  private static let base = "https://iptv-org.github.io/iptv/"
  static let guideURL = URL(string: "https://iptv.online/epg/epg.xml")!

  static var all: [PlaylistPreset] {
    var codes = ["ru"]
    if let region = Locale.current.region?.identifier.lowercased(), region.count == 2, region != "ru" {
      codes.insert(region, at: 0)
    }
    let countries = codes.compactMap { code -> PlaylistPreset? in
      // iptv-org names the United Kingdom «uk».
      let file = code == "gb" ? "uk" : code
      guard let url = URL(string: base + "countries/\(file).m3u") else { return nil }
      let country = Locale.current.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
      return PlaylistPreset(id: "country-\(code)", title: "iptv-org · \(country)",
                            subtitle: "TVSource_Preset_Country".localized,
                            playlist: url, guide: guideURL)
    }
    return countries + [
      PlaylistPreset(id: "category", title: "TVSource_Preset_ByCategory".localized,
                     subtitle: "TVSource_Preset_All".localized,
                     playlist: URL(string: base + "index.category.m3u")!, guide: guideURL),
      PlaylistPreset(id: "country", title: "TVSource_Preset_ByCountry".localized,
                     subtitle: "TVSource_Preset_All".localized,
                     playlist: URL(string: base + "index.country.m3u")!, guide: guideURL),
    ]
  }
}

/// A line under the playlist fields: `blocks` disables the checkmark, otherwise a warning.
private struct FieldIssue: Identifiable {
  let text: String
  let blocks: Bool
  var id: String { text }
}

// MARK: - Jellyfin

private struct JellyfinSourceForm: View {
  let done: () -> Void
  @State private var address = ""
  @State private var server: (url: URL, name: String)?
  @State private var user = ""
  @State private var password = ""
  @State private var quickCode: String?
  @State private var isWorking = false
  @State private var error: String?
  @State private var quickConnectTask: Task<Void, Never>?

  var body: some View {
    Form {
      Section {
        TextField("TVSource_ServerURL".localized, text: $address, prompt: Text(verbatim: "http://jellyfin.local:8096"))
          .urlField()
          .disabled(server != nil)
      } footer: {
        if server == nil {
          if let error { Text(error).foregroundStyle(.red) } else { Text("TVSource_Jellyfin_Footer") }
        } else if let server {
          Label(server.name, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        }
      }
      if server != nil {
        Section {
          TextField("TVSource_User".localized, text: $user)
            .textContentType(.username)
#if !os(macOS)
            .textInputAutocapitalization(.never)
#endif
            .autocorrectionDisabled()
          SecureField("TVSource_Password".localized, text: $password)
            .textContentType(.password)
        } footer: {
          // The warning stays under an error too: Sign In can still be retried over the
          // same plain connection.
          VStack(alignment: .leading, spacing: 6) {
            if let error {
              Text(error).foregroundStyle(.red)
            }
            if server?.url.scheme?.lowercased() == "http" {
              Label("TVSource_InsecureWarning", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            }
          }
        }
        Section {
          if let quickCode {
            LabeledContent("TVSource_QuickConnect_Code".localized) {
              Text(verbatim: quickCode)
                .font(.title2.monospacedDigit().weight(.semibold))
#if !os(tvOS)
                .textSelection(.enabled)
#endif
            }
            Text("TVSource_QuickConnect_Hint").font(.footnote).foregroundStyle(.secondary)
          } else {
            Button("TVSource_QuickConnect".localized) { startQuickConnect() }
          }
        } header: {
          Text("TVSource_QuickConnect_Header")
        }
      }
    }
    .disabled(isWorking)
    .onDisappear { quickConnectTask?.cancel() }
    .tvSourceConfirm(server == nil ? "TVSource_Continue".localized : "TVSource_SignIn".localized,
                     isEnabled: server == nil ? JellyfinClient.serverURL(from: address) != nil
                                              : !user.trimmingCharacters(in: .whitespaces).isEmpty,
                     isBusy: isWorking) {
      if server == nil { Task { await findServer() } } else { Task { await signIn() } }
    }
  }

  private func findServer() async {
    guard let url = JellyfinClient.serverURL(from: address) else { return }
    isWorking = true
    defer { isWorking = false }
    do {
      let info = try await JellyfinClient(baseURL: url).publicInfo()
      error = nil
      server = (url, info.serverName ?? url.host() ?? "Jellyfin")
    } catch let failure as JellyfinClient.ClientError {
      error = failure.localizedDescription
    } catch {
      self.error = "TVSource_Error_Unreachable".localized
    }
  }

  private func signIn() async {
    guard let server else { return }
    isWorking = true
    defer { isWorking = false }
    do {
      let session = try await JellyfinClient(baseURL: server.url).signIn(user: user, password: password)
      try await finish(session)
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func startQuickConnect() {
    guard let server else { return }
    quickConnectTask?.cancel()
    quickConnectTask = Task {
      let client = JellyfinClient(baseURL: server.url)
      do {
        let started = try await client.startQuickConnect()
        quickCode = started.code
        error = nil
        // A code lives a few minutes on the server; ask every few seconds.
        for _ in 0..<100 {
          try await Task.sleep(for: .seconds(3))
          if try await client.quickConnectState(secret: started.secret).authenticated == true {
            let session = try await client.finishQuickConnect(secret: started.secret)
            try await finish(session)
            return
          }
        }
        quickCode = nil
      } catch is CancellationError {
      } catch {
        quickCode = nil
        self.error = error.localizedDescription
      }
    }
  }

  /// Signed in: the server must have Live TV before it becomes a source.
  private func finish(_ session: JellyfinClient.Session) async throws {
    guard let server else { return }
    let client = JellyfinClient(baseURL: server.url, token: session.token, userID: session.userID)
    let channels = try await client.channels()
    guard !channels.isEmpty else {
      await client.signOut()
      throw TVSourceSheetError.noLiveTV
    }
    TVSourceStore.shared.add(TVSource(kind: .jellyfin, name: server.name, url: server.url,
                                      accountID: session.userID, userName: session.userName,
                                      token: session.token))
    done()
  }
}

// MARK: - Plex

private struct PlexSourceForm: View {
  let done: () -> Void
  @State private var account = PlexAccount.shared
  @State private var showsSignIn = false
  @State private var servers: [PlexServerClient.Server]?
  @State private var connecting: String?
  @State private var error: String?
  /// A server that answers only over plain HTTP, waiting for the viewer's OK.
  @State private var insecureServer: PlexServerClient.Server?

  var body: some View {
    Form {
      if !account.isSignedIn {
        Section {
          Button("TVSource_Plex_SignIn".localized) { showsSignIn = true }
        } footer: {
          Text("TVSource_Plex_Footer")
        }
      } else {
        Section {
          if let servers {
            if servers.isEmpty {
              Text("TVSource_Error_PlexNoServer").foregroundStyle(.secondary)
            }
            ForEach(servers) { server in
              Button {
                Task { await connect(server) }
              } label: {
                HStack {
                  Label(server.name, systemImage: "server.rack")
                  Spacer()
                  if connecting == server.id { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(connecting != nil)
            }
          } else {
            HStack { Spacer(); ProgressView(); Spacer() }
          }
        } header: {
          Text(String(format: "TVSource_Plex_Servers".localized, account.username ?? "Plex"))
        } footer: {
          if let error { Text(error).foregroundStyle(.red) } else { Text("TVSource_Plex_LiveTVFooter") }
        }
      }
    }
    .sheet(isPresented: $showsSignIn) {
      AccountSignInView(integration: .plex)
    }
    .confirmationDialog("TVSource_Plex_InsecureTitle".localized,
                        isPresented: Binding(get: { insecureServer != nil }, set: { if !$0 { insecureServer = nil } }),
                        titleVisibility: .visible, presenting: insecureServer) { server in
      Button("TVSource_Plex_InsecureConnect".localized) { Task { await connect(server, allowsInsecure: true) } }
    } message: { _ in
      Text("TVSource_InsecureWarning")
    }
    // A pending HTTP consent and the listed servers belong to the session that found them:
    // a sign-out or account switch drops both and lists the new account's servers.
    .task(id: "\(account.isSignedIn)|\(account.username ?? "")") {
      insecureServer = nil
      servers = nil
      await loadServers()
    }
  }

  private func loadServers() async {
    guard account.isSignedIn, let token = PlexAccount.storedToken else { return }
    do {
      let list = try await PlexServerClient.servers(accountToken: token)
      guard !Task.isCancelled, PlexAccount.storedToken == token else { return }
      servers = list
    } catch {
      guard !Task.isCancelled, PlexAccount.storedToken == token else { return }
      servers = []
      self.error = error.localizedDescription
    }
  }

  private func connect(_ server: PlexServerClient.Server, allowsInsecure: Bool = false) async {
    // The Plex session that found the server; a sign-out or switch while a probe runs
    // drops the result instead of reusing the old server token.
    let session = PlexAccount.storedToken
    guard account.isSignedIn, session != nil, servers?.contains(server) == true else { return }
    connecting = server.id
    defer { connecting = nil }
    let address = await PlexServerClient.reachableAddress(of: server, allowsInsecure: allowsInsecure)
    guard account.isSignedIn, PlexAccount.storedToken == session, servers?.contains(server) == true else { return }
    guard let address else {
      // No secure address answers: plain HTTP only after the viewer agrees.
      if !allowsInsecure, server.addresses.contains(where: { $0.scheme?.lowercased() == "http" }) {
        insecureServer = server
      } else {
        error = "TVSource_Error_Unreachable".localized
      }
      return
    }
    do {
      let lineups = try await PlexServerClient(baseURL: address, token: server.token).lineups()
      guard !lineups.isEmpty else { throw PlexServerClient.ClientError.noLiveTV }
      TVSourceStore.shared.add(TVSource(kind: .plex, name: server.name, url: address,
                                        accountID: server.id, userName: account.username,
                                        token: server.token))
      done()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

private enum TVSourceSheetError: LocalizedError {
  case noLiveTV
  var errorDescription: String? { "TVSource_Error_JellyfinNoLiveTV".localized }
}

// MARK: - Helpers

private extension View {
  func urlField() -> some View {
#if os(macOS)
    self.autocorrectionDisabled()
#else
    self.keyboardType(.URL)
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
#endif
  }
}

extension URL {
  /// An http(s) address as typed: spaces trimmed, the scheme added when left out.
  static func typedHTTP(_ text: String) -> URL? {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }
    if !value.contains("://") { value = "http://" + value }
    guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()),
          url.hasPlausibleHost else {
      return nil
    }
    return url
  }

  /// A host that can be an address, not a word typed by mistake («ва»): a dotted name
  /// or IPv4, an IPv6 literal, `localhost`, or a bare LAN name with an explicit port
  /// (`nas:8096`).
  var hasPlausibleHost: Bool {
    guard let host = host(percentEncoded: false), !host.isEmpty else { return false }
    if host.lowercased() == "localhost" || host.contains(":") || port != nil { return true }
    var labels = host.split(separator: ".", omittingEmptySubsequences: false)
    if labels.last?.isEmpty == true { labels.removeLast() }  // fully qualified «example.com.»
    return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
  }

  /// The path looks like an M3U playlist: `.m3u` / `.m3u8`, or an Xtream-style
  /// `get.php?…type=m3u…`. Anything else is only warned about: plenty of providers
  /// hand out bare tokens.
  var looksLikeM3U: Bool {
    let ext = pathExtension.lowercased()
    if ext == "m3u" || ext == "m3u8" { return true }
    return (query(percentEncoded: false) ?? "").lowercased().contains("m3u")
  }

  /// The path looks like an XMLTV guide: `.xml`, `.xml.gz`, `.gz`, or `xmltv.php`.
  var looksLikeXMLTV: Bool {
    let path = path(percentEncoded: false).lowercased()
    return path.hasSuffix(".xml") || path.hasSuffix(".gz") || path.contains("xmltv")
  }
}
