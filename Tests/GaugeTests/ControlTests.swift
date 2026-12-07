import XCTest
@testable import Gauge

/// These tests start real throwaway processes (`sleep`, `yes`) and act on them.
final class ProcessControlTests: XCTestCase {
    private var children: [Process] = []

    override func tearDown() {
        for child in children {
            kill(child.processIdentifier, SIGCONT)
            kill(child.processIdentifier, SIGKILL)
        }
        children.removeAll()
    }

    private func sleeper() throws -> ProcessSample {
        let child = try spawn("/bin/sleep", ["30"])
        children.append(child)
        return makeProcess(pid: child.processIdentifier, name: "sleep", ppid: getpid())
    }

    func testProtectedProcessesCannotBeControlled() {
        XCTAssertFalse(ProcessControl.canControl(makeProcess(pid: 1, name: "launchd")))
        XCTAssertFalse(ProcessControl.canControl(makeProcess(pid: getpid(), name: "me")))
        XCTAssertFalse(ProcessControl.canControl(makeProcess(pid: 4242, name: "WindowServer")))
        XCTAssertFalse(ProcessControl.canControl(makeProcess(pid: 4242, name: "daemon", uid: 0)))
        XCTAssertTrue(ProcessControl.canControl(makeProcess(pid: 4242, name: "helper")))
    }

    func testSignallingAProtectedProcessThrows() {
        XCTAssertThrowsError(try ProcessControl.terminate([makeProcess(pid: 4242, name: "WindowServer")]))
    }

    func testSuspendResumeAndTerminate() throws {
        let process = try sleeper()
        try ProcessControl.suspend([process])
        XCTAssertTrue(eventually { isStopped(process.pid) }, "process should be stopped")
        try ProcessControl.resume([process])
        XCTAssertTrue(eventually { !isStopped(process.pid) }, "process should run again")
        try ProcessControl.terminate([process])
        XCTAssertTrue(eventually { !isAlive(process.pid) }, "process should be gone")
    }

    func testOptimizerEndsEvenSuspendedProcesses() throws {
        let process = try sleeper()
        try ProcessControl.suspend([process])
        XCTAssertTrue(eventually { isStopped(process.pid) })
        let suggestion = Suggestion(id: "t", kind: .suspended, title: "sleep", detail: "", appName: "sleep",
                                    bundlePath: nil, memory: 0, action: .terminate([process.pid]), recommended: false)
        XCTAssertEqual(Optimizer.perform([suggestion]), 1)
        XCTAssertTrue(eventually { !isAlive(process.pid) })
    }
}

final class ThrottlerTests: XCTestCase {
    func testLimitsCPUAndReleasesCleanly() throws {
        let busy = try spawn("/usr/bin/yes")
        let pid = busy.processIdentifier
        defer { kill(pid, SIGCONT); kill(pid, SIGKILL) }

        let throttler = Throttler()
        throttler.setLimit(0.2, for: "yes", pids: [pid])
        Thread.sleep(forTimeInterval: 0.5) // let a few cycles pass
        let before = cpuSeconds(of: pid)
        Thread.sleep(forTimeInterval: 2)
        let share = (cpuSeconds(of: pid) - before) / 2
        XCTAssertLessThan(share, 0.5, "a 20% limit should keep `yes` well under half a core (got \(share))")

        throttler.setLimit(nil, for: "yes", pids: [pid])
        XCTAssertTrue(eventually { !isStopped(pid) }, "released process must not stay frozen")
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertFalse(isStopped(pid))
        XCTAssertTrue(throttler.limits.isEmpty)
    }
}

final class MemoryGuardTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var children: [Process] = []

    override func setUp() {
        suite = "gauge.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        children.forEach { kill($0.processIdentifier, SIGKILL) }
        children.removeAll()
    }

    private func fakeApp(mainMemory: UInt64, helperMemory: UInt64) throws -> AppGroup {
        let main = try spawn("/bin/sleep", ["30"]), helper = try spawn("/bin/sleep", ["30"])
        children += [main, helper]
        return makeApp(id: "test.app", name: "Test", mainPID: main.processIdentifier, processes: [
            makeProcess(pid: main.processIdentifier, name: "sleep", kind: .main, memory: mainMemory),
            makeProcess(pid: helper.processIdentifier, name: "sleep", memory: helperMemory)
        ])
    }

    func testUnderLimitDoesNothing() throws {
        let guardian = MemoryGuard(defaults: defaults)
        let app = try fakeApp(mainMemory: 100, helperMemory: 100)
        guardian.setRule(MemoryRule(limit: 1_000, action: .endLargest), for: app.id)
        XCTAssertTrue(guardian.evaluate([app]).isEmpty)
        XCTAssertTrue(app.processes.allSatisfy { isAlive($0.pid) })
    }

    func testEndLargestKillsOnlyTheBiggestHelperThenCoolsDown() throws {
        let guardian = MemoryGuard(defaults: defaults)
        let app = try fakeApp(mainMemory: 900, helperMemory: 600)
        guardian.setRule(MemoryRule(limit: 1_000, action: .endLargest), for: app.id)

        XCTAssertEqual(guardian.evaluate([app]).count, 1)
        XCTAssertTrue(eventually { !isAlive(app.processes[1].pid) }, "the helper should be ended")
        XCTAssertTrue(isAlive(app.mainPID), "the main process must be left alone")
        XCTAssertTrue(guardian.evaluate([app]).isEmpty, "a second check inside the cooldown does nothing")
    }

    func testSuspendAction() throws {
        let guardian = MemoryGuard(defaults: defaults)
        let app = try fakeApp(mainMemory: 2_000, helperMemory: 10)
        guardian.setRule(MemoryRule(limit: 1_000, action: .suspend), for: app.id)
        XCTAssertEqual(guardian.evaluate([app]).count, 1)
        XCTAssertTrue(eventually { app.processes.allSatisfy { isStopped($0.pid) } })
    }

    func testRulesPersist() {
        MemoryGuard(defaults: defaults).setRule(MemoryRule(limit: 42, action: .notify), for: "com.example")
        XCTAssertEqual(MemoryGuard(defaults: defaults).rules["com.example"], MemoryRule(limit: 42, action: .notify))
    }
}

final class SamplerTests: XCTestCase {
    func testCollectorFindsThisProcessAndGroupsApps() {
        let collector = Collector()
        _ = collector.collect()
        Thread.sleep(forTimeInterval: 0.3)
        let output = collector.collect()
        XCTAssertGreaterThan(output.system.processCount, 10)
        XCTAssertFalse(output.apps.isEmpty)
        let me = output.apps.flatMap(\.processes).first { $0.pid == getpid() }
        XCTAssertNotNil(me, "the test runner itself should be sampled")
        XCTAssertGreaterThan(me?.memory ?? 0, 0)
        XCTAssertTrue(output.apps.allSatisfy { $0.cpu >= 0 && $0.gpu >= 0 && $0.gpu <= 100 })
    }

    func testSystemSnapshotIsSane() {
        let sampler = SystemSampler()
        var snapshot = SystemSnapshot()
        sampler.fill(&snapshot)
        Thread.sleep(forTimeInterval: 0.3)
        sampler.fill(&snapshot)
        XCTAssertGreaterThan(snapshot.memTotal, 0)
        XCTAssertGreaterThan(snapshot.memUsed, 0)
        XCTAssertFalse(snapshot.perCore.isEmpty)
        XCTAssertTrue((0...100.5).contains(snapshot.cpuTotal))
        XCTAssertGreaterThanOrEqual(snapshot.netIn, 0)
    }
}
