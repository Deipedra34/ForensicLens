import Foundation

/// A gate jobs can wait at, so a test controls exactly when they finish.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// Records what jobs did: the order they started in and how many ran at once.
actor Tracker {
    private(set) var started: [Int] = []
    private(set) var running = 0
    private(set) var maximumRunning = 0

    func begin(_ index: Int) {
        started.append(index)
        running += 1
        maximumRunning = max(maximumRunning, running)
    }

    func end() {
        running -= 1
    }
}

/// A clock a test sets by hand.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_000_000)) {
        current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}
