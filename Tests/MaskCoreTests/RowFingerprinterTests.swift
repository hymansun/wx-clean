import Testing
@testable import MaskCore

@Suite("行指纹提取")
struct RowFingerprinterTests {
    let listBg = RGB(238, 238, 240)
    let green = RGB(22, 172, 113)
    let row = ListRow(
        index: 0,
        frame: PixelRect(x: 0, y: 0, width: 200, height: 60),
        visible: PixelRect(x: 0, y: 0, width: 200, height: 60),
        avatar: PixelRect(x: 6, y: 12, width: 36, height: 36),
        title: PixelRect(x: 50, y: 8, width: 120, height: 20),
        isRecognizable: true
    )

    /// 画一行：头像为斜向渐变图案，标题为几段“笔画”
    func render(background: RGB, text: RGB, badge: Bool = false, avatarShift: Int = 0) -> RGBImage {
        var img = RGBImage(width: 200, height: 60, fill: background)
        for y in 12..<48 {
            for x in 6..<42 {
                let v = UInt8(((x + avatarShift) * 7 + y * 3) % 200 + 20)
                img[x, y] = RGB(v, v / 2, 255 - v)
            }
        }
        for (x0, w) in [(52, 6), (62, 10), (78, 4), (88, 12), (106, 8)] {
            for y in 12..<24 { for x in x0..<(x0 + w) { img[x, y] = text } }
        }
        if badge {
            for y in 8..<20 { for x in 34..<46 { img[x, y] = RGB(240, 60, 60) } }
        }
        return img
    }

    func fp(_ rgb: RGBImage, _ bg: RGB) -> RowFingerprint {
        RowFingerprinter.fingerprint(gray: rgb.gray(), rgb: rgb, row: row, background: bg)
    }

    @Test("未读角标不影响指纹")
    func badgeInvariant() {
        let a = fp(render(background: listBg, text: RGB(25, 25, 25)), listBg)
        let b = fp(render(background: listBg, text: RGB(25, 25, 25), badge: true), listBg)
        #expect(a.distance(to: b).avatar == 0)
        #expect(a.distance(to: b).name == 0)
    }

    @Test("选中（绿底白字）与普通状态的名称指纹一致")
    func selectionInvariant() {
        let normal = fp(render(background: listBg, text: RGB(25, 25, 25)), listBg)
        let selected = fp(render(background: green, text: RGB(255, 255, 255)), green)
        #expect(normal.distance(to: selected).name <= 2)
        #expect(normal.distance(to: selected).avatar <= 2)
    }

    @Test("不同头像可区分")
    func avatarsDiffer() {
        let a = fp(render(background: listBg, text: RGB(25, 25, 25)), listBg)
        let b = fp(render(background: listBg, text: RGB(25, 25, 25), avatarShift: 17), listBg)
        #expect(a.distance(to: b).avatar > 6)
    }
}
