import Foundation

/// The menu bar's layout rules, kept apart from `StatusBarController`, which draws and places with AppKit and which no
/// test runs, so the rules are measured with the rest of the library.
enum MenuBarLayout {
  /// Whether each metric names its provider: only when the pins span more than one, since a glyph means the same kind
  /// of limit for every provider and a bar of one provider's metrics needs no name to tell them apart.
  static func namesProviders(pinned ids: [String]) -> Bool { Set(ids.compactMap { Provider.owning(metricID: $0) }).count > 1 }

  /// A status item's frame on another display's menu bar: the items keep their distance from the right edge and the top.
  static func statusItemRect(_ rect: CGRect, movedFrom source: CGRect, to target: CGRect) -> CGRect {
    CGRect(x: target.maxX - (source.maxX - rect.minX), y: target.maxY - (source.maxY - rect.minY), width: rect.width, height: rect.height)
  }
}
