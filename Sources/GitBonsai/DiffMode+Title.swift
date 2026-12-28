import Foundation
import GitBonsaiCore

extension DiffMode {
    var title: String {
        switch self {
        case .diff: String(localized: "diff.mode.diff", defaultValue: "Inline diff", bundle: .module, comment: "Diff mode: only the hunks, removed lines above added ones")
        case .sideBySide: String(localized: "diff.mode.sideBySide", defaultValue: "Side by side", bundle: .module, comment: "Diff mode: only the hunks, the old version left and the new one right")
        case .file: String(localized: "diff.mode.file", defaultValue: "Whole file", bundle: .module, comment: "Diff mode: the whole file with the changes in place")
        }
    }
}

extension ImageDiffMode {
    var title: String {
        switch self {
        case .sideBySide: String(localized: "diff.image.mode.sideBySide", defaultValue: "Side by side", bundle: .module, comment: "Image diff mode: old and new image next to each other")
        case .swipe: String(localized: "diff.image.mode.swipe", defaultValue: "Swipe", bundle: .module, comment: "Image diff mode: a draggable line shows the old image on one side and the new on the other")
        case .onionSkin: String(localized: "diff.image.mode.onionSkin", defaultValue: "Onion skin", bundle: .module, comment: "Image diff mode: the new image over the old with adjustable opacity")
        case .text: String(localized: "diff.image.mode.text", defaultValue: "Text", bundle: .module, comment: "Image diff mode for SVG: the source as a text diff")
        }
    }
}
