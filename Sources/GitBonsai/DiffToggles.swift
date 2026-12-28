import GitBonsaiCore
import AppKit

/// Settings of how text shows in a diff, one click away: segments that stay pressed while they are on.
final class DiffToggles: NSSegmentedControl {
    enum Toggle: CaseIterable {
        case invisibles
        case whitespace
        case wrapping
    }

    var onChange: ((Toggle, Bool) -> Void)?
    private let toggles = Toggle.allCases

    init() {
        super.init(frame: .zero)
        trackingMode = .selectAny
        target = self
        action = #selector(change(_:))
        setAccessibilityIdentifier("diff.toggles")
        segmentCount = toggles.count
        for (index, toggle) in toggles.enumerated() {
            let (image, title, command): (NSImage?, String, String?) = switch toggle {
            case .invisibles: (NSImage(systemSymbolName: "paragraphsign", accessibilityDescription: nil), String(localized: "diff.options.invisibles", defaultValue: "Show invisible characters", bundle: .module, comment: "Diff option: mark tabs, trailing spaces, line endings and characters without a glyph"), nil)
            case .whitespace: (NSImage.ignoreWhitespace.sized(Theme.Icon.regular), String(localized: "diff.options.ignoreWhitespace", defaultValue: "Ignore whitespace", bundle: .module, comment: "Diff option: leave out every whitespace difference, git diff -w"), "git diff -w --ignore-cr-at-eol")
            case .wrapping: (NSImage.wrapLines.sized(Theme.Icon.regular), String(localized: "command.wrapLines.title", defaultValue: "Wrap lines", bundle: .module), nil)
            }
            image?.accessibilityDescription = title
            setImage(image, forSegment: index)
            setToolTip([title, command].compactMap { $0 }.joined(separator: "\n"), forSegment: index)
            setSelected(false, forSegment: index)
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ options: DiffOptions, wrapsLines: Bool) {
        set(.invisibles, on: options.showsInvisibles)
        set(.whitespace, on: options.ignoresWhitespace)
        set(.wrapping, on: wrapsLines)
    }

    func set(_ toggle: Toggle, on isOn: Bool) {
        guard let index = toggles.firstIndex(of: toggle) else { return }
        setSelected(isOn, forSegment: index)
    }

    func setEnabled(_ isEnabled: Bool, for toggle: Toggle) {
        guard let index = toggles.firstIndex(of: toggle) else { return }
        setEnabled(isEnabled, forSegment: index)
    }

    @objc private func change(_ sender: Any?) {
        guard toggles.indices.contains(selectedSegment) else { return }
        onChange?(toggles[selectedSegment], isSelected(forSegment: selectedSegment))
    }
}

/// Previous and next hunk, through every file shown.
final class HunkSteps: NSSegmentedControl {
    var onStep: ((_ forward: Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        segmentCount = 2
        trackingMode = .momentary
        for (index, symbol, tip) in [(0, "chevron.up", String(localized: "diff.toolbar.previousHunk", defaultValue: "Previous Hunk", bundle: .module)), (1, "chevron.down", String(localized: "diff.toolbar.nextHunk", defaultValue: "Next Hunk", bundle: .module))] {
            setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: tip), forSegment: index)
            setToolTip(tip, forSegment: index)
        }
        target = self
        action = #selector(step(_:))
    }

    required init?(coder: NSCoder) { nil }

    @objc private func step(_ sender: Any?) { onStep?(selectedSegment == 1) }
}
