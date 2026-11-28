import Foundation

/// A text encoding git does not read as text: UTF-16 and UTF-32 contain NUL bytes, so git calls such files binary.
public enum WideTextEncoding: Sendable, Hashable {
    case utf16LE(bom: Bool)
    case utf16BE(bom: Bool)
    case utf32LE
    case utf32BE

    public var name: String {
        switch self {
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .utf32LE: "UTF-32 LE"
        case .utf32BE: "UTF-32 BE"
        }
    }

    /// The value for `working-tree-encoding` in `.gitattributes` that lets git store the file as UTF-8 and diff it as text.
    public var workingTreeEncoding: String {
        switch self {
        case .utf16LE(let bom): bom ? "UTF-16LE-BOM" : "UTF-16LE"
        case .utf16BE(let bom): bom ? "UTF-16BE-BOM" : "UTF-16BE"
        case .utf32LE: "UTF-32LE"
        case .utf32BE: "UTF-32BE"
        }
    }

    /// Recognises the encoding by its byte order mark, or for UTF-16 without one by ASCII text whose every other byte is NUL.
    public static func detect(_ data: Data) -> WideTextEncoding? {
        let bytes = [UInt8](data.prefix(4096))
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) { return .utf32LE }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) { return .utf32BE }
        if bytes.starts(with: [0xFF, 0xFE]) { return .utf16LE(bom: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return .utf16BE(bom: true) }
        let pairs = bytes.count / 2
        guard pairs >= 2 else { return nil }
        let evens = stride(from: 0, to: pairs * 2, by: 2).map { bytes[$0] }
        let odds = stride(from: 1, to: pairs * 2, by: 2).map { bytes[$0] }
        func isText(_ byte: UInt8) -> Bool { byte == 0x09 || byte == 0x0A || byte == 0x0D || (0x20..<0x7F).contains(byte) }
        // Mostly ASCII text on one side and NUL on the other; a few non-Latin characters may break the pattern.
        let threshold = pairs * 9 / 10
        if odds.filter({ $0 == 0 }).count >= threshold, evens.filter(isText).count >= threshold { return .utf16LE(bom: false) }
        if evens.filter({ $0 == 0 }).count >= threshold, odds.filter(isText).count >= threshold { return .utf16BE(bom: false) }
        return nil
    }
}
