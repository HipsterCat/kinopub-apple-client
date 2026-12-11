//
//  AddSourceSheet.swift
//  Piratic
//
//  «Добавить источник»: macOS System Settings › Internet Accounts › Add Account, for our
//  playback sources (Sasha 2026-12-05). One inset group of cells, each the provider's
//  logo, large; a cell darkens under the pointer and on press; each opens that source's
//  own sign-in over this sheet, as Add Account stacks the provider's page over itself:
//  kino.pub's and sakh.tv's device codes, soap4.me's login and password, Plex's PIN with
//  its servers, Jellyfin's server and account, an IPTV playlist's address (the TV page's
//  forms, `TVSourceSheet`). The Info sheet's glass header instead of a Cancel button.
//
//  Full wordmarks: an image named `source_<id>` in PiraticUI's Media.xcassets replaces
//  the mark + name a cell draws until then (`SourceLogo`).
//

#if !os(tvOS)
import SwiftUI
import PiraticUI

/// A playback source the viewer connects with their own account or address.
enum SourceProvider: String, CaseIterable, Identifiable {
  case kinopub
  case soap4me
  case sakhtv
  case filmix
  case lampac
  case plex
  case jellyfin
  case playlist

  var id: String { rawValue }

  /// The cells, top to bottom; the playlist is the group's last line, as Add Account's
  /// «Add Other Account…».
  static let cells: [SourceProvider] = [.kinopub, .soap4me, .sakhtv, .filmix, .lampac, .plex, .jellyfin]

  /// Brand names as their owners write them; kino.pub is «Кинопаб» / Kinopub in the UI.
  var name: String {
    switch self {
    case .kinopub: "KinoPub".localized
    case .soap4me: "soap4.me"
    case .sakhtv: "sakh.tv"
    case .filmix: "Filmix"
    case .lampac: "Lampac"
    case .plex: "Plex"
    case .jellyfin: "Jellyfin"
    case .playlist: "IPTV"
    }
  }

  /// The full logo, once supplied (light and dark appearances in one image set).
  var wordmarkName: String { "source_\(rawValue)" }

  /// The square mark the app already has, drawn beside the name until the wordmark comes.
  var markName: String? {
    switch self {
    case .kinopub: "kinopub_big_color"
    case .soap4me: "soap4me"
    case .sakhtv: "sakhtv"
    case .plex: "plex"
    case .filmix, .lampac, .jellyfin, .playlist: nil
    }
  }

  var symbol: String {
    switch self {
    case .playlist: "list.bullet.rectangle"
    default: "server.rack"
    }
  }

  var tvKind: TVSource.Kind? {
    switch self {
    case .plex: .plex
    case .jellyfin: .jellyfin
    case .playlist: .playlist
    default: nil
    }
  }
}

struct AddSourceSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @State private var soap4me = Soap4meAccount.shared
  @State private var sakhTV = SakhTVAccount.shared
  @State private var filmix = FilmixAccount.shared
  @State private var lampac = LampacAccount.shared
  @State private var tvSources = TVSourceStore.shared
  /// The source whose sign-in is open over this sheet.
  @State private var flow: SourceProvider?
  @State private var signingOut: SourceProvider?
#if os(macOS)
  /// The cell under the pointer, pressed or focused: the separators beside it hide.
  @State private var highlighted: SourceProvider?
