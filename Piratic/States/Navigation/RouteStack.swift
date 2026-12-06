//
//  RouteStack.swift
//  Piratic
//
//  One place where a tab's stack, its path, and the destination registry meet.
//
//  Before this file, ten screens each wrote the same four lines — a `NavigationStack`
//  bound to one of `NavigationState`'s arrays, a `.navigationDestination(for: Route.self)`
//  building a `RouteDestination`, and a `.navigationStackActive` gate — and they had
//  already drifted: two passed a zoom namespace, eight didn't, and only some carried the
//  gate. A destination registry that exists in ten copies is the catalogue rule being
//  broken at the navigation layer (.claude/skills/tvos-surface/SKILL.md).
//

import SwiftUI
import PiraticUI

/// A tab's whole navigation surface: the stack, the path it is bound to, the shared
/// destination registry, and the "only the selected tab exposes a stack" gate.
///
/// `zoom` is opt-in per stack, not a default, because the zoom source modifier is
/// `#if os(iOS)`-only (`PiraticUI.MediaZoomSourceModifier`) and publishing a namespace
/// on a stack whose cards never mark a source gives the destination a transition with
/// nothing to match. Home and the catalog tabs publish one; the rest deliberately do not.
struct RouteStack<Content: View>: View {

  let tab: NavigationTabs
  var zoom: Bool = false
  @ViewBuilder var content: () -> Content

  @Environment(NavigationState.self) private var navigationState
  @Namespace private var zoomNamespace
#if os(iOS) || os(visionOS)
  @Environment(\.phoneSection) private var phoneSection
#endif

  var body: some View {
    NavigationStack(path: navigationState.path(for: tab)) {
      content()
        .macSettingsGear()
#if os(iOS) || os(visionOS)
        // The iPhone's section menu on the first tab's root page alone: its pages, and
        // any stack inside them, don't see it.
        .environment(\.phoneSection, nil)
        .environment(\.barTitleReplaced, phoneSection != nil)
        .modifier(PhoneSectionMenuChrome(section: phoneSection))
#endif
        .environment(\.scrollToTopRequest, navigationState.scrollToTopRequests[tab] ?? 0)
        // The registry as a view of its own, beside the root rather than around it: its
        // one input is the namespace, so a root that re-renders (Home's `MainView` does
        // on every catalog change, several times in a launch frame) leaves it alone. On
        // the root, every pass re-registered the destinations and SwiftUI warned
        // `Update NavigationRequestObserver tried to update multiple times per frame`.
        .background {
          RouteDestinationRegistry(zoom: zoom ? zoomNamespace : nil)
#if os(iOS) || os(visionOS)
            // Pushed pages keep their own titles and no section menu.
            .environment(\.phoneSection, nil)
            .environment(\.barTitleReplaced, false)
#endif
        }
#if os(tvOS)
        .tvNavigationZoom()
#endif
    }
    .environment(\.zoomTransitionNamespace, zoom ? zoomNamespace : nil)
    .navigationStackActive(for: tab, selected: navigationState.selectedTab)
  }
}

/// `appRouteDestinations` on nothing, so it re-runs only when the namespace does.
private struct RouteDestinationRegistry: View {
  let zoom: Namespace.ID?

  var body: some View {
    Color.clear
      .accessibilityHidden(true)
      .appRouteDestinations(zoom: zoom, zoomsRoot: false, inSharedStack: true)
  }
}

