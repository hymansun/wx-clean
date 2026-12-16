import Testing
@testable import MaskCore

@Suite("会话列表布局")
struct ListLayoutTests {
    /// 缩小版版式：scale 1，导航栏 30，列表 30..<130，聊天区 130..<200，顶部 20，行高 30，头像 16
    let spec = LayoutSpec(
        headerHeight: 20, rowHeight: 30, avatarInsetX: 4, avatarSize: 16,
        nameInsetX: 24, nameRightMargin: 10, titleBandTop: 4, titleBandBottom: 14,
        navWidthRange: 10...40, minListWidth: 60
    )

    func makeImage(phase: Int, selectedRowTop: Int? = nil, avatars: Bool = true,
                   navBackground: UInt8 = 226, listBackground: UInt8 = 238) -> GrayImage {
        var img = GrayImage(width: 200, height: 200, fill: 249)
        for y in 0..<200 {
            for x in 0..<30 { img[x, y] = navBackground }
            for x in 30..<130 { img[x, y] = y < 20 ? 230 : listBackground }
        }
        if let t = selectedRowTop {
            for y in t..<min(200, t + 30) { for x in 30..<130 { img[x, y] = 151 } }
        }
        if avatars {
            var top = 20 + phase - 30
            while top < 200 {
                let lo = max(20, top + 7), hi = min(200, top + 23)
                if lo < hi { for y in lo..<hi { for x in 34..<50 { img[x, y] = 60 } } }
                top += 30
            }
        }
        return img
    }

    @Test("导航栏与列表反差低（列表背景半透明变暗）时仍能定位")
    func lowContrastNavEdge() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 7, navBackground: 227, listBackground: 230), scale: 1, spec: spec))
        #expect(layout.listRect.x == 30)
        #expect(layout.listRect.maxX == 130)
        #expect(layout.background == 230)
        #expect(completeTops(layout) == [27, 57, 87, 117, 147])
    }

    @Test("找不到导航栏右缘时给出原因")
    func failureReason() {
        // 不画头像：合成头像占每行一半以上，会让头像列的中位数本身成为“边缘”
        let result = ListLayoutDetector.analyze(makeImage(phase: 7, avatars: false, navBackground: 238, listBackground: 238), scale: 1, spec: spec)
        guard case .failure(.navEdgeNotFound) = result else {
            Issue.record("期望 navEdgeNotFound，实际 \(result)")
            return
        }
    }

    func completeTops(_ layout: ListLayout) -> [Int] {
        layout.rows.filter(\.isComplete).map(\.frame.y)
    }

    @Test("定位列边界与行")
    func basic() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 7), scale: 1, spec: spec))
        #expect(layout.listRect == PixelRect(x: 30, y: 20, width: 100, height: 180))
        #expect(layout.background == 238)
        #expect(layout.phase == 7)
        #expect(completeTops(layout) == [27, 57, 87, 117, 147])
        let first = try #require(layout.rows.first)
        #expect(first.frame.y == -3)
        #expect(first.visible == PixelRect(x: 30, y: 20, width: 100, height: 7))
        #expect(!first.isComplete)
    }

    @Test("头像与标题区域")
    func regions() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 7), scale: 1, spec: spec))
        let row = try #require(layout.rows.first { $0.frame.y == 27 })
        #expect(row.avatar == PixelRect(x: 34, y: 34, width: 16, height: 16))
        #expect(row.title == PixelRect(x: 54, y: 31, width: 66, height: 10))
        #expect(layout.backgroundStrip(for: row).x == 120)
    }

    @Test("选中行（绿色背景）不影响定位")
    func selectedRow() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 7, selectedRowTop: 87), scale: 1, spec: spec))
        #expect(layout.listRect.width == 100)
        #expect(completeTops(layout) == [27, 57, 87, 117, 147])
    }

    @Test("相位为 0 时没有顶部残行")
    func phaseZero() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 0), scale: 1, spec: spec))
        #expect(completeTops(layout) == [20, 50, 80, 110, 140, 170])
        #expect(layout.rows.first?.frame.y == 20)
    }

    @Test("相位接近一个行高时正确折回")
    func phaseWrap() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 29), scale: 1, spec: spec))
        #expect(layout.phase == 29)
        let first = try #require(layout.rows.first)
        #expect(first.frame.y == 19)
        #expect(!first.isComplete)
        #expect(first.isRecognizable, "行顶仅被裁 1 像素，头像和标题完整，应可识别")
        #expect(completeTops(layout) == [49, 79, 109, 139, 169])
        #expect(layout.rows.last.map(\.isRecognizable) == false, "底部残行不可识别")
    }

    @Test("顶部残行不可识别；底部行头像与标题完整时可识别")
    func partialRowsRecognizability() throws {
        let layout = try #require(ListLayoutDetector.detect(makeImage(phase: 7), scale: 1, spec: spec))
        #expect(layout.rows.first.map(\.isRecognizable) == false)
        // 底部行 177..<207 被裁到 200，但头像 184..<200、标题 181..<191 均在列表区内
        #expect(layout.rows.filter(\.isRecognizable).map(\.frame.y) == [27, 57, 87, 117, 147, 177])
    }

    @Test("没有头像时返回 nil（调用方撤罩）")
    func noAvatars() {
        #expect(ListLayoutDetector.detect(makeImage(phase: 7, avatars: false), scale: 1, spec: spec) == nil)
    }

    @Test("图像过小时返回 nil")
    func tooSmall() {
        #expect(ListLayoutDetector.detect(GrayImage(width: 10, height: 10, fill: 0), scale: 1, spec: spec) == nil)
    }

    @Test("列中位数忽略少数异常行")
    func columnMedians() {
        var img = GrayImage(width: 2, height: 5, fill: 238)
        img[0, 1] = 151
        img[0, 2] = 151
        #expect(LuminanceProfile.columnMedians(img, rows: 0..<5) == [238, 238])
    }
}

