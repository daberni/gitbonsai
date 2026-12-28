import GitBonsaiCore
import AppKit
import GitEngine

/// Places toolbar, sidebar, history, detail panel and status bar.
extension RepositoryViewController {
    // MARK: Layout

    func layout() {
        // The panels' glass shadows fall onto the toolbar and the status bar, so the split view lies above the toolbar, and the status bar above it draws only its texts.
        view.addConstrainedSubviews([toolbar, split, statusBar])
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: Theme.Window.toolbar),
            split.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        toast.install(in: view, above: statusBar, centredOn: historyPane)
    }

    func showPanelToggles() {
        toolbar.showPanels(sidebar: split.showsSidebar, detail: split.showsDetail)
    }
}