extension View {
  /// The app's single `Route` destination registry.
  ///
  /// Use this directly only on a stack `RouteStack` cannot own — one whose path is local
  /// `@State` rather than a tab's shared array (bookmark-folder tabs, tvOS Settings).
  /// Everything else should be a `RouteStack`.
  ///
  /// `zoomsRoot`: tvOS's zoom on the view this sits on, the stack's root — off where the
  /// registry is not the root (`RouteStack`, which zooms its root itself).
  ///
  /// `inSharedStack`: a tab's shared path (`RouteStack`), which the Mac window's history
  /// walks; a local path keeps the stack's own back button.
  func appRouteDestinations(zoom namespace: Namespace.ID? = nil, zoomsRoot: Bool = true,
                            inSharedStack: Bool = false) -> some View {
    navigationDestination(for: Route.self) { route in
      RouteDestination(route: route,
                       linkProvider: AppRoutesLinkProvider(),
                       transitionNamespace: namespace)
        .macSettingsGear()
        // A pushed page does not scroll with its section's memory; a title page brings
        // its own (`MediaItemModel.scrollMemory`).
        .environment(\.scrollMemory, nil)
        // Nor with its section's side margins: a page that bleeds measures its own
        // (`PageMargins`).
        .environment(\.pageMargins, nil)
#if os(macOS)
        // The Mac sidebar window's Back / Forward walk one history for the whole window
        // (`MacNavigationHistory`); the stack's own back button would be a second Back
        // that knows only this place's stack.
        .navigationBarBackButtonHidden(inSharedStack && FeatureFlags.macSidebarEnabled)
        .modifier(MacSharedStackHistory(isOn: inSharedStack && FeatureFlags.macSidebarEnabled))
#endif
#if os(tvOS)
        // On every page too: a stack opened straight onto a title never shows its root.
        .tvNavigationZoom()
#endif
    }
#if os(tvOS)
    // tvOS's own scale in/out instead of the stack's crossfade (`TVNavigationZoom`).
    .modifier(TVRootZoom(isOn: zoomsRoot))
#endif
  }
}

#if os(macOS)
/// The window's Back / Forward on a pushed page of a shared stack.
private struct MacSharedStackHistory: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn { content.macNavigationHistoryToolbar() } else { content }
  }
}
#endif

#if os(tvOS)
private struct TVRootZoom: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn { content.tvNavigationZoom() } else { content }
  }
}
#endif

// MARK: - Settings gear (Mac)

extension View {
  /// The Mac window's Settings gear, always the toolbar's last item — the same place on
  /// every page, with the page's own buttons to its left (Sasha, 2026-12-03, a standing
  /// rule: shared chrome never moves between pages).
  ///
  /// Toolbar items come in the order of the modifiers that declare them, the outermost
  /// first. On the window shell the gear was outermost, so every page's items (sort,
  /// filters, View Options) followed it. Declared on a clear view laid over the page, it
  /// comes after the page's own. Put this on every page a stack shows: the root
  /// (`RouteStack`) and each pushed page (`appRouteDestinations`). No-op off the Mac and
  /// on Search, whose trailing cluster is crowded already (KP-112).
  @ViewBuilder
  func macSettingsGear() -> some View {
#if os(macOS)
    modifier(MacSettingsGear())
#else
    self
#endif
  }
}

#if os(macOS)
/// An inner page that goes without the gear: Sasha's rule (2026-12-06) keeps it on the
/// first-level pages, and an inner page whose picture runs under the toolbar (a
/// collection's header) drops it. Set by the page, read by `MacSettingsGear`.
struct MacHidesSettingsGearKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

private struct MacSettingsGear: ViewModifier {
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openWindow) private var openWindow
  @State private var hidden = false

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(MacHidesSettingsGearKey.self) { hidden = $0 }
      .overlay {
      Color.clear
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .toolbar {
          if FeatureFlags.macSidebarEnabled, navigationState.selectedTab != .search, !hidden {
            // A capsule of its own, not one group with the page's items.
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .primaryAction) {
              Button {
                // The app's Settings is a `Window`, not a `Settings` scene (Sasha,
                // 2026-11-08): the same window ⌘, and the app menu open.
                openWindow(id: SettingsWindow.id)
              } label: {
                Image(systemName: "gear")
              }
              .accessibilityLabel(Text("Settings".localized))
              .help(Text("Settings".localized))
            }
          }
        }
    }
  }
}
#endif
