import AppKit
import GitEngine
import Hosting

/// The pull requests of the branches at the shown commit, a button each under the people that opens it in the browser.
extension DetailView {

    func addPullRequests(of commit: ObjectName) {
        let block = NSStackView()
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = Theme.PullRequest.Button.spacing
        block.setAccessibilityIdentifier("detail.commit.pullRequests")
        pullRequestBlock = (commit, block)
        add(block)
        fillPullRequests()
    }

    /// The pull requests changed: the shown commit's lines follow without the rest of the panel moving.
    func pullRequestsChanged() {
        fillPullRequests()
    }

    private func fillPullRequests() {
        guard let (commit, block) = pullRequestBlock else { return }
        block.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let pullRequests = pullRequestsAt?(commit) ?? []
        pullRequestTargets = pullRequests.map(\.url)
        for (index, pullRequest) in pullRequests.enumerated() {
            block.addArrangedSubview(row(pullRequest, index: index))
        }
        block.isHidden = pullRequests.isEmpty
    }

    /// A bordered button that opens the pull request: state glyph, number and title; the state itself is in the tooltip.
    private func row(_ pullRequest: PullRequest, index: Int) -> NSView {
        typealias B = Theme.PullRequest.Button
        let button = NSButton(title: "", target: self, action: #selector(openPullRequest(_:)))
        button.tag = index
        button.bezelStyle = .push
        button.controlSize = .large
        button.image = pullRequest.state.image(size: B.glyph, ground: Theme.surface0, gap: Theme.Detail.spacing)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.attributedTitle = NSAttributedString(string: "\(pullRequest.reference) \(pullRequest.title)", attributes: [.font: Theme.body, .foregroundColor: Theme.ink])
        button.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The glyph and its dot show the state; the tooltip names it.
        button.toolTip = String(localized: "detail.pullRequest.openToolTip", defaultValue: "\(pullRequest.state.title) · Open the pull request in the browser", bundle: .module, comment: "Tooltip of a pull request button in the detail panel; the argument is the state, such as Checks failed.")
        button.setAccessibilityIdentifier("detail.pullRequest.\(pullRequest.number)")
        return button
    }

    @objc private func openPullRequest(_ sender: NSButton) {
        guard sender.tag < pullRequestTargets.count else { return }
        NSWorkspace.shared.open(pullRequestTargets[sender.tag])
    }
}
