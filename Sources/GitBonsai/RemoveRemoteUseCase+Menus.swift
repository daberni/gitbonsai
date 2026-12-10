import Foundation
import GitBonsaiCore
import GitEngine

extension RemoveRemoteUseCase {
    func remoteMenuEntry(_ remote: Remote) -> MenuEntry {
        var entry = MenuEntry(LocalizedStringResource("sidebar.remote.menu.remove", defaultValue: "Remove Remote", bundle: .module)) { [weak self] in self?.remove(remote) }
        entry.toolTip = "git remote remove \(remote)"
        return entry
    }
}
