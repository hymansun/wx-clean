import Testing
@testable import MaskCore

@Suite("亮度剖面")
struct LuminanceProfileTests {
    /// 左 3 列灰度 100，右 5 列灰度 240，第 2 行右半有一段“文字”
    func sample() -> GrayImage {
        var img = GrayImage(width: 8, height: 4, fill: 240)
        for y in 0..<4 { for x in 0..<3 { img[x, y] = 100 } }
        for x in 4..<7 { img[x, 2] = 20 }
        return img
    }

    @Test("列均值与分段")
    func columnRuns() {
        let means = LuminanceProfile.columnMeans(sample(), rows: 0..<2)
        let runs = LuminanceProfile.runs(means, tolerance: 5)
        #expect(runs == [ProfileRun(start: 0, end: 3, mean: 100), ProfileRun(start: 3, end: 8, mean: 240)])
    }

    @Test("短段被过滤")
    func minLength() {
        let runs = LuminanceProfile.runs([1, 1, 1, 50, 1, 1], tolerance: 2, minLength: 2)
        #expect(runs.map(\.start) == [0, 4])
    }

    @Test("墨迹比例")
    func ink() {
        let ink = LuminanceProfile.inkFraction(sample(), columns: 3..<8, background: 240, threshold: 30)
        #expect(ink == [0, 0, 0.6, 0])
    }

    @Test("连续区间")
    func spans() {
        let s = LuminanceProfile.spans([0, 1, 1, 0, 1, 1, 1, 0, 1], where: { $0 > 0 }, minLength: 2)
        #expect(s == [1..<3, 4..<7])
    }

    @Test("范围越界被夹紧")
    func clamped() {
        #expect(LuminanceProfile.rowMeans(sample(), columns: 6..<100).count == 4)
        #expect(LuminanceProfile.columnMeans(sample(), rows: 10..<20) == [Double](repeating: 0, count: 8))
    }
}
