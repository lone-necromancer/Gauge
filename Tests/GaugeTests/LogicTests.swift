import XCTest
@testable import Gauge

final class DownsampleTests: XCTestCase {
    private func series(_ count: Int) -> [SeriesPoint] {
        (0..<count).map { SeriesPoint(date: Date(timeIntervalSince1970: Double($0)), value: Double($0)) }
    }

    func testShortSeriesIsUntouched() {
        XCTAssertEqual(series(10).downsampled(to: 60), series(10))
    }

    func testLongSeriesIsCappedAndKeepsEnds() {
        let result = series(120).downsampled(to: 40)
        XCTAssertEqual(result.count, 40)
        XCTAssertEqual(result.first?.value, 0)
        XCTAssertEqual(result.last?.value, 119)
        XCTAssertEqual(result.map(\.date), result.map(\.date).sorted())
    }
}

final class StableOrderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func apply(_ order: inout StableOrder, _ items: [String], at seconds: TimeInterval,
                       frozen: Bool = false, signature: String = "cpu") -> [String] {
        order.apply(items, id: { $0 }, signature: signature, context: "list", hold: 5, frozen: frozen,
                    now: t0.addingTimeInterval(seconds))
    }

    func testKeepsOrderWithinHoldTime() {
        var order = StableOrder()
        XCTAssertEqual(apply(&order, ["a", "b", "c"], at: 0), ["a", "b", "c"])
        XCTAssertEqual(apply(&order, ["c", "a", "b"], at: 2), ["a", "b", "c"])
    }

    func testResortsAfterHoldTime() {
        var order = StableOrder()
        _ = apply(&order, ["a", "b", "c"], at: 0)
        XCTAssertEqual(apply(&order, ["c", "a", "b"], at: 6), ["c", "a", "b"])
    }

    func testFrozenNeverResorts() {
        var order = StableOrder()
        _ = apply(&order, ["a", "b"], at: 0)
        XCTAssertEqual(apply(&order, ["b", "a"], at: 60, frozen: true), ["a", "b"])
    }

    func testNewItemsAppendAndGoneItemsDrop() {
        var order = StableOrder()
        _ = apply(&order, ["a", "b", "c"], at: 0)
        XCTAssertEqual(apply(&order, ["d", "c", "a"], at: 1), ["a", "c", "d"])
    }

    func testChangingSortResortsImmediately() {
        var order = StableOrder()
        _ = apply(&order, ["a", "b"], at: 0, signature: "cpu")
        XCTAssertEqual(apply(&order, ["b", "a"], at: 1, signature: "memory"), ["b", "a"])
    }
}

final class ActivityTrackerTests: XCTestCase {
    func testIdleAndBusyTimes() {
        var tracker = ActivityTracker()
        let t0 = Date()
        tracker.update([makeProcess(pid: 5, cpu: 95), makeProcess(pid: 6, cpu: 0)], now: t0)
        tracker.update([makeProcess(pid: 5, cpu: 97), makeProcess(pid: 6, cpu: 0)], now: t0 + 120)
        XCTAssertEqual(tracker.busyTime(5, now: t0 + 120), 120, accuracy: 0.001)
        XCTAssertEqual(tracker.idleTime(5, now: t0 + 120), 0, accuracy: 0.001)
        XCTAssertEqual(tracker.idleTime(6, now: t0 + 120), 120, accuracy: 0.001)
    }

    func testBusyStreakResetsAndGoneProcessesAreForgotten() {
        var tracker = ActivityTracker()
        let t0 = Date()
        tracker.update([makeProcess(pid: 5, cpu: 95)], now: t0)
        tracker.update([makeProcess(pid: 5, cpu: 10)], now: t0 + 60)
        XCTAssertEqual(tracker.busyTime(5, now: t0 + 60), 0)
        tracker.update([], now: t0 + 61)
        XCTAssertNil(tracker.entries[5])
    }
}

