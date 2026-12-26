import CoreGraphics

/// 微信在后台时，鼠标一旦停在它露出的部分上，下一次点击就会把它提到最前。
/// 系统先提窗口、后发激活通知，因此要在点击之前就把遮罩提到浮动层级。
public enum HoverRule {
    /// - Parameters:
    ///   - covering: 位于微信窗口之上的其他应用窗口
    ///   - wasHovering: 上一次的判断。按住鼠标期间保持不变：可能正在点击微信，也可能正拖着别的窗口经过
    public static func isHovering(cursor: CGPoint, target: CGRect, covering: [CGRect], buttonDown: Bool, wasHovering: Bool) -> Bool {
        if buttonDown { return wasHovering }
        return target.contains(cursor) && !covering.contains { $0.contains(cursor) }
    }
}
