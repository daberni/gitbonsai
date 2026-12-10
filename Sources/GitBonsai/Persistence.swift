import Foundation

/// The defaults domain the app keeps its preferences, layouts and session state in.
struct Persistence {
    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }
}
