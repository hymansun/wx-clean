/// 会话列表的版式常量，单位为点。按微信版本维护，与版本门控一起使用。
public struct LayoutSpec: Sendable, Equatable {
    /// 窗口顶部到列表首行的高度（搜索栏区域）
    public var headerHeight: Double
    public var rowHeight: Double
    /// 头像左缘距列表左缘
    public var avatarInsetX: Double
    public var avatarSize: Double
    /// 名称区左缘距列表左缘
    public var nameInsetX: Double
    /// 名称区右缘距列表右缘（避开时间）
    public var nameRightMargin: Double
    /// 标题文字带相对行顶的上下边
    public var titleBandTop: Double
    public var titleBandBottom: Double
    /// 导航栏宽度的合理范围
    public var navWidthRange: ClosedRange<Double>
    public var minListWidth: Double
    /// 置顶区与普通区之间「折叠置顶聊天」栏的高度，比普通行矮，会让上下两段的行错位
    public var foldBarHeight: Double

    public init(
        headerHeight: Double = 52,
        rowHeight: Double = 65,
        avatarInsetX: Double = 12,
        avatarSize: Double = 36,
        nameInsetX: Double = 57,
        nameRightMargin: Double = 41,
        titleBandTop: Double = 13,
        titleBandBottom: Double = 34,
        navWidthRange: ClosedRange<Double> = 40...100,
        minListWidth: Double = 200,
        foldBarHeight: Double = 48
    ) {
        self.headerHeight = headerHeight
        self.rowHeight = rowHeight
        self.avatarInsetX = avatarInsetX
        self.avatarSize = avatarSize
        self.nameInsetX = nameInsetX
        self.nameRightMargin = nameRightMargin
        self.titleBandTop = titleBandTop
        self.titleBandBottom = titleBandBottom
        self.navWidthRange = navWidthRange
        self.minListWidth = minListWidth
        self.foldBarHeight = foldBarHeight
    }

    /// 微信 4.1.13 实测（2026-12-16，scale 2）
    public static let wechat4_1 = LayoutSpec()
}

public struct ListRow: Sendable, Equatable {
    public let index: Int
    /// 整行，可能超出列表可见区
    public let frame: PixelRect
    /// 与列表可见区的交集
    public let visible: PixelRect
    public let avatar: PixelRect
    public let title: PixelRect
    /// 头像和标题区都完整可见，可以做识别。行顶或行底被裁掉几个像素不影响。
    public let isRecognizable: Bool

    public init(index: Int, frame: PixelRect, visible: PixelRect, avatar: PixelRect, title: PixelRect, isRecognizable: Bool) {
        self.index = index
        self.frame = frame
        self.visible = visible
        self.avatar = avatar
        self.title = title
        self.isRecognizable = isRecognizable
    }

    public var isComplete: Bool { visible == frame }
    /// 标题完整可见，可以做 OCR（头像可以被裁）
    public var isTitleVisible: Bool { visible.contains(title) }
}

public struct ListLayout: Sendable, Equatable {
    public let scale: Double
    /// 会话列表可见区（不含顶部搜索栏）
    public let listRect: PixelRect
    /// 列表背景灰度
    public let background: UInt8
    /// 行顶相对列表顶的偏移，0..<rowHeight 像素
    public let phase: Double
    /// 每行右侧留白条的横向范围，用于取行背景色
    public let backgroundStripX: Range<Int>
    public let rows: [ListRow]

    public func backgroundStrip(for row: ListRow) -> PixelRect {
        let inset = max(1, row.visible.height / 8)
        return PixelRect(
            x: backgroundStripX.lowerBound,
            y: row.visible.y + inset,
            width: backgroundStripX.count,
            height: max(1, row.visible.height - 2 * inset)
        )
    }
}

public enum ListLayoutDetector {
    /// 从窗口灰度图中定位会话列表及每一行。
    /// - 列边界：按列取中位数（对选中行、悬停行和稀疏文字不敏感）
    /// - 行背景：逐行取右侧留白条中位数（选中行为绿色时仍可正确判断头像）
    /// - 行相位：头像块中心对行高取模后的中位数
    /// - Returns: 无法可靠定位时返回 nil，调用方应撤罩
    /// 布局识别失败的原因（诊断用）
    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        case imageTooSmall(width: Int, height: Int)
        case navEdgeNotFound(navBackground: UInt8, scanned: [UInt8])
        case listTooNarrow
        case listRightEdgeNotFound(background: UInt8, scanned: [UInt8])
        case avatarColumnInvalid
        case noAvatarBlocks(candidateHeights: [Int], avatarPx: Int)

