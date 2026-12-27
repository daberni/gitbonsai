import Foundation

/// A line for the `.gitignore` at the root of a working tree. Paths are relative to that root.
public enum IgnoreRule: Sendable, Hashable {
    /// Only what is at this path.
    case file(String)
    /// Every file with this extension, in any folder; the extension comes without its dot.
    case fileExtension(String)
    /// The folder at this path with everything in it.
    case folder(String)

    /// The rule as gitignore(5) reads it. The leading `/` ties a path to the root and keeps a name that starts with `#` or `!` from reading as a comment or an exception.
    public var pattern: String {
        switch self {
        case .file(let path): "/" + Self.escaped(path)
        case .fileExtension(let fileExtension): "*." + Self.escaped(fileExtension)
        case .folder(let path): "/" + Self.escaped(path.hasSuffix("/") ? path : path + "/")
        }
    }

    private static func escaped(_ name: String) -> String {
        var result = ""
        // By scalar: a combining mark after a special character would hide it inside one `Character`.
        for scalar in name.unicodeScalars {
            switch scalar {
            case "\\", "*", "?", "[":
                result += "\\\(scalar)"
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        // git drops trailing spaces unless the last one is escaped.
        return result.hasSuffix(" ") ? result.dropLast() + "\\ " : result
    }
}
