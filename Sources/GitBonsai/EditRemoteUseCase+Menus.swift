import Foundation
import GitBonsaiCore
import GitEngine

extension EditRemoteUseCase {
    func remoteMenuEntry(_ remote: Remote) -> MenuEntry {
        var entry = MenuEntry(LocalizedStringResource("sidebar.remote.menu.edit", defaultValue: "Edit Remote…", bundle: .module)) { [weak self] in self?.edit(remote) }
        entry.toolTip = "git remote rename / git remote set-url"
        return entry
    }
}
