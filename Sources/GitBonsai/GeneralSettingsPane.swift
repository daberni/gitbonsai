import GitBonsaiCore
import GitEngine
import SwiftUI

/// General: the color scheme, the folders the empty tab suggests repositories from, the order of the history, the layout of the file lists, the interface language, applied on the next launch, the automatic update check of a release build, and the license.
struct GeneralSettingsPane: View {
    @Environment(SettingsModel.self) private var model

    var body: some View {
        @Bindable var model = model
        AppearanceSettingsSection()
        SettingsFolderList()
        Section {
            Picker(selection: $model.historyOrder) {
                ForEach(HistoryOrder.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            } label: {
                Text(LocalizedStringResource("settings.general.historyOrder.label", defaultValue: "History order", bundle: .module, comment: "Settings label of how the history sorts commits across branches."))
            }
            .accessibilityIdentifier("settings.general.historyOrder")
        } footer: {
            SettingsCaption(LocalizedStringResource("settings.general.historyOrder.caption", defaultValue: "Every order lists a commit above its parents.", bundle: .module))
        }
        Section {
            Picker(selection: $model.fileListLayout) {
                ForEach(AppSettings.FileListLayout.allCases, id: \.self) { layout in
                    Text(Self.title(layout)).tag(layout)
                }
            } label: {
                Text(LocalizedStringResource("settings.general.fileListLayout.label", defaultValue: "File lists", bundle: .module, comment: "Settings label of whether file lists show flat paths or a folder tree."))
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("settings.general.fileListLayout")
        }
        Section {
            Picker(selection: $model.language) {
                ForEach(AppSettings.Language.allCases, id: \.self) { language in
                    Text(Self.title(language)).tag(language)
                }
            } label: {
                Text(LocalizedStringResource("settings.general.language.label", defaultValue: "Language", bundle: .module, comment: "Settings label of the interface language choice."))
            }
        } footer: {
            SettingsCaption(LocalizedStringResource("settings.general.language.caption", defaultValue: "Takes effect the next time GitBonsai starts.", bundle: .module))
        }
        if model.offersUpdates {
            Section {
                Toggle(isOn: $model.automaticallyChecksForUpdates) {
                    Text(LocalizedStringResource("settings.general.updates.automatic", defaultValue: "Automatically check for updates", bundle: .module, comment: "Toggle for Sparkle's daily update check."))
                }
                .accessibilityIdentifier("settings.general.updates.automatic")
            } footer: {
                SettingsCaption(LocalizedStringResource("settings.general.updates.caption", defaultValue: "Checks once a day and asks before installing. GitBonsai › Check for Updates… checks now.", bundle: .module))
            }
        }
        LicenseSettingsSection()
    }

    private static func title(_ layout: AppSettings.FileListLayout) -> LocalizedStringResource {
        switch layout {
        case .flat: LocalizedStringResource("settings.general.fileListLayout.flat", defaultValue: "Paths", bundle: .module, comment: "File list layout: one full path per row.")
        case .tree: LocalizedStringResource("settings.general.fileListLayout.tree", defaultValue: "Folder tree", bundle: .module, comment: "File list layout: files grouped in collapsible folders.")
        }
    }

    /// Each language is named in itself, so it can be found whatever the interface shows now.
    private static func title(_ language: AppSettings.Language) -> LocalizedStringResource {
        switch language {
        case .system: LocalizedStringResource("settings.general.language.system", defaultValue: "System Language", bundle: .module, comment: "Interface language that follows the system's language order.")
        case .de: .verbatim("Deutsch")
        case .en: .verbatim("English")
        }
    }
}
