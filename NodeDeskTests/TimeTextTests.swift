import Testing
import Foundation
@testable import NodeDesk

@MainActor
@Suite struct TimeTextTests {
    @Test func isoBecomesChineseRelative() {
        let now = TimeText.date("2026-12-15T04:00:00.000Z")!
        let text = TimeText.relative(iso: "2026-12-14T17:00:00.000Z", fallback: "11h ago", now: now)
        #expect(text.contains("11") && text.contains("小时"))
    }

    @Test func fallsBackWithoutISO() {
        #expect(TimeText.relative(iso: nil, fallback: "11h ago") == "11h ago")
        #expect(TimeText.relative(iso: "bad", fallback: "x") == "x")
    }
}
