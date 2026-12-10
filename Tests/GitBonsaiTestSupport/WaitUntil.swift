import Foundation

private struct WaitTimeout: LocalizedError {
    let timeout: Duration
    let file: StaticString
    let line: UInt

    var errorDescription: String? { "Condition did not become true in \(timeout) at \(file):\(line)." }
}

/// Polls `condition` on the main actor until it holds; actions start their git work in tasks of their own.
@MainActor
package func waitUntil(timeout: Duration = .seconds(10), file: StaticString = #fileID, line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw WaitTimeout(timeout: timeout, file: file, line: line) }
        try await Task.sleep(for: .milliseconds(20))
    }
}
