import GitEngine

// Tests name objects, refs and revisions by literal; the app and the engine never build one from a literal except a revision expression.
extension ObjectID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

extension RefName: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}