#endif

  var body: some View {
    content
      .sheet(item: $flow) { provider in
        flowView(provider)
      }
      .confirmationDialog(
        signingOut.map { String(format: "Source_SignOut_Title".localized, $0.name) } ?? "",
        isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
        titleVisibility: .visible,
        presenting: signingOut
      ) { provider in
        Button("Source_SignOut", role: .destructive) { signOut(provider) }
      }
      // Connected: the sign-in closes itself, and this sheet with it (Add Account does).
      .onChange(of: authState.phase) { _, phase in
        if phase == .signedIn, flow == .kinopub { dismiss() }
      }
      .onChange(of: sakhTV.isSignedIn) { _, signedIn in
        if signedIn, flow == .sakhtv { dismiss() }
      }
      .onChange(of: filmix.isSignedIn) { _, signedIn in
        if signedIn, flow == .filmix { dismiss() }
      }
      // The code screen's X cancels; a swipe or Esc must too, or the poll would connect
      // the account after the viewer left.
      .onChange(of: flow) { previous, current in
        if previous == .sakhtv, current != .sakhtv, !sakhTV.isSignedIn { sakhTV.cancelSignIn() }
        if previous == .filmix, current != .filmix, !filmix.isSignedIn { filmix.cancelSignIn() }
      }
  }

  private var title: String { "Source_Add_Title".localized }

  // MARK: Layout

  @ViewBuilder
  private var content: some View {
#if os(macOS)
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("Source_Add_Choose")
          .font(.headline)
          .padding(.leading, 4)
        VStack(spacing: 0) {
          ForEach(SourceProvider.cells) { provider in
            cell(provider)
            // A list's separator steps aside for the highlighted row on either side of it,
            // as System Settings' lists do.
            Divider()
              .padding(.horizontal, 16)
              .opacity(separatorHidden(after: provider) ? 0 : 1)
          }
          cell(.playlist)
        }
        .background(.fill.quinary, in: .rect(cornerRadius: SourceCellButtonStyle.groupRadius))
        .clipShape(.rect(cornerRadius: SourceCellButtonStyle.groupRadius))
        Text("Source_Add_Footer")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 4)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 24)
      .padding(.top, 4)
      .padding(.bottom, 24)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollEdgeEffectStyle(.soft, for: .top)
    .safeAreaBar(edge: .top) { macHeader }
    .frame(width: 480)
#else
    NavigationStack {
      List {
        Section {
          ForEach(SourceProvider.cells) { provider in
            cell(provider)
          }
          cell(.playlist)
        } header: {
          Text("Source_Add_Choose")
        } footer: {
          Text("Source_Add_Footer")
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
      }
    }
#endif
  }

#if os(macOS)
  /// The separator under `provider` hides while it or the cell below is highlighted.
  private func separatorHidden(after provider: SourceProvider) -> Bool {
    guard let highlighted else { return false }
    let order = SourceProvider.cells + [.playlist]
    guard let index = order.firstIndex(of: provider) else { return false }
    return highlighted == provider || (index + 1 < order.count && order[index + 1] == highlighted)
  }

  /// The Info sheet's header: the glass xmark, the title centred.
  private var macHeader: some View {
    HStack {
      SheetCloseButton { dismiss() }
      Spacer(minLength: 0)
    }
    .overlay {
      Text(verbatim: title)
        .font(.headline)
        .lineLimit(1)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
    .padding(.bottom, 6)
  }
#endif

  private func cell(_ provider: SourceProvider) -> some View {
    Button { open(provider) } label: {
      HStack(spacing: 12) {
        if provider == .playlist {
          // Add Account's «Add Other Account…»: a link-coloured line under the logos.
          Text("Source_Add_Playlist")
            .foregroundStyle(.link)
        } else {
          SourceLogo(provider: provider)
        }
        Spacer(minLength: 0)
        if isConnected(provider) {
          Text("Source_Connected")
            .foregroundStyle(.secondary)
        }
      }
      .contentShape(.rect)
    }
#if os(macOS)
    .buttonStyle(SourceCellButtonStyle(isCompact: provider == .playlist) { lit in
      if lit { highlighted = provider } else if highlighted == provider { highlighted = nil }
    })
#else
    .foregroundStyle(.primary)
#endif
    .disabled(provider == .kinopub && isConnected(.kinopub))
    .accessibilityLabel(provider == .playlist ? Text("Source_Add_Playlist") : Text(verbatim: provider.name))
  }

  // MARK: State

  private func isConnected(_ provider: SourceProvider) -> Bool {
    switch provider {
    case .kinopub: authState.phase == .signedIn
    case .soap4me: soap4me.isSignedIn
    case .sakhtv: sakhTV.isSignedIn
    case .filmix: filmix.isSignedIn
    case .lampac: lampac.isSignedIn
    case .plex, .jellyfin: tvSources.sources.contains { $0.kind == provider.tvKind }
    case .playlist: false
    }
  }

  private func open(_ provider: SourceProvider) {
    switch provider {
    case .soap4me where soap4me.isSignedIn, .sakhtv where sakhTV.isSignedIn, .filmix where filmix.isSignedIn,
         .lampac where lampac.isSignedIn:
      signingOut = provider
    default:
      flow = provider
    }
  }

  private func signOut(_ provider: SourceProvider) {
    switch provider {
    case .soap4me: soap4me.signOut()
    case .sakhtv: sakhTV.signOut()
    case .filmix: filmix.signOut()
    case .lampac: lampac.signOut()
    default: break
    }
  }

  // MARK: Sign-ins

  @ViewBuilder
  private func flowView(_ provider: SourceProvider) -> some View {
    switch provider {
    case .kinopub:
#if os(macOS)
      AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState),
               onClose: { flow = nil })
        .frame(width: 440)
#else
      AuthView(model: AuthModel(authService: appContext.authService, authState: authState),
               onClose: { flow = nil })
#endif
    case .soap4me:
      SourceFormSheet(title: String(format: "Account_SignIn_Title".localized, provider.name)) {
        Soap4meSignInForm(done: { dismiss() })
      }
    case .sakhtv:
      AccountSignInView(account: sakhTV, name: provider.name, host: "sakh.tv",
                        mark: provider.markName.flatMap(ProviderMark.image(named:)),
                        // sakh.tv's device codes are five characters.
                        placeholderTiles: 5)
    case .filmix:
      // Filmix's site is filmix.my/consoles; its codes are four characters.
      AccountSignInView(account: filmix, name: provider.name, host: "filmix.my/consoles",
                        mark: nil, placeholderTiles: 4)
    case .lampac:
      SourceFormSheet(title: String(format: "Account_SignIn_Title".localized, provider.name)) {
        LampacConnectForm(done: { dismiss() })
      }
    case .plex, .jellyfin, .playlist:
      if let kind = provider.tvKind {
        TVSourceSheet(kind: kind, onAdded: { dismiss() })
      }
    }
  }
}

