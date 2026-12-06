import Foundation

public enum TokenStoreError: Error {
    case failed
}

public protocol TokenStoring: Sendable {
    func readToken() throws -> String
    func writeToken(_ token: String) throws
    func deleteToken() throws
}

public final class MemoryTokenStore: TokenStoring, @unchecked Sendable {
    public var shouldFail = false
    private var token = ""

    public init() {}

    public func readToken() throws -> String {
        if shouldFail {
            throw TokenStoreError.failed
        }
        return token
    }

    public func writeToken(_ token: String) throws {
        if token.isEmpty {
            try deleteToken()
            return
        }
        if shouldFail {
            throw TokenStoreError.failed
        }
        self.token = token
    }

    public func deleteToken() throws {
        if shouldFail {
            throw TokenStoreError.failed
        }
        token = ""
    }
}

public struct SettingsEditor {
    public var token: String
    public var message: String?

    public init(token: String, message: String?) {
        self.token = token
        self.message = message
    }

    public mutating func load(from store: any TokenStoring) {
        do {
            token = try store.readToken()
            message = nil
        } catch {
            message = Copy.keychainReadFailed
        }
    }

    public mutating func save(to store: any TokenStoring) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try store.deleteToken()
            } else {
                try store.writeToken(trimmed)
            }
            token = trimmed
            message = nil
        } catch {
            message = Copy.keychainFailed
        }
    }
}
