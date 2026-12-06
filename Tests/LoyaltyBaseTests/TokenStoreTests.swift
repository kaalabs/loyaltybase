import XCTest
@testable import LoyaltyBaseCore

final class TokenStoreTests: XCTestCase {
    func testSaveAndClear() {
        let store = MemoryTokenStore()
        var editor = SettingsEditor(token: "  secret  ", message: nil)
        editor.save(to: store)
        XCTAssertEqual(try store.readToken(), "secret")
        XCTAssertEqual(editor.token, "secret")
        XCTAssertNil(editor.message)
        editor.token = "   "
        editor.save(to: store)
        XCTAssertEqual(try store.readToken(), "")
        XCTAssertEqual(editor.token, "")
    }

    func testFailedWriteKeepsThePreviousToken() {
        let store = MemoryTokenStore()
        try! store.writeToken("old")
        store.shouldFail = true
        var editor = SettingsEditor(token: "new", message: nil)
        editor.save(to: store)
        XCTAssertEqual(editor.message, "The token could not be saved to the Keychain.")
        store.shouldFail = false
        XCTAssertEqual(try store.readToken(), "old")
    }

    func testFailedReadShowsReadErrorMessage() {
        let store = MemoryTokenStore()
        store.shouldFail = true
        var editor = SettingsEditor(token: "", message: nil)
        editor.load(from: store)
        XCTAssertEqual(editor.message, Copy.keychainReadFailed)
    }

    func testKeychainRoundTrip() throws {
        let service = "app.loyaltybase.LoyaltyBase.tests.\(UUID().uuidString)"
        let store = KeychainTokenStore(service: service, account: "brave-search-token")
        defer { try? store.deleteToken() }
        try store.writeToken("abc")
        XCTAssertEqual(try store.readToken(), "abc")
        try store.deleteToken()
        XCTAssertEqual(try store.readToken(), "")
    }
}
