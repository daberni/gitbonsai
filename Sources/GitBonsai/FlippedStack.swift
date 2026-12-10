import GitBonsaiCore
import AppKit

/// A vertical stack whose origin is at the top, so it grows downwards inside a scroll view.
final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}
