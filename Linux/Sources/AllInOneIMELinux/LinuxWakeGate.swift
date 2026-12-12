import Foundation

/// Closed, the wake closure, and claiming an answer, as one atomic decision
/// (`SessionBridge.gate`): `deliver` checks closed, queues, and claims the wake
/// in one hold of the condition, then calls the wake outside it (a wake may pump,
/// which takes the bridge's lock); `closeAndWait` marks closed, drops the wake,
/// and waits for every claimed wake to finish before returning, so the closure is
/// never called after the bridge is taken down. A close from inside a wake only
/// marks closed and returns: waiting there would deadlock two wakes that each
/// close (each waiting the other out), so the waiting is left to a closer that
/// is not itself a wake.
final class WakeGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var closed = false
    private var wakeClosure: (@Sendable () -> Void)?
    private var wakesInFlight: [Thread] = []

    var isClosed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closed
    }

    var wake: (@Sendable () -> Void)? {
        get {
            condition.lock()
            defer { condition.unlock() }
            return wakeClosure
        }
        set {
            condition.lock()
            if !closed { wakeClosure = newValue }
            condition.unlock()
        }
    }

    /// `queue` run and the wake claimed, atomically against `closeAndWait`;
    /// neither happens once closed. The wake itself is called after the claim,
    /// and the close waits it out.
    func deliver(_ queue: () -> Void) {
        condition.lock()
        guard !closed else { condition.unlock(); return }
        queue()
        let wake = wakeClosure
        if wake != nil { wakesInFlight.append(.current) }
        condition.unlock()
        guard let wake else { return }
        wake()
        condition.lock()
        if let index = wakesInFlight.firstIndex(of: .current) {
            wakesInFlight.remove(at: index)
        }
        condition.broadcast()
        condition.unlock()
    }

    func wakeOnly() { deliver {} }

    /// Closed from here on; true for the one caller that closed it. A closer
    /// that is not itself a wake waits out every wake claimed before the close,
    /// so on return no wake is running and none will be called; a closer inside
    /// a wake only marks closed and returns (see the type's note), and a later
    /// closer from outside still waits the remaining wakes out.
    func closeAndWait() -> Bool {
        condition.lock()
        let first = !closed
        closed = true
        wakeClosure = nil
        // Every outside closer waits the claimed wakes out, not only the
        // first (batch 7): a second close returning at once could take the
        // bridge down while the first close was still waiting a wake out.
        if !wakesInFlight.contains(where: { $0 === Thread.current }) {
            while !wakesInFlight.isEmpty {
                condition.wait()
            }
        }
        condition.unlock()
        return first
    }
}

