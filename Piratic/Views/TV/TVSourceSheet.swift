//
//  TVSourceSheet.swift
//  Piratic
//
//  Adding one of the viewer's own TV sources from the TV page's «+» menu: a form sheet per
//  kind, as Settings › Accounts asks for an account — system Form, Cancel / Add in the
//  bar, the error under the field that caused it. Plex signs in with its PIN on the shared
//  code screen (`AccountSignInView`), Jellyfin with name + password or Quick Connect.
//

import SwiftUI
import PiraticUI

struct TVSourceSheet: View {
  let kind: TVSource.Kind
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        switch kind {
        case .playlist: PlaylistSourceForm(done: { dismiss() })
        case .jellyfin: JellyfinSourceForm(done: { dismiss() })
        case .plex: PlexSourceForm(done: { dismiss() })
        }
      }
      .formStyle(.grouped)
      .navigationTitle(String(format: "TVSource_Add_Title".localized, kind.title))
#if os(iOS) || os(visionOS)
      .navigationBarTitleDisplayMode(.inline)
#endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel".localized, role: .cancel) { dismiss() }
        }
      }
    }
#if os(macOS)
    .frame(width: 480)
    .frame(minHeight: 360)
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
        TextField("TVSource_PlaylistURL".localized, text: $playlist, prompt: Text(verbatim: "https://…/playlist.m3u8"))
          .urlField()
        TextField("TVSource_GuideURL".localized, text: $guide, prompt: Text("TVSource_GuideURL_Prompt"))
          .urlField()
        TextField("TVSource_Name".localized, text: $name, prompt: Text("TVSource_Name_Prompt"))
      } footer: {
        if let error {
          Text(error).foregroundStyle(.red)
        } else {
          Text("TVSource_Playlist_Footer")
        }
      }
    }
    .disabled(isChecking)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        if isChecking {
          ProgressView().controlSize(.small)
        } else {
          Button("TVSource_Add".localized) { Task { await add() } }
            .disabled(URL.typedHTTP(playlist) == nil)
        }
      }
    }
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
          if let error {
            Text(error).foregroundStyle(.red)
          } else if server?.url.scheme?.lowercased() == "http" {
            Label("TVSource_InsecureWarning", systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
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
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        if isWorking {
          ProgressView().controlSize(.small)
        } else if server == nil {
          Button("TVSource_Continue".localized) { Task { await findServer() } }
            .disabled(JellyfinClient.serverURL(from: address) == nil)
        } else {
          Button("TVSource_SignIn".localized) { Task { await signIn() } }
            .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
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
    .task(id: account.isSignedIn) { await loadServers() }
  }

  private func loadServers() async {
    guard account.isSignedIn, let token = PlexAccount.storedToken else { return }
    do {
      servers = try await PlexServerClient.servers(accountToken: token)
    } catch {
      servers = []
      self.error = error.localizedDescription
    }
  }

  private func connect(_ server: PlexServerClient.Server, allowsInsecure: Bool = false) async {
    connecting = server.id
    defer { connecting = nil }
    guard let address = await PlexServerClient.reachableAddress(of: server, allowsInsecure: allowsInsecure) else {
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
    guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
      return nil
    }
    return url
  }
}
