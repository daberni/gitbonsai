import CoreGraphics

/// Where a section's header stays pinned at the top of the visible area: the section the top runs through keeps its header there once its own header has scrolled out, until the next section's header pushes it up.
enum StickyHeaderLayout {
    struct Pin: Equatable {
        let section: Int
        /// The header's top in the coordinates of the sections.
        let y: CGFloat
    }

    /// The last section starting at or above `y`, or the first one when `y` is above them all. `offsets` are ascending.
    static func section(at y: CGFloat, offsets: [CGFloat]) -> Int {
        var low = 0
        var high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] <= y { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    /// The pinned header for a visible area starting at `top`; nil while the top section's own header is in view or the top lies outside the sections, which end at `end`.
    static func pin(top: CGFloat, offsets: [CGFloat], end: CGFloat, headerHeight: CGFloat) -> Pin? {
        guard !offsets.isEmpty else { return nil }
        let section = section(at: top, offsets: offsets)
        let next = offsets.indices.contains(section + 1) ? offsets[section + 1] : end
        guard top > offsets[section], top < next else { return nil }
        return Pin(section: section, y: min(top, next - headerHeight))
    }
}
