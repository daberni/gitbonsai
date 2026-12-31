import CryptoKit
import Foundation

/// What a generated stand-in for a missing avatar is drawn from: the same address always gives the same tint, in every repository.
public struct AvatarFallback: Sendable, Equatable {
    /// Picks one of the caller's palette colours.
    public let tint: Int

    /// `email` is normalized first, so case and surrounding spaces do not change the result; text that is no address still gets a stable result.
    public init(email: String, palette: Int) {
        let address = AvatarPlan.normalized(email) ?? email
        let hash = Array(SHA256.hash(data: Data(address.utf8)))
        tint = palette > 0 ? Int(hash[0]) % palette : 0
    }
}
