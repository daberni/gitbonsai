import Foundation
import System

/// How a changed image is compared: both side by side, a swipe line over both, or the new one faded over the old. A text image (SVG) can also show its source diff.
package enum ImageDiffMode: String, CaseIterable {
    case sideBySide
    case swipe
    case onionSkin
    case text

    /// The modes for an image; only a text image offers its text.
    package static func offered(includingText: Bool) -> [ImageDiffMode] {
        includingText ? allCases : allCases.filter { $0 != .text }
    }

    static let key = "imageDiffMode"
}

/// Which files are shown as images, by extension.
enum ImageFile {
    private static let raster: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "ico", "icns"]
    private static let vector: Set<String> = ["svg", "pdf"]

    static func isImage(_ path: String) -> Bool {
        let ext = FilePath(path).extension?.lowercased() ?? ""
        return raster.contains(ext) || vector.contains(ext)
    }
}
