@testable import AgentHubAppUI
import Foundation
import XCTest

final class HubTimestampTests: XCTestCase {
    func testDisplayInputMatrixAcceptsFractionalSecondsAndBothOffsetDirections() throws {
        let calendar = Calendar(identifier: .gregorian)
        let expected = try XCTUnwrap(calendar.date(from: DateComponents(
            timeZone: TimeZone(secondsFromGMT: 0), year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5
        )))
        let cases: [(String, TimeInterval)] = [
            ("2025-01-02T03:04:05Z", 0),
            ("2025-01-02T03:04:05.125Z", 0.125),
            ("2025-01-02T03:04:05.1Z", 0.1),
            ("2025-01-02T03:04:05.123456Z", 0.123456),
            ("2025-01-02T11:04:05+08:00", 0),
            ("2025-01-02T11:04:05.125+08:00", 0.125),
            ("2025-01-01T21:34:05-05:30", 0),
            ("2025-01-01T21:34:05.125-05:30", 0.125),
        ]
        for (raw, fraction) in cases {
            let date = try XCTUnwrap(HubTimestamp.parse(raw), raw)
            // ISO8601DateFormatter may retain only millisecond precision.
            XCTAssertEqual(date.timeIntervalSince(expected), fraction, accuracy: 0.001, raw)
            XCTAssertEqual(HubTimestamp.relative(raw, relativeTo: date.addingTimeInterval(3600)), "1小时前", raw)
            XCTAssertEqual(HubTimestamp.abbreviated(raw), HubTimestamp.abbreviated(cases[0].0), raw)
        }
    }

    func testInvalidDisplayValuesEchoTheExactOriginalInput() {
        for raw in ["", "not a timestamp", "  invalid date 🙂  ", "2025-01-02"] {
            XCTAssertNil(HubTimestamp.parse(raw), raw)
            XCTAssertEqual(HubTimestamp.relative(raw), raw)
            XCTAssertEqual(HubTimestamp.abbreviated(raw), raw)
        }
    }

    func testDisplayParsingPreservesFoundationToleranceAndRelativeBoundaryBehavior() throws {
        // The existing display parser accepts a valid prefix. This deliberately
        // does not promise the strict lexical validation of Contract/artifacts.
        let plain = "2025-01-02T03:04:05Z"
        XCTAssertEqual(HubTimestamp.parse(plain + " trailing"), HubTimestamp.parse(plain))
        let now = try XCTUnwrap(HubTimestamp.parse(plain)).addingTimeInterval(3600)
        XCTAssertEqual(HubTimestamp.relative(plain, relativeTo: now), "1小时前")
        XCTAssertEqual(HubTimestamp.relative("2025-01-02T03:04:05.125Z", relativeTo: now), "59分钟前")
    }
}
