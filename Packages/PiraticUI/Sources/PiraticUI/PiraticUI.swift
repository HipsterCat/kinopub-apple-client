// The Swift Programming Language
// https://docs.swift.org/swift-book

import SwiftUI

public extension Image {
  /// An image from this package's asset catalog (`Media.xcassets`): the TV channels'
  /// logos, for the app target that cannot name `Bundle.module` here.
  static func piraticUI(_ name: String) -> Image {
    Image(name, bundle: .module)
  }
}
