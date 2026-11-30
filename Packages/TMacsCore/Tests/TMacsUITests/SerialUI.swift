import Testing

/// Every UI test touches process-wide state (the key window, `Preferences`/`Theme`), so tests that use it must not
/// overlap even when they live in different suites. Apply `.serialUI` to such a suite.
actor UIGate {
    static let shared = UIGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

struct SerialUI: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await function(); return }
        await UIGate.shared.acquire()
        do { try await function() } catch { await UIGate.shared.release(); throw error }
        await UIGate.shared.release()
    }
}

extension Trait where Self == SerialUI {
    static var serialUI: Self { SerialUI() }
}
