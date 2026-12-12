import AppKit
import GitEngine
import Hosting

/// The picture of a remote's or an account's owner on its hosting service, or the generated stand-in when there is none.
struct OwnerAvatar: Hashable {
    /// The owner's login, else the remote's name: seeds the stand-in and gives its initial.
    let name: String
    var image: NSImage?
    var fallback: AvatarFallbackStyle

    /// Draws into the circle `rect`, on a ground of its own so it covers what it overlaps.
    @MainActor
    func draw(in rect: CGRect, font: NSFont, context: CGContext) {
        context.saveGState()
        context.addEllipse(in: rect)
        context.clip()
        if let image {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            context.setFillColor(Theme.surface1.cgColor)
            context.fill(rect)
            AvatarFallbackDrawing.draw(email: name, initials: String(name.prefix(1)).uppercased(), style: fallback, font: font, in: rect, ring: 0, context: context)
        }
        context.restoreGState()
    }

    /// The same, as an image of `size` for SwiftUI.
    @MainActor
    func image(size: CGFloat, font: NSFont) -> NSImage {
        NSImage(size: CGSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, font: font, context: context)
            return true
        }
    }
}

extension AvatarStore {
    /// The owner of `remote` on GitHub, from its URL as configured among `remotes`; a remote elsewhere or without URL gets the stand-in seeded by its name.
    func ownerAvatar(of remote: Remote, among remotes: [Remote]) -> OwnerAvatar {
        let url = remotes.first { $0 == remote }?.url ?? remote.url
        let repository = url.flatMap(HostedRepository.init(remoteURL:))
        return OwnerAvatar(name: repository?.owner ?? remote.name, image: repository.flatMap { image(owner: $0.owner, on: $0.host) }, fallback: fallbackStyle)
    }

    /// A signed-in account's own picture.
    func ownerAvatar(of account: HostingAccount) -> OwnerAvatar {
        OwnerAvatar(name: account.login, image: image(owner: account.login, on: account.service), fallback: fallbackStyle)
    }
}
