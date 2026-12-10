import AppKit

extension NSAlert {
    /// Sets the native alert text and puts any pill-bearing content in the accessory.
    func setConfirmation(_ title: RefString, names: RefString? = nil, info: RefString? = nil, stack: NSStackView? = nil) {
        let richTitle = title.containsNames
        let hasAccessoryText = richTitle || names != nil || info?.containsNames == true
        messageText = richTitle ? "" : title.plain
        informativeText = hasAccessoryText ? "" : info?.plain ?? ""
        accessoryView = stack
        guard hasAccessoryText else { return }

        let body = ConfirmationBody(names: names, info: info)
        if let stack {
            if richTitle { stack.addArrangedSubview(Self.confirmationHeading(title)) }
            if !body.subviews.isEmpty { stack.addArrangedSubview(body) }
        } else if richTitle {
            let content = NSStackView(views: [Self.confirmationHeading(title)])
            if !body.subviews.isEmpty { content.addArrangedSubview(body) }
            content.orientation = .vertical
            content.alignment = .leading
            content.spacing = Theme.Confirmation.spacing
            content.frame.size = content.fittingSize
            accessoryView = content
        } else {
            accessoryView = body
        }
    }

    private static func confirmationHeading(_ title: RefString) -> NSTextField {
        let heading = NSTextField(wrappingLabelWithString: "")
        heading.font = Theme.bodyStrong
        heading.preferredMaxLayoutWidth = Theme.Confirmation.width
        heading.setText(title)
        heading.setAccessibilityLabel(title.plain)
        heading.setAccessibilityIdentifier("confirmation.heading")
        return heading
    }
}
