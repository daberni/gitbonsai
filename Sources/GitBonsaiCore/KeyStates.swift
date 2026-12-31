/// What the diff's single-key commands depend on; `CommandRules` decides from it.
package struct DiffKeyState: Equatable {
    package var hasFocus: Bool
    /// Hunks in the "Diff" mode, changes in the "Whole file" mode.
    package var stops: Int
    package var showsWholeFile: Bool
    package var selectsOnlyContext: Bool
    package var isStageable: Bool
    package var isUnstageable: Bool
    package var isEditable: Bool

    package init(hasFocus: Bool = false, stops: Int = 0, showsWholeFile: Bool = false, selectsOnlyContext: Bool = false, isStageable: Bool = false, isUnstageable: Bool = false, isEditable: Bool = false) {
        self.hasFocus = hasFocus
        self.stops = stops
        self.showsWholeFile = showsWholeFile
        self.selectsOnlyContext = selectsOnlyContext
        self.isStageable = isStageable
        self.isUnstageable = isUnstageable
        self.isEditable = isEditable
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
