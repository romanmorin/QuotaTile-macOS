import Foundation
import XCTest
@testable import IconSwitching

final class IconChoiceTests: XCTestCase {
    func testFourStableIdentifiersRoundTripAndRejectUnknownValues() throws {
        XCTAssertEqual(ApplicationIconChoice.allCases.map(\.rawValue), ["midnight", "light-frosted", "boreal", "graphite"])
        for choice in ApplicationIconChoice.allCases {
            let encoded = try JSONEncoder().encode(choice)
            XCTAssertEqual(String(decoding: encoded, as: UTF8.self), "\"\(choice.rawValue)\"")
            XCTAssertEqual(try JSONDecoder().decode(ApplicationIconChoice.self, from: encoded), choice)
        }
        for invalid in ["", "lightFrosted", "../boreal", "unknown", "TwinHorizonGraphite"] {
            XCTAssertNil(ApplicationIconChoice(rawValue: invalid))
            XCTAssertThrowsError(try JSONDecoder().decode(ApplicationIconChoice.self, from: JSONEncoder().encode(invalid)))
        }
    }

    func testEveryAllowlistedAssetMatchesItsPinnedDigestAndResource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertEqual(Set(ApplicationIconChoice.allCases.map(\.resource)).count, 4)
        XCTAssertEqual(Set(ApplicationIconChoice.allCases.map(\.digest)).count, 4)
        for choice in ApplicationIconChoice.allCases {
            let data = try Data(contentsOf: root.appendingPathComponent("Resources/AppIcons/" + choice.resource + ".icns"))
            XCTAssertEqual(IconFiles.hash(data), choice.digest)
        }
    }
}
