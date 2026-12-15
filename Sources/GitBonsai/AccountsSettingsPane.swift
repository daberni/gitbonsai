import Hosting
import SwiftUI

/// Accounts: one section per hosting service, to sign in with a code entered in the browser, see who is signed in and sign out. Tokens stay in the Keychain.
struct AccountsSettingsPane: View {
    @Environment(AccountsModel.self) private var model

    var body: some View {
        ForEach(model.services, id: \.self) { service in
            AccountsSection(service: service)
        }
    }
}

private struct AccountsSection: View {
    let service: HostingService
    @Environment(AccountsModel.self) private var model

    var body: some View {
        let entries = model.entries(on: service)
        Section {
            if entries.isEmpty {
                Text(LocalizedStringResource("settings.accounts.none", defaultValue: "No account signed in.", bundle: .module, comment: "Accounts section of a service without any account."))
                    .foregroundStyle(.inkMuted)
            }
            ForEach(entries) { entry in
                LabeledContent {
                    Button {
                        model.signOut(entry.account)
                    } label: {
                        Text(LocalizedStringResource("settings.accounts.signOut", defaultValue: "Sign Out", bundle: .module, comment: "Removes the account and its token from the Keychain."))
                    }
                    .accessibilityIdentifier("settings.accounts.signOut.\(entry.account.id)")
                } label: {
                    HStack(spacing: Theme.Settings.columnSpacing) {
                        if let avatar = model.avatars[entry.id] {
                            Image(nsImage: avatar.image(size: Theme.Settings.accountAvatar, font: Theme.Settings.accountAvatarFont))
                                .overlay(Circle().strokeBorder(Color(nsColor: Theme.hairline), lineWidth: Theme.Stroke.hairline))
                                .accessibilityIdentifier("settings.accounts.avatar.\(entry.account.id)")
                        }
                        VStack(alignment: .leading) {
                            Text(verbatim: entry.account.login)
                            Text(Self.stateText(entry.state, service))
                                .foregroundStyle(entry.needsSignIn ? .persimmon : .inkMuted)
                        }
                    }
                }
            }
            signInRow(needsAttention: entries.contains(where: \.needsSignIn))
        } header: {
            Text(service.title)
        } footer: {
            SettingsCaption(LocalizedStringResource("settings.accounts.caption", defaultValue: "Pull requests of the repository's remotes on this service show at their branches. A repository uses the account named like its owner, otherwise the first one signed in.", bundle: .module))
        }
    }

    @ViewBuilder private func signInRow(needsAttention: Bool) -> some View {
        let state = model.signIn.service == service ? model.signIn : .idle
        switch state {
        case .idle, .failed:
            LabeledContent {
                Button {
                    model.startSignIn(to: service)
                } label: {
                    Text(LocalizedStringResource("settings.accounts.signIn", defaultValue: "Sign In…", bundle: .module, comment: "Starts the sign-in to a hosting service."))
                }
                .accessibilityIdentifier("settings.accounts.signIn.\(service.host)")
            } label: {
                if case .failed(_, let failure) = state {
                    Text(Self.text(failure, service: service)).foregroundStyle(.persimmon)
                } else if needsAttention {
                    Text(LocalizedStringResource("settings.accounts.signInAgain", defaultValue: "Sign in again to see pull requests.", bundle: .module, comment: "Hint when an account's token stopped working."))
                }
            }
        case .starting:
            ProgressView().controlSize(.small)
        case .waiting(_, let authorization):
            LabeledContent {
                HStack(spacing: Theme.Settings.columnSpacing) {
                    Button {
                        model.cancelSignIn()
                    } label: {
                        Text(LocalizedStringResource("common.cancel", defaultValue: "Cancel", bundle: .module))
                    }
                    .accessibilityIdentifier("settings.accounts.cancel")
                    Button {
                        model.copyCodeAndOpenVerificationPage()
                    } label: {
                        Text(LocalizedStringResource("settings.accounts.openPage", defaultValue: "Copy Code and Open \(service.title)", bundle: .module, comment: "Copies the sign-in code and opens the service's page to enter it; the argument is the service, such as GitHub."))
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("settings.accounts.openPage")
                }
            } label: {
                Text(verbatim: authorization.userCode)
                    .font(.themeMonoSmall)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settings.accounts.code")
                Text(LocalizedStringResource("settings.accounts.enterCode", defaultValue: "Enter this code on \(service.title); GitBonsai waits for it.", bundle: .module, comment: "Explains the device code during sign-in; the argument is the service, such as GitHub."))
                    .foregroundStyle(.inkMuted)
            }
        }
    }

    private static func stateText(_ state: HostingAccounts.State, _ service: HostingService) -> LocalizedStringResource {
        switch state {
        case .signedIn: signedInText(service)
        case .expired: expiredText
        case .keychainRefused: keychainRefusedText
        }
    }

    private static let keychainRefusedText = LocalizedStringResource("settings.accounts.keychainRefused", defaultValue: "Keychain access denied: sign in again.", bundle: .module, comment: "An account whose token the Keychain does not give this build, typically one stored by an earlier build.")

    private static let expiredText = LocalizedStringResource("settings.accounts.expired", defaultValue: "Signed out by the service: sign in again.", bundle: .module, comment: "An account whose token its hosting service no longer accepts.")

    private static func signedInText(_ service: HostingService) -> LocalizedStringResource {
        LocalizedStringResource("settings.accounts.service", defaultValue: "Signed in on \(service.host)", bundle: .module, comment: "Below an account's name; the argument is the host, such as github.com.")
    }

    private static func text(_ failure: AccountsModel.Failure, service: HostingService) -> LocalizedStringResource {
        switch failure {
        case .notConfigured: LocalizedStringResource("settings.accounts.failure.notConfigured", defaultValue: "This build has no sign-in for \(service.title) set up.", bundle: .module, comment: "The app has no OAuth App for the service; the argument is the service, such as GitHub.")
        case .denied: LocalizedStringResource("settings.accounts.failure.denied", defaultValue: "The sign-in was declined on \(service.title).", bundle: .module)
        case .expired: LocalizedStringResource("settings.accounts.failure.expired", defaultValue: "The code expired. Start again.", bundle: .module)
        case .unreachable: LocalizedStringResource("settings.accounts.failure.unreachable", defaultValue: "\(service.title) could not be reached.", bundle: .module)
        case .keychain: LocalizedStringResource("settings.accounts.failure.keychain", defaultValue: "The Keychain did not store the account.", bundle: .module)
        }
    }
}

extension HostingService {
    /// The service's product name, shown as it is.
    var title: String {
        switch self {
        case .gitHub: "GitHub"
        }
    }
}
