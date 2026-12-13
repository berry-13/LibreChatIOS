import Foundation
import LibreChatDomain
import LibreChatProtocol

/// FIFO admission for mutations that share one exact generation handle. The
/// repository owns a distinct lane for every conversation/epoch coordinate,
/// so a replacement generation can never inherit an older lane's operation.
actor SteeringControlLane {
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !occupied {
            occupied = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            occupied = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
