import GitBonsaiCore

/// When the window's tab commands apply, and which tab they lead to.
enum TabRules {
    static func reopenTab(reopenableCount: Int) -> CommandRules.Blocker? {
        reopenableCount == 0 ? .noClosedTab : nil
    }

    static func switchTab(tabCount: Int) -> CommandRules.Blocker? {
        tabCount > 1 ? nil : .onlyOneTab
    }

    /// The tab after (or before) the active one, wrapping around at either end; nil when there is no other tab.
    static func adjacentTab(from active: Int, count: Int, forward: Bool) -> Int? {
        guard switchTab(tabCount: count) == nil else { return nil }
        let step = forward ? 1 : count - 1
        return (active + step) % count
    }

    /// The tab index ⌘1…⌘9 select: 1 to 8 by place, 9 the last tab as in browsers; nil when no tab is at that place.
    static func numberedTab(_ number: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        if number == 9 { return count - 1 }
        return number <= count ? number - 1 : nil
    }
}
