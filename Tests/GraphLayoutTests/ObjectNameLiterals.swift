import GitEngine

// Tests name objects, refs and remotes by literal.
extension ObjectName: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

// A ref literal is a full name; a short one such as "main" would silently name another ref, so it stops the test.
extension Ref: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        guard let ref = Ref(value) else { preconditionFailure("a ref literal is a full name such as refs/heads/main, not \(value)") }
        self = ref
    }
}

extension RemoteName: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}
