import CoreGraphics
import Testing
@testable import MaskCore

@Suite("坐标换算与版本门控")
struct CoordinateAndGateTests {
    let mapper = CoordinateMapper(
        windowFrame: CGRect(x: 100, y: 50, width: 800, height: 600),
        pixelsPerPoint: 2,
        primaryScreenHeight: 1117
    )
    let px = CGRect(x: 20, y: 40, width: 100, height: 60)

    @Test("像素 → 窗口点")
    func windowPoints() {
        #expect(mapper.windowPoints(fromPixels: px) == CGRect(x: 10, y: 20, width: 50, height: 30))
    }

    @Test("像素 → CG 全局（左上原点）")
    func cgGlobal() {
        #expect(mapper.cgGlobal(fromPixels: px) == CGRect(x: 110, y: 70, width: 50, height: 30))
    }

    @Test("像素 → Cocoa 全局（左下原点）")
    func cocoaGlobal() {
        // y = 1117 - (70 + 30)
        #expect(mapper.cocoaGlobal(fromPixels: px) == CGRect(x: 110, y: 1017, width: 50, height: 30))
    }

    @Test("副屏在主屏上方时 y 为负，换算仍成立")
    func secondaryAbove() {
        let m = CoordinateMapper(windowFrame: CGRect(x: 0, y: -900, width: 800, height: 600), pixelsPerPoint: 1, primaryScreenHeight: 1000)
        #expect(m.cocoaGlobal(fromPixels: CGRect(x: 0, y: 0, width: 10, height: 10)) == CGRect(x: 0, y: 1890, width: 10, height: 10))
    }

    @Test("版本门控")
    func versionGate() {
        let gate = VersionGate.default
        #expect(gate.status(for: "4.1.13") == .verified)
        #expect(gate.status(for: "4.1.9") == .unverified)
        #expect(gate.status(for: nil) == .unknown)
        #expect(gate.status(for: " ") == .unknown)
    }
}
