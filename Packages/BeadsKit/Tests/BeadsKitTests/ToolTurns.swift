import Foundation
import Testing

/// For suites that run `bd` or `dolt`: only a few of their tests run at once, counted over all these suites.
///
/// `bd init` takes seconds and slows down when others run next to it. On GitHub's runner, with few cores, a dozen at once
/// took longer than the 60 s that the app gives a `bd` command. A test waits here before it starts, so its own time limits
/// don't run meanwhile.
struct ToolTurns: SuiteTrait, TestTrait, TestScoping {
    /// Each test of the suite waits on its own, not the suite as a whole.
    let isRecursive = true

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Turns.shared.take()
        let result: Result<Void, any Error>
        do { result = .success(try await function()) } catch { result = .failure(error) }
        await Turns.shared.give()
        try result.get()
    }
}

extension Trait where Self == ToolTurns {
    static var toolTurns: Self { Self() }
}

/// Suspends instead of blocking: with a one-thread concurrency pool, as in CI, a blocked thread would stop all tests.
private actor Turns {
    /// `BEADS_IT_TURNS` sets another number, for example that of a smaller Mac.
    static let shared = Turns(ProcessInfo.processInfo.environment["BEADS_IT_TURNS"].flatMap(Int.init)
        ?? max(2, ProcessInfo.processInfo.activeProcessorCount / 4))

    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = max(1, count) }

    func take() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func give() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}
