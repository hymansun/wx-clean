/// 从一行中提取指纹（V4）。
/// - 头像：灰度，内缩去掉圆角处的背景；右上角未读角标区域置为常量
/// - 名称：TextMask 输出的白底黑字图（对选中、悬停背景和彩色图标不敏感）
/// 时间、预览、免打扰铃铛不参与。
public enum RowFingerprinter {
    public static let avatarInset = 3
    /// 角标遮蔽区：头像宽度的右侧 45%、高度的上方 35%
    public static let badgeWidthFraction = 0.45
    public static let badgeHeightFraction = 0.35

    public static func avatarImage(_ gray: GrayImage, row: ListRow) -> GrayImage {
        let a = row.avatar
        let i = avatarInset
        var img = gray.cropped(to: PixelRect(x: a.x + i, y: a.y + i, width: max(1, a.width - 2 * i), height: max(1, a.height - 2 * i)))
        let x0 = Int(Double(img.width) * (1 - badgeWidthFraction))
        let y1 = Int(Double(img.height) * badgeHeightFraction)
        if x0 < img.width && y1 > 0 {
            for y in 0..<y1 {
                for x in x0..<img.width { img[x, y] = 128 }
            }
        }
        return img
    }

    public static func nameImage(_ rgb: RGBImage, row: ListRow, background: RGB) -> GrayImage {
        TextMask.render(rgb, rect: row.title, background: background)
    }

    public static func fingerprint(gray: GrayImage, rgb: RGBImage, row: ListRow, background: RGB) -> RowFingerprint {
        RowFingerprint(avatarImage: avatarImage(gray, row: row), nameImage: nameImage(rgb, row: row, background: background))
    }
}
