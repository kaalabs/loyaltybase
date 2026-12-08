import Foundation

public enum SyncStreamEvent: Equatable, Sendable {
    case revision(Int64)
    case revoked
}

public actor SyncEventBroadcaster {
    private struct Subscriber {
        let deviceID: UUID?
        let continuation: AsyncStream<SyncStreamEvent>.Continuation
    }

    private var subscribers: [UUID: Subscriber] = [:]

    public init() {}

    public var subscriberCount: Int {
        subscribers.count
    }

    public func subscribe(deviceID: UUID? = nil) -> AsyncStream<SyncStreamEvent> {
        let id = UUID()
        return AsyncStream<SyncStreamEvent>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            subscribers[id] = Subscriber(deviceID: deviceID, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeSubscriber(id: id)
                }
            }
        }
    }

    public func broadcast(revision: Int64) {
        for subscriber in subscribers.values {
            subscriber.continuation.yield(.revision(revision))
        }
    }

    public func revokeDevice(id deviceID: UUID) {
        let matchingIDs = subscribers.compactMap { key, subscriber in
            subscriber.deviceID == deviceID ? key : nil
        }
        for key in matchingIDs {
            if let subscriber = subscribers.removeValue(forKey: key) {
                subscriber.continuation.yield(.revoked)
                subscriber.continuation.finish()
            }
        }
    }

    public func finishAll() {
        let active = subscribers.values
        subscribers.removeAll()
        for subscriber in active {
            subscriber.continuation.finish()
        }
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