// MARK: - Connected sources

/// One connected account or address, as a row of Internet Accounts' list.
struct ConnectedSource: Identifiable, Hashable {
  let id: String
  let provider: SourceProvider
  /// The service's name, or a TV source's own.
  let title: String
  /// Whose account, or what kind of TV source.
  let detail: String?
  var tvSourceID: UUID?
}

extension ConnectedSource {
  /// Everything connected now, kino.pub first.
  @MainActor
  static func all(kinoPubUser: String?) -> [ConnectedSource] {
    var rows: [ConnectedSource] = []
    if let kinoPubUser {
      rows.append(ConnectedSource(id: "kinopub", provider: .kinopub, title: SourceProvider.kinopub.name,
                                  detail: kinoPubUser.isEmpty ? nil : kinoPubUser))
    }
    if let session = Soap4meAccount.shared.session {
      rows.append(ConnectedSource(id: "soap4me", provider: .soap4me, title: SourceProvider.soap4me.name,
                                  detail: session.login))
    }
    if let name = SakhTVAccount.shared.username {
      rows.append(ConnectedSource(id: "sakhtv", provider: .sakhtv, title: SourceProvider.sakhtv.name, detail: name))
    }
    if let name = FilmixAccount.shared.username {
      rows.append(ConnectedSource(id: "filmix", provider: .filmix, title: SourceProvider.filmix.name,
                                  detail: FilmixAccount.shared.isPro ? "\(name) · PRO" : name))
    }
    if let server = LampacAccount.shared.server {
      rows.append(ConnectedSource(id: "lampac", provider: .lampac, title: SourceProvider.lampac.name,
                                  detail: server.baseURL.host()))
    }
    for source in TVSourceStore.shared.sources {
      let provider: SourceProvider = switch source.kind {
      case .plex: .plex
      case .jellyfin: .jellyfin
      case .playlist: .playlist
      }
      rows.append(ConnectedSource(id: source.id.uuidString, provider: provider, title: source.name,
                                  detail: [source.kind.title, source.userName].compactMap { $0 }.joined(separator: " · "),
                                  tvSourceID: source.id))
    }
    return rows
  }

  /// The Settings profile row's second line without kino.pub: which sources, or none.
  @MainActor
  static func summary(kinoPubUser: String?) -> String {
    let names = all(kinoPubUser: kinoPubUser).map(\.provider).reduce(into: [String]()) { names, provider in
      let name = provider == .playlist ? "IPTV" : provider.name
      if !names.contains(name) { names.append(name) }
    }
    return names.isEmpty ? "Source_None".localized : names.joined(separator: ", ")
  }
}

/// Settings › account: the connected sources as rows (mark, name, whose), then «Добавить
/// источник…», as Internet Accounts lists accounts above Add Account (Sasha, 2026-12-05:
/// not kino.pub alone). A row's click offers to disconnect it.
struct SourceAccountsSection: View {
  /// kino.pub's user name while signed in.
  let kinoPubUser: String?
  let onAdd: () -> Void
  /// kino.pub's own logout (its alert also ends the session's data).
  let onKinoPubLogout: () -> Void
  @State private var soap4me = Soap4meAccount.shared
  @State private var sakhTV = SakhTVAccount.shared
  @State private var tvSources = TVSourceStore.shared
  @State private var removing: ConnectedSource?