@Suite("文字提取与 RGB")
struct TextMaskTests {
    let listBg = RGB(238, 238, 240)
    let green = RGB(22, 172, 113)

    @Test("普通行：黑字保留，彩色 emoji、蓝色图标、红点去除")
    func normalRow() {
        var img = RGBImage(width: 4, height: 1, fill: listBg)
        img[0, 0] = RGB(25, 25, 25)      // 黑字
        img[1, 0] = RGB(230, 50, 50)     // 红点
        img[2, 0] = RGB(70, 140, 230)    // 蓝色气泡图标
        let out = TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 4, height: 1), background: listBg)
        #expect(out[0, 0] < 40)
        #expect(out[1, 0] == 255)
        #expect(out[2, 0] == 255)
        #expect(out[3, 0] == 255)
    }

    @Test("选中行：绿底白字转为白底黑字")
    func selectedRow() {
        var img = RGBImage(width: 2, height: 1, fill: green)
        img[0, 0] = RGB(255, 255, 255)
        let out = TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 2, height: 1), background: green)
        #expect(out[0, 0] < 40)
        #expect(out[1, 0] == 255)
    }

    @Test("与背景接近的浅色像素不当作文字")
    func lowContrast() {
        var img = RGBImage(width: 1, height: 1, fill: listBg)
        img[0, 0] = RGB(220, 220, 220)
        #expect(TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 1, height: 1), background: listBg)[0, 0] == 255)
    }

    @Test("中位数取色忽略少量文字像素")
    func medianColor() {
        var img = RGBImage(width: 5, height: 1, fill: listBg)
        img[0, 0] = RGB(0, 0, 0)
        img[1, 0] = RGB(255, 0, 0)
        #expect(img.medianColor(in: PixelRect(x: 0, y: 0, width: 5, height: 1)) == listBg)
        #expect(img.medianColor(in: PixelRect(x: 9, y: 9, width: 1, height: 1)) == nil)
    }

    @Test("灰度转换")
    func gray() {
        let img = RGBImage(width: 1, height: 1, fill: listBg)
        #expect(img.gray()[0, 0] == 238)
    }
}
