import Foundation
import GitEngine
import TextViewerModel

/// Why a file could not be edited or saved, in the app's words; no git command is involved.
extension WorkingTreeFileError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAFile: String(localized: "files.editor.error.notAFile", defaultValue: "It is a symbolic link, a folder or a submodule.", bundle: .module)
        // The user is asked whether to overwrite the file instead.
        case .changedOnDisk: nil
        }
    }
}

extension EditableText.Failure: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notEditable: String(localized: "files.editor.error.notEditable", defaultValue: "It is not text, or holds characters that saving would change.", bundle: .module)
        case .notInEncoding: String(localized: "files.editor.error.notInEncoding", defaultValue: "The text has characters that the file’s encoding does not know.", bundle: .module)
        }
    }
}
