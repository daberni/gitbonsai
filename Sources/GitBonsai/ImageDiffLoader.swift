import AppKit
import GitEngine

/// One decoded side of an image change.
struct ImagePreview {
    let image: NSImage
    /// Pixel dimensions of a bitmap; nil for a vector image (SVG, PDF), whose size is in points.
    let pixelSize: CGSize?
    let byteCount: Int

    var size: CGSize { pixelSize ?? image.size }
}

/// What one side of an image change shows.
enum ImageSideState {
    /// The file does not exist on this side: added or deleted.
    case absent
    /// Larger than what loads on its own; loads on a click.
    case tooLarge(byteCount: Int)
    case image(ImagePreview)
    /// git has the content, but it is no image macOS can decode.
    case unreadable(byteCount: Int?)
}

/// Both sides of an image change, or the LFS note when the repository holds only pointers.
enum ImageDiffContent {
    case images(old: ImageSideState, new: ImageSideState, offersText: Bool)
    /// A side is a Git LFS pointer: the text diff stays, with this note above it.
    case lfsPointer
}

/// Decodes both sides of a changed image that `DiffViewModel` read.
enum ImageDiffLoader {
    static func content(of sides: DiffViewModel.ImageSides, diff: FileDiff) -> ImageDiffContent? {
        guard case .sides(let old, let new) = sides else { return .lfsPointer }
        let (oldState, newState) = (state(of: old), state(of: new))
        // A text diff exists only for text images such as SVG; a binary diff has none to offer.
        guard diff.isBinary || oldState.isImage || newState.isImage else { return nil }
        return .images(old: oldState, new: newState, offersText: !diff.isBinary)
    }

    private static func state(of side: DiffViewModel.ImageSide) -> ImageSideState {
        switch side {
        case .absent: .absent
        case .tooLarge(let byteCount): .tooLarge(byteCount: byteCount)
        case .unreadable(let byteCount): .unreadable(byteCount: byteCount)
        case .data(let data): decode(data)
        }
    }

    /// NSImage decodes every format the image diff offers, PDF as its first page.
    private static func decode(_ data: Data) -> ImageSideState {
        guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else { return .unreadable(byteCount: data.count) }
        let bitmap = image.representations.first as? NSBitmapImageRep
        let pixelSize = bitmap.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        return .image(ImagePreview(image: image, pixelSize: pixelSize, byteCount: data.count))
    }
}

private extension ImageSideState {
    var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}
