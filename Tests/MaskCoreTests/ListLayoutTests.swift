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

    @Test("导航栏与列表反差低（可见区以置顶会话为主）时仍能定位")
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

    @Test("置顶区与普通区各占约一半时，列表左右缘不偏移")
    func mixedBackgrounds() throws {
        var img = makeImage(phase: 7, navBackground: 226, listBackground: 238)
        for y in 20..<107 { for x in 30..<130 where img[x, y] == 238 { img[x, y] = 230 } }
        // 普通区少量文字，使这些列的中位数落到置顶区背景
        for y in 112..<120 { for x in 80..<120 { img[x, y] = 25 } }
        let layout = try #require(ListLayoutDetector.detect(img, scale: 1, spec: spec))
        #expect(layout.listRect.x == 30)
        #expect(layout.listRect.maxX == 130)
        #expect(completeTops(layout) == [27, 57, 87, 117, 147])
    }

    /// 「折叠置顶聊天」栏高 22：上段行顶 27、57，栏 87..<109，下段行顶 109、139、169
    func makeFolded() -> GrayImage {
        var img = makeImage(phase: 7, avatars: false)
        for top in [27, 57, 109, 139, 169] {
            for y in (top + 7)..<(top + 23) { for x in 34..<50 { img[x, y] = 60 } }
        }
        return img
    }

    @Test("折叠栏上下两段分别对齐")
    func foldBar() throws {
        var folded = spec
        folded.foldBarHeight = 22
        let layout = try #require(ListLayoutDetector.detect(makeFolded(), scale: 1, spec: folded))
        #expect(layout.rows.map(\.frame.y) == [-3, 27, 57, 109, 139, 169, 199])
    }

    @Test("个别头像定位不准时不误分段")
    func outlierDoesNotSplit() throws {
        var img = makeImage(phase: 7)
        for y in 94..<100 { for x in 34..<50 { img[x, y] = 238 } }   // 行 87 的头像缺上半
        var folded = spec
        folded.foldBarHeight = 22
        let layout = try #require(ListLayoutDetector.detect(img, scale: 1, spec: folded))
        #expect(completeTops(layout) == [27, 57, 87, 117, 147])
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
        var img = RGBImage(width: 6, height: 1, fill: listBg)
        img[0, 0] = RGB(25, 25, 25)      // 黑字
        img[2, 0] = RGB(230, 50, 50)     // 红点
        img[4, 0] = RGB(70, 140, 230)    // 蓝色气泡图标
        let out = TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 6, height: 1), background: listBg)
        #expect(out[0, 0] < 40)
        for x in 1..<6 { #expect(out[x, 0] == 255) }
    }

    @Test("右侧浅色时间整段去除，普通行与选中行都适用")
    func timeRemoved() {
        for (bg, name, time) in [(listBg, RGB(25, 25, 25), RGB(165, 165, 167)), (green, RGB(255, 255, 255), RGB(192, 228, 212))] {
            var img = RGBImage(width: 8, height: 2, fill: bg)
            img[0, 0] = name
            img[5, 0] = time
            img[6, 1] = time
            let out = TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 8, height: 2), background: bg)
            #expect(out[0, 0] < 40)
            #expect(out[5, 0] == 255 && out[6, 1] == 255)
        }
    }

    @Test("emoji 的低彩度描边随整段一起去除")
    func emojiEdgeRemoved() {
        var img = RGBImage(width: 7, height: 3, fill: listBg)
        for y in 0..<3 { for x in 0..<4 { img[x, y] = RGB(97, 124, 180) } }
        img[0, 1] = RGB(100, 115, 135)   // 彩度 35，像素级过滤会当成文字
        img[6, 1] = RGB(25, 25, 25)
        let out = TextMask.render(img, rect: PixelRect(x: 0, y: 0, width: 7, height: 3), background: listBg)
        #expect(out[0, 1] == 255)
        #expect(out[6, 1] < 40)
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
