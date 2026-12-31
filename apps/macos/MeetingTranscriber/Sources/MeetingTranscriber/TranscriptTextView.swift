import AppKit
import MeetingCore
import SwiftUI

/// Self-sizing text editor that reports its selection and draws highlights behind the words.
/// SwiftUI's TextEditor only exposes selection on macOS 15 and later.
struct TranscriptTextView: NSViewRepresentable {
    var text: String
    var highlights: [TranscriptHighlight]
    var editable: Bool
    var onChange: (String) -> Void
    var onSelect: (Int, Int) -> Void
    var onFocus: () -> Void
    var onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let view = FocusTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus() }
        view.isRichText = false
        view.allowsUndo = false // Undo is handled per transcript, across lines.
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 14)
        view.textColor = .labelColor
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.parent = self
        view.isEditable = editable
        if view.string != text {
            let selection = view.selectedRange()
            context.coordinator.updating = true
            view.string = text
            view.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            context.coordinator.updating = false
        }
        guard let layout = view.layoutManager else { return }
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (text as NSString).length))
        for mark in highlights {
            guard let range = Self.utf16Range(mark.startOffset, mark.endOffset, in: text) else { continue }
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor(mark.kind.color).withAlphaComponent(0.35), forCharacterRange: range)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let measured = (text.isEmpty ? " " : text) as NSString
        let bounds = measured.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 14)])
        return CGSize(width: width, height: ceil(bounds.height) + 2)
    }

    /// Highlights count characters; AppKit counts UTF-16 units (they differ in Hindi).
    static func utf16Range(_ start: Int, _ end: Int, in text: String) -> NSRange? {
        guard start >= 0, start < end, let a = text.index(text.startIndex, offsetBy: start, limitedBy: text.endIndex),
              let b = text.index(text.startIndex, offsetBy: end, limitedBy: text.endIndex) else { return nil }
        return NSRange(a..<b, in: text)
    }

    static func characterRange(_ range: NSRange, in text: String) -> (Int, Int)? {
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length else { return nil }
        let start = ns.substring(to: range.location).count
        return (start, ns.substring(to: NSMaxRange(range)).count)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TranscriptTextView
        var updating = false
        init(_ parent: TranscriptTextView) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard !updating, let view = note.object as? NSTextView else { return }
            parent.onChange(view.string)
        }

        func textViewDidChangeSelection(_ note: Notification) {
            guard !updating, let view = note.object as? NSTextView, view.window?.firstResponder === view,
                  let (a, b) = TranscriptTextView.characterRange(view.selectedRange(), in: view.string) else { return }
            DispatchQueue.main.async { self.parent.onSelect(a, b) }
        }

        func textDidEndEditing(_ note: Notification) {
            DispatchQueue.main.async { self.parent.onEnd() }
        }
    }
}

private final class FocusTextView: NSTextView {
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { self.onFocus?() } }
        return ok
    }
}

extension HighlightKind {
    var color: Color {
        switch self {
        case .important: return .yellow
        case .action: return .green
        case .question: return .blue
        }
    }

    var symbol: String {
        switch self {
        case .important: return "star"
        case .action: return "checkmark.circle"
        case .question: return "questionmark.circle"
        }
    }
}
