import GitBonsaiCore
import AppKit
import GitEngine

/// Asks before "Delete everywhere": every ref it would delete as a row with a checkbox, its pill, its commit and whether its commits exist nowhere else, then the git commands of the checked rows. A worktree that has the branch checked out is listed too; it goes with the local branch.
@MainActor
final class BranchDeletionSheet: NSObject {
    private typealias M = Theme.Confirmation
    private let deletion: BranchDeletion
    private let worktree: Worktree?
    private let dialog = DialogSheet(title: RefString(LocalizedStringResource("branch.deleteBranches.title", defaultValue: "Delete Branches", bundle: .module)))
    private var boxes: [Checkbox] = []
    private let commands = NSTextField(wrappingLabelWithString: "")

    private init(_ deletion: BranchDeletion, worktree: Worktree?) {
        self.deletion = deletion
        self.worktree = worktree
        super.init()
        dialog.addButton(String(localized: "common.delete", defaultValue: "Delete", bundle: .module), isDestructive: true)
        dialog.addButton(String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
        dialog.addContent(body())
    }

    /// The checked refs, or nil when cancelled.
    static func ask(_ deletion: BranchDeletion, with worktree: Worktree?, on window: NSWindow) async -> [BranchDeletion.Target]? {
        let sheet = BranchDeletionSheet(deletion, worktree: worktree)
        guard await sheet.dialog.run(on: window) == 0 else { return nil }
        return sheet.checked
    }

    private var checked: [BranchDeletion.Target] {
        zip(deletion.targets, boxes).filter { $0.1.isOn }.map(\.0)
    }

    private var unmergedText: String { String(localized: "branch.deleteBranches.unmerged", defaultValue: "unmerged", bundle: .module, comment: "Badge of a ref whose commits are on no other branch.") }

    private func body() -> NSView {
        let width = M.wideWidth
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.rowSpacing
        for target in deletion.targets {
            let box = Checkbox("")
            box.target = self
            box.action = #selector(toggled)
            box.isOn = true
            box.setAccessibilityLabel(target.ref.shortName)
            boxes.append(box)
            let pill = RefPillView(target.ref.shortName, kind: target.isRemote ? .remoteBranch : .branch, font: Theme.body)
            let sha = NSTextField(labelWithString: target.commit.short)
            sha.font = Theme.monoSmall
            sha.textColor = Theme.inkMuted
            sha.toolTip = target.commit.rawValue
            var views: [NSView] = [box, pill, sha]
            if target.isUnmerged {
                let badge = NSTextField(labelWithString: unmergedText)
                badge.font = Theme.caption
                badge.textColor = Theme.persimmon
                badge.toolTip = String(localized: "branch.deleteBranches.unmergedToolTip", defaultValue: "Has commits that no other branch or tag contains", bundle: .module)
                views.append(badge)
            }
            let fixed = box.fittingSize.width + sha.fittingSize.width + (target.isUnmerged ? views[3].fittingSize.width : 0) + CGFloat(views.count - 1) * M.rowSpacing
            let size = pill.fit(width: width - fixed)
            pill.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([pill.widthAnchor.constraint(equalToConstant: size.width), pill.heightAnchor.constraint(equalToConstant: size.height)])
            let row = NSStackView(views: views)
            row.spacing = M.rowSpacing
            row.alignment = .centerY
            stack.addArrangedSubview(row)
        }
        if let worktree {
            let pill = RefPillView(worktree.pill.text, kind: .worktree, font: Theme.body)
            let note = NSTextField(labelWithString: String(localized: "branch.deleteBranches.worktreeNote", defaultValue: "is removed with the local Branch", bundle: .module, comment: "Follows the pill of the worktree that has the branch checked out."))
            note.font = Theme.caption
            note.textColor = Theme.inkMuted
            let size = pill.fit(width: width - note.fittingSize.width - M.rowSpacing)
            pill.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([pill.widthAnchor.constraint(equalToConstant: size.width), pill.heightAnchor.constraint(equalToConstant: size.height)])
            let row = NSStackView(views: [pill, note])
            row.spacing = M.rowSpacing
            row.alignment = .centerY
            stack.addArrangedSubview(row)
        }
        stack.setCustomSpacing(M.spacing, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 1])
        commands.font = Theme.monoSmall
        commands.textColor = Theme.inkMuted
        commands.preferredMaxLayoutWidth = width
        commands.isSelectable = true
        stack.addArrangedSubview(commands)
        showCommands()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.frame.size = stack.fittingSize
        stack.translatesAutoresizingMaskIntoConstraints = true
        return stack
    }

    private func showCommands() {
        let removesWorktree = worktree != nil && checked.contains { !$0.isRemote }
        let worktreeCommand = removesWorktree ? worktree.map { ["git worktree remove \($0.path.string)"] } ?? [] : []
        commands.stringValue = (worktreeCommand + checked.map(\.commandLine)).joined(separator: "\n")
        dialog.buttons.first?.isEnabled = !checked.isEmpty
    }

    @objc private func toggled() {
        showCommands()
    }
}