        public var description: String {
            switch self {
            case let .imageTooSmall(w, h): return "图像太小 \(w)×\(h)"
            case let .navEdgeNotFound(bg, scanned): return "找不到导航栏右缘（导航背景 \(bg)，扫描区中位数每 4 列：\(scanned)）"
            case .listTooNarrow: return "列表太窄"
            case let .listRightEdgeNotFound(bg, scanned): return "找不到列表右缘（列表背景 \(bg)，扫描区中位数每 8 列：\(scanned)）"
            case .avatarColumnInvalid: return "头像列无效"
            case let .noAvatarBlocks(hs, a): return "没有头像块（候选块高度 \(hs)，期望 \(Int(0.55 * Double(a)))–\(Int(1.25 * Double(a)))）"
            }
        }
    }

    public static func detect(_ image: GrayImage, scale s: Double, spec: LayoutSpec = .wechat4_1) -> ListLayout? {
        try? analyze(image, scale: s, spec: spec).get()
    }

    /// 与 detect 相同，失败时给出原因
    public static func analyze(_ image: GrayImage, scale s: Double, spec: LayoutSpec = .wechat4_1) -> Result<ListLayout, Failure> {
        let w = image.width, h = image.height
        func px(_ pt: Double) -> Int { Int((pt * s).rounded()) }
        let headerBottom = px(spec.headerHeight)
        let rowH = spec.rowHeight * s
        guard w > 0, h > 0, s > 0, headerBottom + Int(rowH) < h else { return .failure(.imageTooSmall(width: w, height: h)) }

        let medians = LuminanceProfile.columnMedians(image, rows: headerBottom..<h)

        // 1. 导航栏右缘 = 列表左缘
        let navProbe = max(0, px(4))..<max(px(4) + 1, px(spec.navWidthRange.lowerBound / 2))
        let navBg = median(Array(medians[navProbe]))
        let navMin = px(spec.navWidthRange.lowerBound)
        let navMax = min(w, px(spec.navWidthRange.upperBound))
        // 置顶会话的背景（230）比普通会话（238）深，与导航栏（227）只差 3 级：
        // 常规阈值与低阈值 + 更长连续宽度各找一次，取靠左者：低反差时常规阈值会越过真正的边缘落到头像列上
        let strictX0 = firstStableChange(medians, from: navMin, to: navMax, reference: navBg, minDelta: 3, length: max(2, px(4)))
        let looseX0 = firstStableChange(medians, from: navMin, to: navMax, reference: navBg, minDelta: 1, length: max(4, px(8)))
        guard let edgeX0 = [strictX0, looseX0].compactMap({ $0 }).min() else {
            let scanned = navMin < navMax ? stride(from: navMin, to: navMax, by: 4).map { medians[$0] } : []
            return .failure(.navEdgeNotFound(navBackground: navBg, scanned: scanned))
        }

        // 2. 列表背景：列表左缘与头像之间的留白
        let bgEnd = edgeX0 + max(2, px(spec.avatarInsetX) - 2)
        guard bgEnd <= w else { return .failure(.listTooNarrow) }
        let background = median(Array(medians[(edgeX0 + 1)..<bgEnd]))
        // 置顶、普通、选中行背景各不相同，单一背景色不能代表整列：以每行左侧留白为该行参照色
        let gutter = (edgeX0 + (bgEnd - edgeX0) / 2)..<bgEnd
        let sampledRows = stride(from: headerBottom, to: h, by: 2).map { y in
            (y: y, background: Int(median(gutter.map { image[$0, y] })))
        }
        /// 该列与所在行背景不同的行是否过半
        func leavesBackground(_ x: Int, tolerance: Int) -> Bool {
            sampledRows.reduce(0) { $0 + (abs(Int(image[x, $1.y]) - $1.background) > tolerance ? 1 : 0) } * 2 > sampledRows.count
        }
        // 边缘有 1–2 列过渡色，推进到真正的列表背景，避免头像区随阈值不同偏移 1–2 px
        let listX0 = (edgeX0..<min(bgEnd, edgeX0 + px(3))).first { !leavesBackground($0, tolerance: 1) } ?? edgeX0

        // 3. 列表右缘：连续多列都偏离各行背景处
        guard let listX1 = firstRun(from: listX0 + px(spec.minListWidth), to: w, length: max(2, px(8)), where: { leavesBackground($0, tolerance: 3) }) else {
            let from = min(w, listX0 + px(spec.minListWidth))
            let scanned = from < w ? stride(from: from, to: w, by: 8).map { medians[$0] } : []
            return .failure(.listRightEdgeNotFound(background: background, scanned: scanned))
        }
        let listRect = PixelRect(x: listX0, y: headerBottom, width: listX1 - listX0, height: h - headerBottom)

        // 4. 逐行背景
        let stripX = max(listX0, listX1 - px(10))..<max(listX0 + 1, listX1 - px(3))
        var lineBg = [UInt8](repeating: background, count: h)
        var strip = [UInt8]()
        for y in headerBottom..<h {
            strip.removeAll(keepingCapacity: true)
            for x in stripX { strip.append(image[x, y]) }
            lineBg[y] = median(strip)
        }

        // 5. 头像块
        let ax0 = listX0 + px(spec.avatarInsetX)
        let ax1 = min(listX1, ax0 + px(spec.avatarSize))
        guard ax1 > ax0 else { return .failure(.avatarColumnInvalid) }
        var ink = [Double](repeating: 0, count: h)
        for y in headerBottom..<h {
            let bg = Int(lineBg[y])
            var n = 0
            for x in ax0..<ax1 where abs(Int(image[x, y]) - bg) > 25 { n += 1 }
            ink[y] = Double(n) / Double(ax1 - ax0)
        }
        let avatarPx = Double(px(spec.avatarSize))
        let candidates = merge(LuminanceProfile.spans(ink, where: { $0 > 0.15 }, minLength: 2), maxGap: px(3))
        let blocks = candidates
            .filter { b in
                Double(b.count) >= 0.55 * avatarPx && Double(b.count) <= 1.25 * avatarPx
                    && b.lowerBound > headerBottom && b.upperBound < h
            }
        guard !blocks.isEmpty else {
            return .failure(.noAvatarBlocks(candidateHeights: candidates.prefix(16).map(\.count), avatarPx: Int(avatarPx)))
        }

        // 6. 行相位。列表中间有「折叠置顶聊天」栏时，上下两段相位不同，分别计算
        let centers = blocks.map { Double($0.lowerBound + $0.upperBound) / 2 }
        let sections = splitSections(centers, rowHeight: rowH, barHeight: spec.foldBarHeight * s, tolerance: 2 * s)
        let tops = rowTops(sections, rowHeight: rowH, barHeight: spec.foldBarHeight * s, from: Double(headerBottom), to: Double(h))
        var phase = (sections[sections.count - 1].top - Double(headerBottom)).truncatingRemainder(dividingBy: rowH)
        if phase < 0 { phase += rowH }

        // 7. 生成行
        let nameX0 = listX0 + px(spec.nameInsetX)
        let nameX1 = max(nameX0 + 1, listX1 - px(spec.nameRightMargin))
        let titleH = px(spec.titleBandBottom - spec.titleBandTop)
        var rows: [ListRow] = []
        for top in tops {
            let frame = PixelRect(x: listX0, y: Int(top.rounded()), width: listX1 - listX0, height: Int(rowH.rounded()))
            if frame.maxY > headerBottom {
                let avatar = PixelRect(x: ax0, y: Int((top + rowH / 2 - avatarPx / 2).rounded()), width: ax1 - ax0, height: Int(avatarPx))
                let title = PixelRect(x: nameX0, y: Int((top + spec.titleBandTop * s).rounded()), width: nameX1 - nameX0, height: titleH)
                rows.append(ListRow(
                    index: rows.count,
                    frame: frame,
                    visible: intersect(frame, listRect),
                    avatar: avatar,
                    title: title,
                    isRecognizable: listRect.contains(avatar) && listRect.contains(title)
                ))
            }
        }
        return .success(ListLayout(scale: s, listRect: listRect, background: background, phase: phase, backgroundStripX: stripX, rows: rows))
    }

    // MARK: - 行分段

    /// 相位一致的一段行：top 为段内某一行的行顶，lastTop 为段内最后一个头像所在行的行顶
    struct Section: Equatable {
        let top: Double
        let lastTop: Double
    }

    /// 以循环中位数求相位，返回首行行顶与相位一致的头像数
    static func fit(_ centers: ArraySlice<Double>, rowHeight: Double, tolerance: Double) -> (top: Double, inliers: Int) {
        guard let reference = centers.first else { return (0, 0) }
        func fold(_ v: Double) -> Double { v - (v / rowHeight).rounded() * rowHeight }
        let deviations = centers.map { fold($0 - reference) }
        let shift = median(deviations)
        return (reference + shift - rowHeight / 2, deviations.filter { abs(fold($0 - shift)) <= tolerance }.count)
    }

    /// 只有两段的相位差正好等于折叠栏造成的错位、且能解释更多头像时才分段；单个头像定位不准不会触发。
    static func splitSections(_ centers: [Double], rowHeight: Double, barHeight: Double, tolerance: Double) -> [Section] {
        func section(_ part: ArraySlice<Double>, top: Double) -> Section {
            let last = part.last ?? 0
            return Section(top: top, lastTop: top + ((last - rowHeight / 2 - top) / rowHeight).rounded() * rowHeight)
        }
        let whole = fit(centers[...], rowHeight: rowHeight, tolerance: tolerance)
        var bestInliers = whole.inliers
        var best = [section(centers[...], top: whole.top)]
        for k in centers.indices.dropFirst() {
            let upper = fit(centers[..<k], rowHeight: rowHeight, tolerance: tolerance)
            let lower = fit(centers[k...], rowHeight: rowHeight, tolerance: tolerance)
            let offset = lower.top - upper.top - barHeight
            let error = abs(offset - (offset / rowHeight).rounded() * rowHeight)
            guard error <= tolerance, upper.inliers + lower.inliers > bestInliers else { continue }
            bestInliers = upper.inliers + lower.inliers
            best = [section(centers[..<k], top: upper.top), section(centers[k...], top: lower.top)]
        }
        return best
    }

    /// 展开为所有行顶（含上下残行）。两段之间没有检测到头像的行归下段。
    static func rowTops(_ sections: [Section], rowHeight: Double, barHeight: Double, from: Double, to: Double) -> [Double] {
        var tops: [Double] = []
        for (i, section) in sections.enumerated() {
            let lower = i == 0 ? from - rowHeight : sections[i - 1].lastTop + rowHeight + barHeight - rowHeight / 4
            let upper = i == sections.count - 1 ? to : section.lastTop + rowHeight / 2
            var top = section.top - ((section.top - lower) / rowHeight).rounded(.down) * rowHeight
            while top < upper {
                tops.append(top)
                top += rowHeight
            }
        }
        return tops
    }

    // MARK: - 工具

    /// 首个连续 length 个都满足条件的起点
    static func firstRun(from: Int, to: Int, length: Int, where matches: (Int) -> Bool) -> Int? {
        var count = 0
        for x in max(0, from)..<max(0, from, to) {
            count = matches(x) ? count + 1 : 0
            if count == length { return x - length + 1 }
        }
        return nil
    }

    static func firstStableChange(_ values: [UInt8], from: Int, to: Int, reference: UInt8, minDelta: Int, length: Int) -> Int? {
        var x = max(0, from)
        while x < to && x + length <= values.count {
            var stable = true
            for k in 0..<length where abs(Int(values[x + k]) - Int(reference)) <= minDelta {
                stable = false
                break
            }
            if stable { return x }
            x += 1
        }
        return nil
    }

    static func merge(_ spans: [Range<Int>], maxGap: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for s in spans {
            if let last = out.last, s.lowerBound - last.upperBound <= maxGap {
                out[out.count - 1] = last.lowerBound..<s.upperBound
            } else {
                out.append(s)
            }
        }
        return out
    }

    static func intersect(_ a: PixelRect, _ b: PixelRect) -> PixelRect {
        let x0 = max(a.x, b.x), y0 = max(a.y, b.y)
        let x1 = min(a.maxX, b.maxX), y1 = min(a.maxY, b.maxY)
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    static func median(_ values: [UInt8]) -> UInt8 {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }
}
