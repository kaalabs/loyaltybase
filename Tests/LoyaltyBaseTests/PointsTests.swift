import XCTest
@testable import LoyaltyBaseCore

final class PointsTests: XCTestCase {
    func testCardSizeInPoints() {
        XCTAssertEqual(points(fromMillimetres: printCardWidthMillimetres), printCardWidthMillimetres * 72 / 25.4, accuracy: 0.001)
        XCTAssertEqual(points(fromMillimetres: printCardHeightMillimetres), printCardHeightMillimetres * 72 / 25.4, accuracy: 0.001)
    }

    func testRoundTrip() {
        XCTAssertEqual(millimetres(fromPoints: points(fromMillimetres: 18)), 18, accuracy: 0.001)
    }
}