final class OptimizerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    private func context(after minutes: Double, tracking processes: [ProcessSample]) -> Optimizer.Context {
        var context = Optimizer.Context()
        context.activity.update(processes, now: t0)
        context.activity.update(processes, now: t0 + minutes * 60)
        context.now = t0 + minutes * 60
        return context
    }

    func testLeftoverHelpersAreRecommended() {
        let bundle = "/Applications/Chromey.app"
        let helpers = [
            makeProcess(pid: 9001, path: bundle + "/Contents/Frameworks/H.app/Contents/MacOS/H", kind: .renderer, memory: 100_000_000),
            makeProcess(pid: 9002, path: bundle + "/Contents/Frameworks/H.app/Contents/MacOS/H", kind: .gpu, memory: 50_000_000)
        ]
        let app = makeApp(id: "com.test.chromey", name: "Chromey", bundlePath: bundle, mainPID: 9001, processes: helpers)
        let found = Optimizer.suggestions(for: [app], context: context(after: 1, tracking: helpers))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.kind, .orphaned)
        XCTAssertEqual(found.first?.recommended, true)
        XCTAssertEqual(found.first?.action, .terminate([9001, 9002]))
        XCTAssertEqual(found.first?.memory, 150_000_000)
    }

    func testHelpersWithRunningMainAreNotOrphans() {
        let bundle = "/Applications/Chromey.app"
        let processes = [
            makeProcess(pid: 9100, path: bundle + "/Contents/MacOS/Chromey", kind: .main, memory: 10),
            makeProcess(pid: 9101, path: bundle + "/Contents/Frameworks/H", kind: .renderer, memory: 10)
        ]
        let app = makeApp(id: "c", bundlePath: bundle, mainPID: 9100, processes: processes)
        XCTAssertTrue(Optimizer.suggestions(for: [app], context: context(after: 1, tracking: processes)).isEmpty)
    }

    func testRunawayProcess() {
        let hot = makeProcess(pid: 9200, name: "spinner", cpu: 99, memory: 5_000_000)
        let app = makeApp(id: "proc:spinner", name: "spinner", mainPID: 9200, processes: [hot])
        let found = Optimizer.suggestions(for: [app], context: context(after: 3, tracking: [hot]))
        XCTAssertEqual(found.map(\.kind), [.runaway])
        XCTAssertEqual(found.first?.recommended, false)
    }

    func testIdleHeavyRendererButNotSmallOrRecentOnes() {
        let heavy = makeProcess(pid: 9300, kind: .renderer, memory: 400 * 1_048_576)
        let small = makeProcess(pid: 9301, kind: .renderer, memory: 20 * 1_048_576)
        let app = makeApp(id: "b", mainPID: 1, processes: [heavy, small])
        XCTAssertEqual(Optimizer.suggestions(for: [app], context: context(after: 11, tracking: [heavy, small])).map(\.action),
                       [.terminate([9300])])
        XCTAssertTrue(Optimizer.suggestions(for: [app], context: context(after: 2, tracking: [heavy, small])).isEmpty)
    }

    func testSuspendedUnlessGaugeIsThrottlingIt() {
        let frozen = makeProcess(pid: 9400, memory: 1_000, suspended: true)
        let app = makeApp(id: "s", mainPID: 9400, processes: [frozen])
        var ctx = context(after: 0, tracking: [frozen])
        XCTAssertEqual(Optimizer.suggestions(for: [app], context: ctx).map(\.kind), [.suspended])
        ctx.throttled = ["s"]
        XCTAssertTrue(Optimizer.suggestions(for: [app], context: ctx).isEmpty)
    }

    func testWindowlessIdleAppIsOfferedForQuitting() {
        let main = makeProcess(pid: 9500, kind: .main, memory: 300 * 1_048_576)
        let app = makeApp(id: "com.test.idle", name: "Idle", mainPID: 9500, processes: [main])
        var ctx = context(after: 15, tracking: [main])
        ctx.regularApps = [9500]
        XCTAssertEqual(Optimizer.suggestions(for: [app], context: ctx).map(\.action), [.quitApp(9500)])
        ctx.windowOwners = [9500]
        XCTAssertTrue(Optimizer.suggestions(for: [app], context: ctx).isEmpty)
    }

    func testNeverSuggestsOtherUsersOrProtectedProcesses() {
        let root = makeProcess(pid: 9600, uid: 0, cpu: 99)
        let windowServer = makeProcess(pid: 9601, name: "WindowServer", cpu: 99)
        let app = makeApp(id: "x", mainPID: 9600, processes: [root, windowServer])
        XCTAssertTrue(Optimizer.suggestions(for: [app], context: context(after: 10, tracking: [root, windowServer])).isEmpty)
    }

    func testMinutesFormatting() {
        XCTAssertEqual(Optimizer.minutes(30), "1 min")
        XCTAssertEqual(Optimizer.minutes(600), "10 min")
        XCTAssertEqual(Optimizer.minutes(3_900), "1 h 5 min")
    }
}
