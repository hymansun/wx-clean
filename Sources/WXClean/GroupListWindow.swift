import AppKit
import MaskCore

/// 屏蔽名单编辑窗口：一行一个群名
@MainActor
final class GroupListWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let textView: NSTextView
    private let onSave: (String) -> Bool

    init(text: String, onSave: @escaping (String) -> Bool) {
        self.onSave = onSave
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as? NSTextView ?? NSTextView()
        super.init()
        window.title = "屏蔽名单"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 340, height: 260)

        let hint = NSTextField(wrappingLabelWithString: "一行一个群名，需与微信列表里显示的完整名称一致（空格和 emoji 不影响）。"
            + "列表里显示为“…”结尾的，把省略号一起写上，或用菜单里的「从当前列表添加」。")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 12)
        textView.string = text
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 14)
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        scroll.borderType = .bezelBorder
        let save = NSButton(title: "保存", target: self, action: #selector(save))
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        let buttons = NSStackView(views: [cancel, save])
        let stack = NSStackView(views: [hint, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window.contentView = stack
        NSLayoutConstraint.activate([
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        window.setContentSize(NSSize(width: 420, height: 400))
        window.center()
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    @objc private func save() { if onSave(textView.string) { window.close() } }
    @objc private func cancel() { window.close() }
}