  var body: some View {
    let rows = ConnectedSource.all(kinoPubUser: kinoPubUser)
    Section {
      ForEach(rows) { row in
#if os(macOS)
        LabeledContent {
          Button(row.tvSourceID == nil ? "Source_SignOut" : "TVSource_Remove") { removing = row }
            .buttonStyle(.bordered)
        } label: {
          sourceLabel(row)
        }
#else
        Button { removing = row } label: {
          sourceLabel(row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
#endif
      }
#if !os(macOS)
      // iOS Settings' Accounts: «Add Account» is the list's last row.
      Button("Source_AddEllipsis", action: onAdd)
#endif
    } header: {
      Text("Source_Section")
    } footer: {
#if os(macOS)
      // A Mac button stands on its own under the group, trailing, never inside a
      // row's box (System Settings › Internet Accounts' «Add Account…»; Sasha 2026-12-05).
      SettingsGroupFooter {
        if rows.isEmpty { Text("Source_ConnectMessage") }
      } buttons: {
        Button("Source_AddEllipsis", action: onAdd)
      }
#else
      if rows.isEmpty { Text("Source_ConnectMessage") }
#endif
    }
    .confirmationDialog(
      removing.map { String(format: "Source_SignOut_Title".localized, $0.title) } ?? "",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible,
      presenting: removing
    ) { row in
      Button(row.tvSourceID == nil ? "Source_SignOut" : "TVSource_Remove", role: .destructive) {
        disconnect(row)
      }
    }
  }

  private func sourceLabel(_ row: ConnectedSource) -> some View {
    HStack(spacing: 10) {
      SourceMark(provider: row.provider, side: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: row.title)
          .foregroundStyle(.primary)
        if let detail = row.detail, !detail.isEmpty {
          Text(verbatim: detail)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func disconnect(_ row: ConnectedSource) {
    if let id = row.tvSourceID { tvSources.remove(id); return }
    switch row.provider {
    case .kinopub: onKinoPubLogout()
    case .soap4me: soap4me.signOut()
    case .sakhtv: sakhTV.signOut()
    case .filmix: FilmixAccount.shared.signOut()
    case .lampac: LampacAccount.shared.signOut()
    default: break
    }
  }
}

// MARK: - Logo

/// A source's logo in its cell: the full wordmark when the asset exists, else the square
/// mark and the name set large, as Add Account's iCloud row.
struct SourceLogo: View {
  let provider: SourceProvider
  @ScaledMetric(relativeTo: .title) private var height: CGFloat = 34

  var body: some View {
    if let wordmark = ProviderMark.image(named: provider.wordmarkName) {
      wordmark
        .resizable()
        .scaledToFit()
        .frame(height: height)
        .accessibilityHidden(true)
    } else {
      HStack(spacing: 10) {
        mark
          .frame(width: height, height: height)
          .accessibilityHidden(true)
        Text(verbatim: provider.name)
          .font(.title.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
    }
  }

  private var mark: some View {
    SourceMark(provider: provider, side: height)
  }
}

/// A source's square mark (the app's asset), or its symbol on a tile.
struct SourceMark: View {
  let provider: SourceProvider
  let side: CGFloat

  var body: some View {
    if let image = provider.markName.flatMap(ProviderMark.image(named:)) {
      image
        .resizable()
        .scaledToFit()
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.22, style: .continuous))
    } else {
      Image(systemName: provider.symbol)
        .font(.system(size: side * 0.48, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: side, height: side)
        .background(.fill.tertiary, in: .rect(cornerRadius: side * 0.22, style: .continuous))
    }
  }
}

#if os(macOS)
/// Add Account's cell: under the pointer the row gets a rounded highlight inset from the
/// group's edges (concentric with its corners), darker on press, and the separators beside
/// it hide, as System Settings' lists; keyboard focus gets exactly the pointer's look
/// (focus = hover).
private struct SourceCellButtonStyle: ButtonStyle {
  var isCompact = false
  /// Tells the list whether this cell is highlighted, so it can hide the separators beside it.
  var onHighlight: (Bool) -> Void = { _ in }

  /// The group's corner radius, and how far the highlight stands in from its edges.
  static let groupRadius: CGFloat = 12
  static let inset: CGFloat = 4

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    SourceCell(configuration: configuration, isCompact: isCompact, onHighlight: onHighlight)
  }

  private struct SourceCell: View {
    let configuration: ButtonStyleConfiguration
    let isCompact: Bool
    let onHighlight: (Bool) -> Void
    @State private var isHovering = false
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    private var isLit: Bool { isEnabled && (configuration.isPressed || isHovering || isFocused) }

    var body: some View {
      configuration.label
        .padding(.horizontal, 16)
        .padding(.vertical, isCompact ? 12 : 13)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 44 : 60, alignment: .leading)
        .background {
          if isLit {
            RoundedRectangle(cornerRadius: SourceCellButtonStyle.groupRadius - SourceCellButtonStyle.inset,
                             style: .continuous)
              .fill(configuration.isPressed ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary))
              .padding(SourceCellButtonStyle.inset)
          }
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onChange(of: isLit) { _, lit in onHighlight(lit) }
        .focusEffectDisabled()
    }
  }
}
#endif

// MARK: - Lampac

/// The viewer's Lampac server: its address and the key (`uid`) its `accsdb` knows them by,
/// checked by asking it for a title's sources before the sheet closes.
private struct LampacConnectForm: View {
  let done: () -> Void
  @State private var address = ""
  @State private var key = ""
  @State private var isWorking = false
  @State private var error: String?
  @State private var task: Task<Void, Never>?

  private var canConnect: Bool { LampacAccount.serverURL(from: address) != nil }

  var body: some View {
    Form {
      Section {
        SourceLogo(provider: .lampac)
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
      }
      Section {
        TextField("Source_Lampac_Address".localized, text: $address, prompt: Text(verbatim: "89.110.70.54:9118"))
          .textContentType(.URL)
#if !os(macOS)
          .textInputAutocapitalization(.never)
          .keyboardType(.URL)
#endif
          .autocorrectionDisabled()
        SecureField("Source_Lampac_Key".localized, text: $key)
          .onSubmit { connect() }
      } footer: {
        if let error {
          Text(error).foregroundStyle(.red)
        } else {
          Text("Source_Lampac_Footer")
        }
      }
    }
    .disabled(isWorking)
    .onChange(of: address) { error = nil }
    .onChange(of: key) { error = nil }
    .onDisappear { task?.cancel() }
    .tvSourceConfirm("Source_Lampac_Connect".localized, isEnabled: canConnect, isBusy: isWorking) {
      connect()
    }
  }

  private func connect() {
    guard canConnect, !isWorking else { return }
    isWorking = true
    let address = address
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    task = Task {
      defer { isWorking = false }
      do {
        try await LampacAccount.shared.connect(address: address, key: key)
        guard !Task.isCancelled else { return }
        done()
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
      }
    }
  }
}

// MARK: - soap4.me

/// soap4.me's login and password, checked by signing in before the sheet closes.
private struct Soap4meSignInForm: View {
  let done: () -> Void
  @State private var login = ""
  @State private var password = ""
  @State private var isWorking = false
  @State private var error: String?
  @State private var task: Task<Void, Never>?

  private var canSignIn: Bool {
    !login.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
  }

  var body: some View {
    Form {
      Section {
        SourceLogo(provider: .soap4me)
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
      }
      Section {
        TextField("Source_Login".localized, text: $login)
          .textContentType(.username)
#if !os(macOS)
          .textInputAutocapitalization(.never)
          .keyboardType(.emailAddress)
#endif
          .autocorrectionDisabled()
        SecureField("TVSource_Password".localized, text: $password)
          .textContentType(.password)
          .onSubmit { startSignIn() }
      } footer: {
        if let error {
          Text(error).foregroundStyle(.red)
        } else {
          Text("Source_Soap4me_Footer")
        }
      }
    }
    .disabled(isWorking)
    .onChange(of: login) { error = nil }
    .onChange(of: password) { error = nil }
    // Closed mid sign-in: the attempt ends with the form, so it can neither keep the
    // account nor close a flow opened after it.
    .onDisappear { task?.cancel() }
    .tvSourceConfirm("TVSource_SignIn".localized, isEnabled: canSignIn, isBusy: isWorking) {
      startSignIn()
    }
  }

  private func startSignIn() {
    guard canSignIn, !isWorking else { return }
    isWorking = true
    let login = login.trimmingCharacters(in: .whitespaces)
    let password = password
    task = Task {
      defer { isWorking = false }
      do {
        try await Soap4meAccount.shared.signIn(login: login, password: password)
        guard !Task.isCancelled else { return }
        done()
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
      }
    }
  }
}
#endif
