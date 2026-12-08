import Foundation
import Security

public enum RandomTokenError: Error, Equatable, Sendable {
    case generationFailed(OSStatus)
}

public func generateRandomToken(byteCount: Int = 32) throws -> String {
    var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    guard status == errSecSuccess else {
        throw RandomTokenError.generationFailed(status)
    }
    return Data(bytes)
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

public func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count else {
        return false
    }
    var diff: UInt8 = 0
    for i in 0..<a.count {
        diff |= a[i] ^ b[i]
    }
    return diff == 0
}

public struct PairingSession: Equatable, Sendable {
    public var code: String
    public var createdAt: Date
    public var expiresAt: Date

    public init(code: String, createdAt: Date, expiresAt: Date) {
        self.code = code
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public enum PairingClaimFailure: Error, Equatable, Sendable {
    case noActiveSession
    case expired
    case invalidCode
    case rateLimited
}

public actor PairingManager {
    public static let defaultTTL: TimeInterval = 300
    public static let defaultMaxFailedAttempts = 5

    private let now: @Sendable () -> Date
    private let maxFailedAttempts: Int
    private var activeSession: PairingSession?
    private var failedAttempts = 0

    public init(
        maxFailedAttempts: Int = PairingManager.defaultMaxFailedAttempts,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.maxFailedAttempts = max(1, maxFailedAttempts)
        self.now = now
    }

    public func createSession(ttl: TimeInterval = PairingManager.defaultTTL) throws -> PairingSession {
        let safeTTL = max(1, ttl)
        let created = now()
        let code = try generateRandomToken(byteCount: 32)
        let session = PairingSession(
            code: code,
            createdAt: created,
            expiresAt: created.addingTimeInterval(safeTTL)
        )
        activeSession = session
        failedAttempts = 0
        return session
    }

    public func currentSession() -> PairingSession? {
        guard let session = activeSession else { return nil }
        if now() >= session.expiresAt {
            activeSession = nil
            failedAttempts = 0
            return nil
        }
        return session
    }

    public func cancelSession() {
        activeSession = nil
        failedAttempts = 0
    }

    public func claim(code: String) -> Result<Void, PairingClaimFailure> {
        guard let session = activeSession else {
            return .failure(.noActiveSession)
        }
        if now() >= session.expiresAt {
            activeSession = nil
            failedAttempts = 0
            return .failure(.expired)
        }
        let candidate = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, constantTimeEquals(candidate, session.code) else {
            failedAttempts += 1
            if failedAttempts >= maxFailedAttempts {
                activeSession = nil
                failedAttempts = 0
                return .failure(.rateLimited)
            }
            return .failure(.invalidCode)
        }
        // Single-use: burn immediately on successful claim.
        activeSession = nil
        failedAttempts = 0
        return .success(())
    }
}
