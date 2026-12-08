import Foundation

public actor SyncEventBroadcaster {
    private var continuations: [UUID: AsyncStream<Int64>.Continuation] = [:]

    public init() {}

    public var subscriberCount: Int {
        continuations.count
    }

    public func subscribe() -> AsyncStream<Int64> {
        let id = UUID()
        return AsyncStream<Int64>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeSubscriber(id: id)
                }
            }
        }
    }

    public func broadcast(revision: Int64) {
        for continuation in continuations.values {
            continuation.yield(revision)
        }
    }

    public func finishAll() {
        let active = continuations.values
        continuations.removeAll()
        for continuation in active {
            continuation.finish()
        }
    }

    private func removeSubscriber(id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
