import AppKit
import SwiftUI

/// One line to write in, whose letters never move up or down.
///
/// The system's text field lays its line out again on every key once the text is longer than
/// the field, and rounds it to a different pixel each time, so the line shakes while typing.
/// This one scrolls sideways only. It also keeps the caret clear of both ends.
struct LineField: View {
    @Binding var text: String
    let hint: String
    /// Changes to put the keyboard here.
    var focus = 0
    var isOn = true
    var onFocus: (Bool) -> Void = { _ in }
    let onSubmit: () -> Void

    static let height: CGFloat = 20
    /// Room for the caret at each end, inside the field.
    fileprivate static let inset: CGFloat = 2
    /// Another color while filming, to tell it from the letters.
    nonisolated(unsafe) static var caret = LineText.ink

    var body: some View {
        Line(field: self).frame(height: Self.height)
            .background(alignment: .leading) {
                if text.isEmpty {
                    Text(hint).font(.system(size: 13)).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(1)
                        .padding(.leading, Self.inset).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

private struct Line: NSViewRepresentable {
    let field: LineField

    func makeCoordinator() -> Keeper { Keeper(field) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(), clip = SidewaysClip()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.drawsBackground = false
        (scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (false, false)
        (scroll.verticalScrollElasticity, scroll.horizontalScrollElasticity) = (.none, .none)

        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: LineField.height))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.lineFragmentPadding = 0
        let view = LineText(frame: NSRect(x: 0, y: 0, width: 10, height: LineField.height), textContainer: container)
        view.textContainerInset = NSSize(width: LineField.inset, height: (LineField.height - LineText.lineHeight) / 2)
        (view.isHorizontallyResizable, view.isVerticallyResizable) = (true, false)
        view.minSize = NSSize(width: 0, height: LineField.height)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: LineField.height)
        view.autoresizingMask = [.height]
        (view.isRichText, view.drawsBackground, view.allowsUndo) = (false, false, true)
        // It goes to a terminal, so it stays exactly as typed.
        (view.isAutomaticQuoteSubstitutionEnabled, view.isAutomaticDashSubstitutionEnabled, view.isAutomaticTextReplacementEnabled) = (false, false, false)
        (view.isAutomaticSpellingCorrectionEnabled, view.isContinuousSpellCheckingEnabled) = (false, false)
        view.defaultParagraphStyle = LineText.style
        view.typingAttributes = LineText.look
        view.insertionPointColor = LineField.caret
        view.delegate = context.coordinator
        view.onFocus = { [keeper = context.coordinator] in keeper.field.onFocus($0) }
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? LineText else { return }
        let keeper = context.coordinator, wanted = field.focus != keeper.field.focus, closes = !field.isOn && keeper.field.isOn
        keeper.field = field
        view.setAccessibilityLabel(field.hint)
        view.minSize.width = scroll.contentSize.width
        if view.string != field.text, !view.hasMarkedText() {
            view.textStorage?.setAttributedString(NSAttributedString(string: field.text, attributes: LineText.look))
            view.sizeToFit()
            view.setSelectedRange(NSRange(location: (field.text as NSString).length, length: 0))
        }
        // After this update, since taking the keyboard changes state.
        if wanted { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        if closes { DispatchQueue.main.async { if view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) } } }
    }

    final class Keeper: NSObject, NSTextViewDelegate {
        var field: LineField
        init(_ field: LineField) { self.field = field }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? LineText else { return }
            view.typingAttributes = LineText.look
            field.text = view.string
        }
        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
            field.onSubmit()
            return true
        }
        /// Several lines pasted at once become one.
        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            guard let text, text.contains(where: \.isNewline) else { return true }
            view.insertText(text.split(whereSeparator: \.isNewline).joined(separator: " "), replacementRange: range)
            return false
        }
    }
}

/// Never scrolls up or down, whatever asks it to.
private final class SidewaysClip: NSClipView {
    override func constrainBoundsRect(_ bounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(bounds)
        bounds.origin.y = 0
        return bounds
    }
}

fileprivate final class LineText: NSTextView {
    static let lineHeight: CGFloat = 16
    static let ink = NSColor(Color.ink)
    /// The same height for every script and symbol, or a taller one would push the line down.
    static let style: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        (style.minimumLineHeight, style.maximumLineHeight, style.lineBreakMode) = (lineHeight, lineHeight, .byClipping)
        return style
    }()
    static let look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink, .paragraphStyle: style]
    var onFocus: (Bool) -> Void = { _ in }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { let done = super.becomeFirstResponder(); if done { onFocus(true) }; return done }
    override func resignFirstResponder() -> Bool { let done = super.resignFirstResponder(); if done { onFocus(false) }; return done }
}
