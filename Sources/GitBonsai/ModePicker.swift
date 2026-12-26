import AppKit

/// A choice between a few modes: all of them side by side as segments, or the current one in a drop-down where the segments have no room.
final class ModePicker: NSStackView {
    var onChange: ((Int) -> Void)?
    /// Both forms always hold the same modes and selection, so the owner can switch between them at any time.
    var isCollapsed = false {
        didSet {
            guard isCollapsed != oldValue else { return }
            segments.isHidden = isCollapsed
            dropDown.isHidden = !isCollapsed
        }
    }
    var expandedWidth: CGFloat { segments.fittingSize.width }
    var collapsedWidth: CGFloat { dropDown.fittingSize.width }
    let segments = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
    let dropDown = NSPopUpButton(frame: .zero, pullsDown: false)

    init(toolTip: String) {
        super.init(frame: .zero)
        orientation = .horizontal
        for control in [segments, dropDown] as [NSControl] {
            control.target = self
            control.toolTip = toolTip
            addArrangedSubview(control)
        }
        segments.action = #selector(chooseSegment(_:))
        dropDown.action = #selector(chooseItem(_:))
        dropDown.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ titles: [String], selected: Int) {
        if dropDown.itemTitles != titles {
            segments.segmentCount = titles.count
            for (index, title) in titles.enumerated() {
                segments.setLabel(title, forSegment: index)
                segments.setWidth(0, forSegment: index)
            }
            dropDown.removeAllItems()
            dropDown.addItems(withTitles: titles)
        }
        segments.selectedSegment = selected
        dropDown.selectItem(at: selected)
    }

    @objc private func chooseSegment(_ sender: Any?) { choose(segments.selectedSegment) }
    @objc private func chooseItem(_ sender: Any?) { choose(dropDown.indexOfSelectedItem) }

    private func choose(_ index: Int) {
        guard dropDown.itemTitles.indices.contains(index) else { return }
        segments.selectedSegment = index
        dropDown.selectItem(at: index)
        onChange?(index)
    }
}
