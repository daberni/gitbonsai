/// What the diff's single-key commands depend on; `CommandRules` decides from it.
package struct DiffKeyState: Equatable {
    package var hasFocus: Bool
    /// Hunks in the "Diff" mode, changes in the "Whole file" mode.
    package var stops: Int
    package var showsWholeFile: Bool
    /// Word diff or ignored whitespace: the hunks shown do not match the file.
    package var hunksChanged: Bool
    package var selectsOnlyContext: Bool
    package var isStageable: Bool
    package var isUnstageable: Bool

    package init(hasFocus: Bool = false, stops: Int = 0, showsWholeFile: Bool = false, hunksChanged: Bool = false, selectsOnlyContext: Bool = false, isStageable: Bool = false, isUnstageable: Bool = false) {
        self.hasFocus = hasFocus
        self.stops = stops
        self.showsWholeFile = showsWholeFile
        self.hunksChanged = hunksChanged
        self.selectsOnlyContext = selectsOnlyContext
        self.isStageable = isStageable
        self.isUnstageable = isUnstageable
    }
}

/// What the staging keys depend on while the file list has the focus; `CommandRules` decides from it.
package struct FileKeyState: Equatable {
    package var count: Int
    /// Every selected file has unstaged changes.
    package var allStageable: Bool
    var allUnstageable: Bool
    package var hasConflicts: Bool

    package init(count: Int = 0, allStageable: Bool = false, allUnstageable: Bool = false, hasConflicts: Bool = false) {
        self.count = count
        self.allStageable = allStageable
        self.allUnstageable = allUnstageable
        self.hasConflicts = hasConflicts
    }
}
