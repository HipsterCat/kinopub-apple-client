#if os(iOS) || os(visionOS)
import UIKit

/// Apple API limitation (iPadOS 26/27): in the sidebar's Edit, UIKit draws each shown row's
/// circle as `checkmark.circle.fill` with a fixed white check on the app's tint
/// (`UITableConstants_IOS defaultMultiSelectSelectedImage…` builds the palette as
/// `[accessoryTintColor, accessoryBackgroundColor]` and falls back to white + tint).
/// Our tint is monochrome (`.tint(.primary)`, Sasha 2026-10-30), so in Dark the
/// check is white on a white circle: invisible. Neither SwiftUI nor UIKit exposes it.
/// `UICellAccessory.MultiselectOptions` is ignored for the sidebar's own edit accessory
/// (probed with the sidebar delegate), and the edit callbacks belong to SwiftUI's
/// `TabView`.
///
/// Music's look, with semantic colours: a `label` circle and a `systemBackground` check
/// (white circle + dark check in Dark, black + white in Light, contrast variants under
/// Increase Contrast). The swizzle sets the private control's own two palette colours
/// before it renders its image, only for the selected multiselect circle (type 2) of a
/// `_UITabSidebarCell`. Unselected circles and every other list keep UIKit's drawing.
/// If any private piece is missing on a later SDK, the method does nothing, and the
/// circles stay as UIKit draws them.
/// Re-probe on the next SDK, and delete this if the sidebar contrasts the check itself.
@MainActor
enum SidebarEditCheckmarkContrast {

  private static var installed = false

  /// Installs once, from launch (`AppDelegate`).
  static func install() {
    guard !installed else { return }
    installed = true

    let update = NSSelectorFromString("_updateImageViewIfNeeded")
    let setTint = NSSelectorFromString("setAccessoryTintColor:")
    let setBackground = NSSelectorFromString("setAccessoryBackgroundColor:")
    let type = NSSelectorFromString("type")
    guard let controlClass = NSClassFromString("_UICollectionViewListAccessoryControl"),
          let cellClass = NSClassFromString("_UITabSidebarCell"),
          let method = class_getInstanceMethod(controlClass, update),
          class_getInstanceMethod(controlClass, setTint) != nil,
          class_getInstanceMethod(controlClass, setBackground) != nil,
          class_getInstanceMethod(controlClass, type) != nil,
          // Read back through KVC below; a missing getter would raise, not return nil.
          class_getInstanceMethod(controlClass, NSSelectorFromString("accessoryTintColor")) != nil,
          class_getInstanceMethod(controlClass, NSSelectorFromString("accessoryBackgroundColor")) != nil else {
      return
    }

    let original = method_getImplementation(method)
    let block: @convention(block) (UIControl) -> Void = { control in
      // UIKit lays out on the main thread.
      MainActor.assumeIsolated {
        applyColors(to: control, inside: cellClass, setTint: setTint, setBackground: setBackground,
                    type: type)
      }
      typealias Fn = @convention(c) (AnyObject, Selector) -> Void
      unsafeBitCast(original, to: Fn.self)(control, update)
    }
    let replacement = imp_implementationWithBlock(block)
    // The class defines the method itself today; if a later SDK moves it to a superclass,
    // add it on this class so other controls are never touched.
    if !class_addMethod(controlClass, update, replacement, method_getTypeEncoding(method)) {
      method_setImplementation(method, replacement)
    }
  }

  /// UIKit's multiselect accessory type: 2 in `_UICollectionViewListAccessoryControl`.
  private static let multiselectType = 2

  private static func applyColors(to control: UIControl, inside cellClass: AnyClass,
                                  setTint: Selector, setBackground: Selector, type: Selector) {
    typealias TypeFn = @convention(c) (AnyObject, Selector) -> Int
    let typeIMP = control.method(for: type)
    guard let typeIMP, unsafeBitCast(typeIMP, to: TypeFn.self)(control, type) == multiselectType,
          isInside(control, cellClass) else { return }
    // Selected: check in the background colour on a label circle. Unselected: nil, i.e.
    // UIKit's own outline (its base colour is the same slot, so a background check would
    // erase the ring).
    let check: UIColor? = control.isSelected ? .systemBackground : nil
    let circle: UIColor? = control.isSelected ? .label : nil
    // Only on a change: each setter asks for another image update (and layout), which
    // comes back here.
    if control.value(forKey: "accessoryTintColor") as? UIColor !== check {
      _ = control.perform(setTint, with: check)
    }
    if control.value(forKey: "accessoryBackgroundColor") as? UIColor !== circle {
      _ = control.perform(setBackground, with: circle)
    }
  }

  private static func isInside(_ view: UIView, _ cellClass: AnyClass) -> Bool {
    var current = view.superview
    var depth = 0
    while let candidate = current, depth < 6 {
      if candidate.isKind(of: cellClass) { return true }
      current = candidate.superview
      depth += 1
    }
    return false
  }
}
#endif
