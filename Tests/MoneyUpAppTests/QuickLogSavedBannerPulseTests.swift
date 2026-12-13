@testable import MoneyUp
import XCTest

/// 0.7.5: the Saved banner container settles 0.97 -> 1.0 once per save, and
/// Reduce Motion holds it at full size.
final class QuickLogSavedBannerPulseTests: XCTestCase {
    @MainActor
    func testPulseIsASubtleContainerScaleThatReduceMotionHoldsAtFullSize() {
        XCTAssertEqual(QuickLogSavedBannerPulse.pulseScale, 0.97)
        XCTAssertEqual(QuickLogSavedBannerPulse.settledScale, 1)
        XCTAssertEqual(QuickLogSavedBannerPulse.scale(isPulsing: true, reduceMotion: false), 0.97)
        XCTAssertEqual(QuickLogSavedBannerPulse.scale(isPulsing: false, reduceMotion: false), 1)
        XCTAssertEqual(QuickLogSavedBannerPulse.scale(isPulsing: true, reduceMotion: true), 1)
        XCTAssertEqual(QuickLogSavedBannerPulse.scale(isPulsing: false, reduceMotion: true), 1)
        // The governed confirmation motion drives it, and is off under Reduce Motion.
        XCTAssertNotNil(MoneyUpMotion.animation(for: .confirmation, reduceMotion: false))
        XCTAssertNil(MoneyUpMotion.animation(for: .confirmation, reduceMotion: true))
    }
}
