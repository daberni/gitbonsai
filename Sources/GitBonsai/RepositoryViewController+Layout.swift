import GitBonsaiCore
import AppKit
import GitEngine

/// Places toolbar, sidebar, history, detail panel and status line.
extension RepositoryViewController {
    // MARK: Layout

    func layout() {
        // The banner of a rebase, cherry-pick or revert in progress sits above the history and takes no room while hidden.
        // The banner has nothing to scroll under the floating panels, so it keeps between them, background included; its slot spans the column and hides with it.
        let bannerSlot = NSView()
        let banner = operationBanner.view
        banner.translatesAutoresizingMaskIntoConstraints = false
        bannerSlot.addSubview(banner)
        bannerSlot.isHidden = banner.isHidden
        let bannerLeading = banner.leadingAnchor.constraint(equalTo: bannerSlot.leadingAnchor)
        let bannerTrailing = banner.trailingAnchor.constraint(equalTo: bannerSlot.trailingAnchor)
        // A hidden banner holds no width: its sides let go of the column, so its buttons cannot widen the window.
        let bannerSides = [bannerLeading, bannerTrailing]
        NSLayoutConstraint.activate(banner.isHidden ? [] : bannerSides)
        operationBanner.onVisibilityChange = { [weak bannerSlot] hidden in
            bannerSlot?.isHidden = hidden
            for side in bannerSides { side.isActive = !hidden }
        }
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: bannerSlot.topAnchor),
            banner.bottomAnchor.constraint(equalTo: bannerSlot.bottomAnchor),
        ])
        let historyColumn = NSStackView(views: [bannerSlot, historyPane])
        historyColumn.orientation = .vertical
        historyColumn.spacing = 0
        for part in [bannerSlot, historyPane] {
            part.leadingAnchor.constraint(equalTo: historyColumn.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: historyColumn.trailingAnchor).isActive = true
        }
        historyPane.setContentHuggingPriority(.defaultLow, for: .vertical)
        historyPane.show(history.view)
        // The commit form sits below the detail panel and only appears for the working directory.
        rightColumn = ColumnWithBottomBar(content: detail, bar: commitFormController.view)
        split = PanelSplitView(sidebar: GlassPanelView(content: sidebar, side: .leading), history: historyColumn, detail: GlassPanelView(content: rightColumn, side: .trailing))
        historyPane.spanning = [
            (history.view, { [weak self] insets in self?.history.columnsController.setInsets(leading: insets.leading, trailing: insets.trailing) }),
            (diff.view, { [weak self] insets in self?.diff.sideInsets = insets }),
        ]
        split.onVisibilityChange = { [weak self] in self?.showPanelToggles() }
        toolbar.onToggleSidebar = { [weak self] in self?.split.toggleSidebar() }
        toolbar.onToggleDetail = { [weak self] in self?.split.toggleDetail() }
        showPanelToggles()
        split.onHistoryInsets = { [weak self] leading, trailing in
            self?.historyPane.sideInsets = (leading, trailing)
            bannerLeading.constant = leading
            bannerTrailing.constant = -trailing
        }

        let statusBar = BarView(edge: .top)
        statusLabel.font = Theme.captionDigits
        statusLabel.textColor = Theme.inkMuted
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLabel)
        undo.button.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(undo.button)

        // The panels' glass shadows fall onto the toolbar and the status line, so the split view lies above both.
        for subview in [toolbar, statusBar, split] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: Theme.Window.toolbar),
            split.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: Theme.Window.statusBar),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: Theme.Space.m),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            undo.button.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: Theme.Space.s),
            undo.button.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -Theme.Space.m),
            undo.button.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])
        toast.install(in: view, above: historyPane)
    }

    private func showPanelToggles() {
        toolbar.showPanels(sidebar: split.showsSidebar, detail: split.showsDetail)
    }
}
