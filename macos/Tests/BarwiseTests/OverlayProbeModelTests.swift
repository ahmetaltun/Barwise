import BarwiseKit
import Foundation
import Testing

@Test
func overlayConfigClampsOffsetAndOpacity() {
    #expect(OverlayProbeConfig(levelOffset: 99).levelOffset == 10)
    #expect(OverlayProbeConfig(levelOffset: -99).levelOffset == -10)
    #expect(OverlayProbeConfig(opacity: 2.0).opacity == 1.0)
    #expect(OverlayProbeConfig(opacity: 0.0).opacity == 0.1)

    var config = OverlayProbeConfig(levelOffset: 2, opacity: 0.5)
    config.levelOffset = 42
    config.opacity = 7.5
    let clamped = config.clamped()
    #expect(clamped.levelOffset == 10)
    #expect(clamped.opacity == 1.0)
}

@Test
func overlayEffectiveLevelUsesBasePlusOffset() {
    #expect(OverlayProbeConfig(baseLevel: .floating).effectiveLevel == 3)
    #expect(OverlayProbeConfig(baseLevel: .mainMenu).effectiveLevel == 24)
    #expect(OverlayProbeConfig(baseLevel: .status).effectiveLevel == 25)
    #expect(OverlayProbeConfig(baseLevel: .popUpMenu).effectiveLevel == 101)
    #expect(OverlayProbeConfig(baseLevel: .status, levelOffset: 2).effectiveLevel == 27)
    #expect(OverlayProbeConfig(baseLevel: .floating, levelOffset: -3).effectiveLevel == 0)
    #expect(OverlayProbeConfig(baseLevel: .popUpMenu, levelOffset: 10).effectiveLevel == 111)
}

@Test
func overlayBaseLevelsHaveExactWindowLevels() {
    #expect(OverlayProbeBaseLevel.floating.cgWindowLevel == 3)
    #expect(OverlayProbeBaseLevel.mainMenu.cgWindowLevel == 24)
    #expect(OverlayProbeBaseLevel.status.cgWindowLevel == 25)
    #expect(OverlayProbeBaseLevel.popUpMenu.cgWindowLevel == 101)
    #expect(OverlayProbeBaseLevel.allCases.count == 4)
    #expect(OverlayProbeStyle.allCases.count == 4)
}

@Test
func mockClockAdvancesDeterministically() async throws {
    let clock = MockClock()
    let start = clock.now
    clock.advance(by: .seconds(5))
    #expect(clock.now == start + .seconds(5))
    try await clock.sleep(for: .seconds(0))
}

@Test
func mockClockWakesSleepersWhenAdvanced() async throws {
    let clock = MockClock()
    let task = Task {
        try await clock.sleep(for: .seconds(5))
        return "done"
    }

    var spins = 0
    while clock.pendingWaiterCount == 0 && spins < 1000 {
        await Task.yield()
        spins += 1
    }
    #expect(clock.pendingWaiterCount == 1)

    clock.advance(by: .seconds(4))
    #expect(clock.pendingWaiterCount == 1)

    clock.advance(by: .seconds(1))
    let result = try await task.value
    #expect(result == "done")
    #expect(clock.pendingWaiterCount == 0)
}

@Test
func systemClockNowIsMonotonic() {
    let clock = SystemClock()
    let first = clock.now
    let second = clock.now
    #expect(second >= first)
}
