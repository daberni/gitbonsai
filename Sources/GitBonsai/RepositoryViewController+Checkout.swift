import Foundation
import GitBonsaiCore
import GitEngine

/// How a checkout that did not go through cleanly is told in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: CheckoutDelegate {
    func checkoutDidFail(_ error: Error, fastForwarding branch: Ref, to upstream: Ref) {
        prompter.report(error, title: LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module))
    }

    func checkoutDidFail(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.checkout.switchFailed", defaultValue: "Switch failed", bundle: .module))
    }
}
