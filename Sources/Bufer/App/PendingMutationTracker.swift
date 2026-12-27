import Foundation

/// Tracks in-flight main-actor user mutations so app termination can wait for queued
/// history writes before flushing the store.
@MainActor
final class PendingMutationTracker {
    private var activeCount = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    var isIdle: Bool {
        activeCount == 0
    }

    func begin() {
        activeCount += 1
    }

    func end() {
        precondition(activeCount > 0)
        activeCount -= 1
        guard activeCount == 0, !idleWaiters.isEmpty else {
            return
        }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func waitUntilIdle() async {
        while activeCount > 0 {
            await withCheckedContinuation { continuation in
                if activeCount == 0 {
                    continuation.resume()
                } else {
                    idleWaiters.append(continuation)
                }
            }
        }
    }
}
