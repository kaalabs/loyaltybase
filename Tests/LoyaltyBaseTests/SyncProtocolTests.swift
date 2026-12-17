import Foundation
import XCTest
@testable import LoyaltyBaseCore

final class SyncProtocolTests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(
            sha256Hex(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testChangesResponseRoundTripWithFractionalAndWholeSecondDates() throws {
        let serverID = UUID()
        let cardID = UUID()
        let deletedID = UUID()
        let created = Date(timeIntervalSince1970: 1_765_000_000.25)
        let updated = Date(timeIntervalSince1970: 1_765_000_123.5)
        let deletedAt = Date(timeIntervalSince1970: 1_765_000_456.75)

        let card = CardSyncDTO(
            id: cardID,
            programName: "Albert Heijn",
            memberName: "Remco",
            cardNumber: "2621 1000 0000 4",
            expiryMonth: 12,
            expiryYear: 2029,
            note: "Family bonus card",
            imageSha256: sha256Hex("artwork"),
            imageExtension: "png",
            imageByteCount: 1024,
            createdAt: created,
            updatedAt: updated,
            revision: 7
        )
        XCTAssertEqual(card.displayNumber, "2621 1000 0000 4")
        XCTAssertEqual(card.payload, "2621100000004")
        XCTAssertEqual(card.expiryDisplay, "12/2029")

        let response = ChangesResponseDTO(
            serverID: serverID,
            latestRevision: 8,
            upserted: [card],
            deleted: [TombstoneSyncDTO(id: deletedID, deletedAt: deletedAt, revision: 8)]
        )

        let encoded = try SyncJSONCoding.makeEncoder().encode(response)
        let decoded = try SyncJSONCoding.makeDecoder().decode(ChangesResponseDTO.self, from: encoded)
        XCTAssertEqual(decoded, response)

        let wholeSecondJSON = Data("""
        {
          "deletedAt": "2026-12-07T12:00:00Z",
          "id": "\(deletedID.uuidString)",
          "revision": 9
        }
        """.utf8)
        let decodedWhole = try SyncJSONCoding.makeDecoder().decode(TombstoneSyncDTO.self, from: wholeSecondJSON)
        XCTAssertEqual(decodedWhole.id, deletedID)
        XCTAssertEqual(decodedWhole.revision, 9)

        // Backward compatibility: CardSyncDTO JSON without a `template` field defaults to `.barcode`
        let legacyCardJSON = Data("""
        {
          "cardNumber": "4539 2218 0041",
          "createdAt": "2026-12-07T12:00:00Z",
          "id": "\(cardID.uuidString)",
          "imageByteCount": 128,
          "imageExtension": "png",
          "imageSha256": "\(sha256Hex("legacy"))",
          "memberName": "Remco",
          "note": "",
          "programName": "Legacy Shop",
          "revision": 2,
          "updatedAt": "2026-12-07T12:00:00Z"
        }
        """.utf8)
        let decodedLegacy = try SyncJSONCoding.makeDecoder().decode(CardSyncDTO.self, from: legacyCardJSON)
        XCTAssertEqual(decodedLegacy.template, .barcode)
        XCTAssertEqual(decodedLegacy.payload, "453922180041")
        XCTAssertNil(decodedLegacy.sortOrder)

        // QR CardSyncDTO round-trips template, sortOrder, and preserves exact whitespace in payload
        let qrCard = CardSyncDTO(
            id: UUID(),
            programName: "QR Cafe",
            memberName: "Remco",
            cardNumber: "MEMBER 1234 5678",
            expiryMonth: nil,
            expiryYear: nil,
            note: "",
            template: .qrCode,
            imageSha256: sha256Hex("qr"),
            imageExtension: "png",
            imageByteCount: 256,
            createdAt: created,
            updatedAt: updated,
            revision: 10,
            sortOrder: 3
        )
        let qrData = try SyncJSONCoding.makeEncoder().encode(qrCard)
        let decodedQR = try SyncJSONCoding.makeDecoder().decode(CardSyncDTO.self, from: qrData)
        XCTAssertEqual(decodedQR, qrCard)
        XCTAssertEqual(decodedQR.payload, "MEMBER 1234 5678")
        XCTAssertEqual(decodedQR.sortOrder, 3)
    }

    func testServerInfoAndPairClaimRoundTrip() throws {
        let info = ServerInfoDTO(
            serverID: UUID(),
            serverVersion: "2.1.0",
            latestRevision: 42
        )
        let infoData = try SyncJSONCoding.makeEncoder().encode(info)
        XCTAssertEqual(try SyncJSONCoding.makeDecoder().decode(ServerInfoDTO.self, from: infoData), info)

        let request = PairClaimRequestDTO(code: "secret-code", deviceName: "Remco's iPhone", platform: "ios")
        let reqData = try SyncJSONCoding.makeEncoder().encode(request)
        XCTAssertEqual(try SyncJSONCoding.makeDecoder().decode(PairClaimRequestDTO.self, from: reqData), request)

        let claimResponse = PairClaimResponseDTO(
            deviceID: UUID(),
            deviceToken: "tok_abc123",
            serverID: info.serverID,
            serverVersion: "2.1.0",
            latestRevision: 42
        )
        let respData = try SyncJSONCoding.makeEncoder().encode(claimResponse)
        XCTAssertEqual(try SyncJSONCoding.makeDecoder().decode(PairClaimResponseDTO.self, from: respData), claimResponse)
    }

    func testPairingURIRoundTripWithAndWithoutHeadscaleControlURL() throws {
        let serverID = UUID()
        let base = try PairingURI(
            serverURL: URL(string: "https://loyaltybase.tail1234.ts.net/")!,
            code: "AbCdEf_123456-7890",
            serverID: serverID
        )
        XCTAssertEqual(base.serverURL.absoluteString, "https://loyaltybase.tail1234.ts.net")
        XCTAssertNil(base.controlURL)
        let parsedBase = try PairingURI(parsing: base.rawString)
        XCTAssertEqual(parsedBase, base)

        let headscale = try PairingURI(
            serverURL: URL(string: "https://loyaltybase.example.ts.net")!,
            code: "code-99",
            serverID: serverID,
            controlURL: URL(string: "https://headscale.example.com/")!
        )
        XCTAssertEqual(headscale.controlURL?.absoluteString, "https://headscale.example.com")
        let parsedHeadscale = try PairingURI(parsing: headscale.rawString)
        XCTAssertEqual(parsedHeadscale, headscale)
    }

    func testPairingURIRejectsInvalidInputs() {
        let id = UUID().uuidString

        XCTAssertThrowsError(try PairingURI(parsing: "https://loyaltybase.tail1234.ts.net")) { error in
            XCTAssertEqual(error as? PairingURIError, .unsupportedScheme)
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://wrong?v=1&url=https://a.ts.net&code=abc&fp=\(id)")) { error in
            XCTAssertEqual(error as? PairingURIError, .unsupportedHost)
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://pair?v=2&url=https://a.ts.net&code=abc&fp=\(id)")) { error in
            XCTAssertEqual(error as? PairingURIError, .unsupportedVersion(2))
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://pair?v=1&url=http://a.ts.net&code=abc&fp=\(id)")) { error in
            XCTAssertEqual(error as? PairingURIError, .invalidServerURL)
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://pair?v=1&url=https://a.ts.net&code=%20%20&fp=\(id)")) { error in
            XCTAssertEqual(error as? PairingURIError, .missingCode)
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://pair?v=1&url=https://a.ts.net&code=abc&fp=not-a-uuid")) { error in
            XCTAssertEqual(error as? PairingURIError, .invalidServerID)
        }
        XCTAssertThrowsError(try PairingURI(parsing: "loyaltybase://pair?v=1&url=https://a.ts.net&code=abc&fp=\(id)&control=http://insecure.local")) { error in
            XCTAssertEqual(error as? PairingURIError, .invalidControlURL)
        }
    }
}
