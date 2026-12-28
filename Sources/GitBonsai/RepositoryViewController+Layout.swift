import GitBonsaiCore
import AppKit
import GitEngine

/// Places toolbar, sidebar, history, detail panel and status line.
extension RepositoryViewController {
    // MARK: Layout

    func layout() {
        let statusBar = BarView(edge: .top)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLabel)
        undo.button.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(undo.button)

        // The panels' glass shadows fall onto the toolbar and the status line, so the split view lies above both.
        view.addConstrainedSubviews([toolbar, statusBar, split])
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

    func showPanelToggles() {
        toolbar.showPanels(sidebar: split.showsSidebar, detail: split.showsDetail)
    }
}
