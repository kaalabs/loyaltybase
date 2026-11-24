import XCTest
@testable import LoyaltyBaseCore

final class PointsTests: XCTestCase {
    func testCardSizeInPoints() {
        XCTAssertEqual(points(fromMillimetres: 85.60), 85.60 * 72 / 25.4, accuracy: 0.001)
        XCTAssertEqual(points(fromMillimetres: 53.98), 53.98 * 72 / 25.4, accuracy: 0.001)
    }

    func testRoundTrip() {
        XCTAssertEqual(millimetres(fromPoints: points(fromMillimetres: 18)), 18, accuracy: 0.001)
    }
}
