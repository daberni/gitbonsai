import AppKit
import GitEngine

/// The app's monochrome icons as template images: SF Symbols for the generic ones, SVG files of the app's own in `Resources/Icons` for the rest (docs/design/icons/README.md).
/// Each is one image shared by the whole app and made on first use; change its size or description only on the copy `sized(_:description:)` returns.
extension NSImage {
    static let arrowDown = symbol("arrow.down")
    static let arrowDownCircle = symbol("arrow.down.circle")
    static let arrowDownDoc = symbol("arrow.down.doc")
    static let arrowLeftArrowRight = symbol("arrow.left.arrow.right")
    static let arrowRightCircle = symbol("arrow.right.circle")
    static let arrowUp = symbol("arrow.up")
    static let arrowUpCircle = symbol("arrow.up.circle")
    static let arrowUpDoc = symbol("arrow.up.doc")
    static let arrowUpForwardApp = symbol("arrow.up.forward.app")
    static let arrowUturnBackward = symbol("arrow.uturn.backward")
    static let blame = symbol("person.text.rectangle")
    static let branch = symbol("arrow.triangle.branch")
    static let check = symbol("checkmark")
    static let chevronDown = symbol("chevron.down")
    static let chevronLeft = symbol("chevron.left")
    static let chevronRight = symbol("chevron.right")
    static let chevronUp = symbol("chevron.up")
    static let clock = symbol("clock.arrow.circlepath")
    static let cloud = symbol("cloud")
    static let code = symbol("chevron.left.forwardslash.chevron.right")
    static let copy = symbol("doc.on.doc")
    static let document = symbol("doc")
    static let folder = symbol("folder")
    static let folderNew = symbol("folder.badge.plus")
    static let forward = symbol("forward")
    static let gearshape = symbol("gearshape")
    static let listFlat = symbol("list.bullet")
    static let listTree = symbol("list.bullet.indent")
    static let lock = symbol("lock")
    static let magnifyingGlass = symbol("magnifyingglass")
    static let merge = symbol("arrow.triangle.merge")
    static let minus = symbol("minus")
    static let play = symbol("play")
    static let plus = symbol("plus")
    static let plusMinus = symbol("plusminus")
    static let sidebarLeft = symbol("sidebar.left")
    static let sidebarRight = symbol("sidebar.right")
    static let statusBar = symbol("inset.filled.bottomthird.rectangle")
    static let square = symbol("square")
    static let squareOnSquare = symbol("square.on.square")
    static let staged = symbol("checkmark.circle")
    static let star = symbol("star")
    static let starFill = symbol("star.fill")
    static let tag = symbol("tag")
    static let terminal = symbol("apple.terminal")
    static let threeColumns = symbol("rectangle.split.3x1")
    static let trash = symbol("trash")
    static let warning = symbol("exclamationmark.triangle.fill")
    static let xmark = symbol("xmark")

    static let bonsaiDetached = icon("bonsai-detached")
    static let bonsaiLinked = icon("bonsai-linked")
    static let bonsaiLocked = icon("bonsai-locked")
    static let bonsaiMain = icon("bonsai-main")
    static let bonsaiPrunable = icon("bonsai-prunable")
    static let ignoreWhitespace = icon("ignore-whitespace")
    static let laptop = icon("laptop")
    static let pencil = icon("pencil")
    static let pullRequestClosed = icon("pull-request-closed")
    static let pullRequestDraft = icon("pull-request-draft")
    static let pullRequestMerged = icon("pull-request-merged")
    static let pullRequestOpen = icon("pull-request-open")
    static let stashBowl = icon("stash-bowl")
    static let wrapLines = icon("wrap-lines")

    private static func symbol(_ name: String) -> NSImage {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { preconditionFailure("There is no SF Symbol \(name)") }
        return image
    }

    private static func icon(_ name: String) -> NSImage {
        guard let url = Bundle.module.url(forResource: name, withExtension: "svg"), let image = NSImage(contentsOf: url) else { preconditionFailure("The resource bundle has no icon \(name).svg") }
        // Drawing only ever shrinks an image to its box, so the files' 24 points would be too small for the welcome window's mark.
        image.size = NSSize(width: 48, height: 48)
        image.isTemplate = true
        return image
    }

    /// Where a local branch stands: checked out in a worktree, or only local.
    static func localBranch(checkedOutIn worktree: Worktree?) -> NSImage {
        worktree?.icon ?? .laptop
    }

    // MARK: Size and color

    /// SF Symbols carry their own padding; at this share of the box they match the app's own icons in weight.
    private static let symbolScale: CGFloat = 0.78

    /// A square copy for a control, which tints it itself; a symbol keeps its padding in it.
    func sized(_ box: CGFloat, description: String? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: box, height: box), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            self.draw(in: rect, tint: .black, context: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// Draws the image centred in `rect` for a view that paints itself (flipped coordinates). A template image takes `tint`, which AppKit applies only in controls; any other, such as an app's icon, keeps its colors.
    func draw(in rect: CGRect, tint: NSColor, context: CGContext) {
        guard isTemplate else { return drawUpright(in: rect) }
        // The system fits a symbol's size and strokes to whole points for each point size; scaling one image would lose that. An SVG has no configurations and stays as it is.
        let image = withSymbolConfiguration(SymbolConfiguration(pointSize: rect.height * Self.symbolScale, weight: .medium)) ?? self
        let scale = min(rect.width / image.size.width, rect.height / image.size.height, 1)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // The system draws an SVG through a bitmap of its size in pixels and would blur it between pixels.
        var pixels = context.convertToDeviceSpace(CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
        pixels.origin = CGPoint(x: pixels.minX.rounded(), y: pixels.minY.rounded())
        let box = context.convertToUserSpace(pixels)
        context.beginTransparencyLayer(in: box, auxiliaryInfo: nil)
        image.drawUpright(in: box)
        context.setBlendMode(.sourceIn)
        context.setFillColor(tint.cgColor)
        context.fill(box)
        context.endTransparencyLayer()
    }

    private func drawUpright(in rect: CGRect) {
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

extension Worktree {
    /// A worktree by its state: prunable and locked first, since they ask for attention, then detached, main and linked.
    var icon: NSImage {
        if isPrunable { return .bonsaiPrunable }
        if isLocked { return .bonsaiLocked }
        if isDetached { return .bonsaiDetached }
        if isMain { return .bonsaiMain }
        return .bonsaiLinked
    }
}

extension RefKind {
    /// The icon of a pill in text; nil for a commit, which draws the graph's ring.
    var icon: NSImage? {
        switch self {
        case .branch: .laptop
        case .remoteBranch, .remote: .cloud
        case .tag: .tag
        case .path: .document
        case .worktree: .bonsaiLinked
        case .mainWorktree: .bonsaiMain
        case .stash: .stashBowl
        case .commit: nil
        }
    }
}
