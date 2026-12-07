import XCTest
@testable import Gauge

final class ProcessRoleTests: XCTestCase {
    func testRendererIsATab() {
        let (kind, _) = ProcessSampler.kind(fromArguments: ["Google Chrome Helper (Renderer)", "--type=renderer", "--lang=en"])
        XCTAssertEqual(kind, .renderer)
    }

    func testExtensionRenderer() {
        let (kind, _) = ProcessSampler.kind(fromArguments: ["--type=renderer", "--extension-process"])
        XCTAssertEqual(kind, .extensionProcess)
    }

    func testGPUProcess() {
        XCTAssertEqual(ProcessSampler.kind(fromArguments: ["--type=gpu-process"]).0, .gpu)
    }

    func testNetworkUtility() {
        XCTAssertEqual(ProcessSampler.kind(fromArguments: ["--type=utility", "--utility-sub-type=network.mojom.NetworkService"]).0, .network)
    }

    func testOtherUtilityGetsReadableDetail() {
        let (kind, detail) = ProcessSampler.kind(fromArguments: ["--type=utility", "--utility-sub-type=audio.mojom.AudioService"])
        XCTAssertEqual(kind, .utility)
        XCTAssertEqual(detail, "Audio")
    }

    func testNoTypeIsPlainHelper() {
        XCTAssertEqual(ProcessSampler.kind(fromArguments: ["/usr/libexec/something"]).0, .helper)
    }

    func testSafariStyleNamesAreClassifiedWithoutArguments() {
        let sampler = ProcessSampler()
        let web = makeProcess(pid: 10, name: "com.apple.WebKit.WebContent")
        let gpu = makeProcess(pid: 11, name: "com.apple.WebKit.GPU")
        XCTAssertEqual(sampler.classify(web, isMain: false).0, .renderer)
        XCTAssertEqual(sampler.classify(gpu, isMain: false).0, .gpu)
        XCTAssertEqual(sampler.classify(web, isMain: true).0, .main)
    }

    func testReadsOwnArguments() throws {
        let args = try XCTUnwrap(ProcessSampler.arguments(of: getpid()))
        XCTAssertFalse(args.isEmpty)
    }
}

final class GPUParsingTests: XCTestCase {
    func testParsesCreatorPID() {
        XCTAssertEqual(GPUSampler.parsePID("pid 422, WindowServer"), 422)
        XCTAssertEqual(GPUSampler.parsePID("pid 7, x"), 7)
        XCTAssertNil(GPUSampler.parsePID("WindowServer"))
    }
}

final class BundlePathTests: XCTestCase {
    func testHelperMapsToOuterApp() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(Collector.bundlePath(helper), "/Applications/Google Chrome.app")
    }

    func testCodeSignCloneIsRecognised() {
        let clone = "/private/var/folders/qp/X/com.google.Chrome.code_sign_clone/code_sign_clone.abc/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
        XCTAssertEqual(Collector.bundlePath(clone), "/private/var/folders/qp/X/com.google.Chrome.code_sign_clone/code_sign_clone.abc/Google Chrome.app.bundle")
    }

    func testDaemonHasNoBundle() {
        XCTAssertNil(Collector.bundlePath("/usr/libexec/sharingd"))
        XCTAssertNil(Collector.bundlePath(nil))
    }
}

final class FormatTests: XCTestCase {
    func testPercent() {
        XCTAssertEqual(Format.percent(0), "0%")
        XCTAssertEqual(Format.percent(0.05), "<0.1%")
        XCTAssertEqual(Format.percent(3.14), "3.1%")
        XCTAssertEqual(Format.percent(42.4), "42%")
    }

    func testWatts() {
        XCTAssertEqual(Format.watts(0.001), "0 W")
        XCTAssertEqual(Format.watts(1.234), "1.23 W")
        XCTAssertEqual(Format.watts(12.34), "12.3 W")
    }

    func testRate() {
        XCTAssertEqual(Format.rate(0), "0 B/s")
        XCTAssertTrue(Format.rate(2_000_000).hasSuffix("/s"))
    }
}

final class BrowserSupportTests: XCTestCase {
    func testKnownBrowsers() {
        XCTAssertTrue(BrowserTabs.supports("com.google.Chrome"))
        XCTAssertTrue(BrowserTabs.supports("com.apple.Safari"))
        XCTAssertTrue(BrowserTabs.supports("company.thebrowser.Browser"))
        XCTAssertFalse(BrowserTabs.supports("com.apple.TextEdit"))
        XCTAssertFalse(BrowserTabs.supports(nil))
    }
}
