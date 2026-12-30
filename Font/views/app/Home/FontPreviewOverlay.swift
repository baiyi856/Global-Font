import SwiftUI
import UIKit

extension FontPackageFile {
    var canPreview: Bool {
        switch fileName.lowercased() {
        case "keycaps.ttc", "keycapspad.ttc", "phonekeycaps.ttf", "phonepadtwo.ttf": return false
        default: return true
        }
    }
}

struct FontPreviewRequest {
    let package: FontPackage
    let origin: CGPoint
}

struct FontPreviewOverlay: View {
    @Binding var request: FontPreviewRequest?
    let store: FontPackageStore
    @State private var draft: String?

    var body: some View {
        if let request {
            PreviewPresenter(request: request, store: store, draft: draft) { editedText in
                draft = editedText
                self.request = nil
            }
            .ignoresSafeArea(.container)
        }
    }
}

private struct PreviewPresenter: UIViewRepresentable {
    let request: FontPreviewRequest
    let store: FontPackageStore
    let draft: String?
    let dismiss: (String?) -> Void

    func makeUIView(context: Context) -> PreviewPanel {
        PreviewPanel(request: request, store: store, draft: draft, dismiss: dismiss)
    }

    func updateUIView(_ uiView: PreviewPanel, context: Context) {
        uiView.updateTextColor(for: context.environment.colorScheme)
    }
}

private final class PreviewPanel: UIControl, UITextViewDelegate, NSTextStorageDelegate {
    private let card = UIView()
    private let close = UIButton(type: .system)
    private let hideKeyboard = UIButton(type: .system)
    private weak var editor: UITextView?
    private var textColor = UIColor.label
    private let origin: CGPoint
    private let dismiss: (String?) -> Void
    private var draft: String?
    private var fonts: [FontPart: UIFont] = [:]
    private var loading: Task<Void, Never>?
    private enum Phase { case initial, presented, closing }
    private var phase = Phase.initial

    init(request: FontPreviewRequest, store: FontPackageStore, draft: String?, dismiss: @escaping (String?) -> Void) {
        origin = request.origin
        self.dismiss = dismiss
        self.draft = draft
        super.init(frame: .zero)
        accessibilityViewIsModal = true
        addTarget(self, action: #selector(collapse), for: .touchUpInside)
        card.alpha = 0
        card.backgroundColor = UIColor(FontTheme.surface)
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        addSubview(card)
        close.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        close.tintColor = UIColor(FontTheme.secondaryInk)
        close.accessibilityLabel = "关闭预览"
        close.addTarget(self, action: #selector(collapse), for: .touchUpInside)
        card.addSubview(close)
        hideKeyboard.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hideKeyboard.tintColor = close.tintColor
        hideKeyboard.accessibilityLabel = "收起键盘"
        hideKeyboard.isHidden = true
        hideKeyboard.addAction(UIAction { [weak self] _ in self?.endEditing(true) }, for: .touchUpInside)
        card.addSubview(hideKeyboard)

        loading = Task { [weak self] in
            var loaded: [FontPart: UIFont] = [:]
            let files = request.package.files.filter(\.canPreview)
            for part in [FontPart.chinese, .latin, .clock, .battery, .other] {
                if part == .other && !loaded.isEmpty { break }
                var candidates = files.filter { $0.part == part }
                if let index = candidates.firstIndex(where: { $0.isStatusBarFont || $0.fileName.lowercased() == "sfui.ttf" }) {
                    candidates.swapAt(0, index)
                }
                for file in candidates {
                    guard !Task.isCancelled else { return }
                    let scaledSize = 20 * CGFloat(request.package.effectiveScale(for: file))
                    if let font = await store.previewFont(for: request.package, file: file, size: scaledSize) {
                        if part == .other {

                            loaded[.chinese] = font as UIFont
                            loaded[.latin] = font as UIFont
                        } else {
                            loaded[part] = font as UIFont
                        }
                        break
                    }
                }
            }
            guard !Task.isCancelled, let self else { return }
            fonts = loaded
            loading = nil
            setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard phase != .closing, window != nil, !bounds.isEmpty else { return }
        let area = bounds.inset(by: safeAreaInsets)
        card.bounds.size = CGSize(width: min(600, area.width * 0.89), height: min(820, area.height * 0.88))
        card.center = CGPoint(x: area.midX, y: area.midY)
        close.frame = CGRect(x: card.bounds.width - 48, y: 3, width: 44, height: 44)
        hideKeyboard.frame = close.frame.offsetBy(dx: -44, dy: 0)
        guard phase == .initial, loading == nil else { return }
        phase = .presented
        installEditor()
        card.layoutIfNeeded()
        setExpanded(false)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .presented else { return }
            self.animate(opening: true)
        }
    }

    private func setExpanded(_ open: Bool) {
        let source = convert(origin, from: nil)
        let reduced = UIAccessibility.isReduceMotionEnabled
        backgroundColor = UIColor.black.withAlphaComponent(open ? 0.35 : 0)
        card.transform = open || reduced ? .identity :
            CGAffineTransform(translationX: source.x - card.center.x, y: source.y - card.center.y)
                .scaledBy(x: 16 / card.bounds.width, y: 16 / card.bounds.height)
    }

    private func animate(opening: Bool) {
        let reduced = UIAccessibility.isReduceMotionEnabled

        UIView.animate(withDuration: reduced ? 0.16 : 0.09, delay: opening || reduced ? 0 : 0.075,
                       options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.card.alpha = opening ? 1 : 0
        }
        UIView.animate(withDuration: reduced ? 0.16 : (opening ? 0.36 : 0.30),
                       delay: 0, usingSpringWithDamping: opening ? 0.87 : 1, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.setExpanded(opening)
        } completion: { _ in
            if !opening { self.dismiss(self.draft) }
        }
    }

    @objc private func collapse() {
        guard phase != .closing else { return }
        let wasPresented = phase == .presented
        phase = .closing
        loading?.cancel()
        guard wasPresented else { return dismiss(draft) }
        endEditing(true)
        animate(opening: false)
    }

    override func accessibilityPerformEscape() -> Bool {
        collapse()
        return true
    }

    private var sample: String {
        var lines: [String] = []
        if fonts[.chinese] != nil {
            lines.append("""
            我曾梦见一场旅行
            最美的不是朝阳
            不是落日
            不是海风呼啸
            不是巴山夜雨
            而是你
            """)
        }
        if fonts[.latin] != nil {
            lines.append("""
            I dreamed of a journey.
            Not the sunrise, not the sunset,
            not the roaring sea wind, not the night rain —
            but you.
            """)
        }
        var numbers: [String] = []
        if fonts[.latin] != nil { numbers.append("1234567890") }
        if fonts[.clock] != nil { numbers.append("14:00") }
        if fonts[.battery] != nil { numbers.append("100%") }
        if !numbers.isEmpty { lines.append(numbers.joined(separator: "   ")) }
        return lines.joined(separator: "\n\n")
    }

    func updateTextColor(for scheme: ColorScheme) {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let color = UIColor(FontTheme.ink).resolvedColor(with: traits)
        guard color != textColor else { return }
        textColor = color
        editor?.textColor = color
        editor?.typingAttributes[.foregroundColor] = color
    }

    private func installEditor() {
        let editor = UITextView(frame: card.bounds.inset(by: .init(top: 46, left: 12, bottom: 14, right: 12)))
        editor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        editor.backgroundColor = .clear
        editor.accessibilityLabel = "预览文字"
        editor.keyboardDismissMode = .interactive
        editor.alwaysBounceVertical = true
        editor.delegate = self
        editor.textStorage.delegate = self
        editor.isEditable = !fonts.isEmpty
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0),
                                             with: fonts.isEmpty ? "无法读取此字体" : (draft ?? sample))
        editor.textColor = textColor
        editor.selectedRange = NSRange(location: 0, length: 0)
        self.editor = editor
        card.addSubview(editor)
    }

    func textViewDidBeginEditing(_ textView: UITextView) { hideKeyboard.isHidden = false }
    func textViewDidEndEditing(_ textView: UITextView) { hideKeyboard.isHidden = true }

    func textViewDidChange(_ textView: UITextView) {
        draft = textView.text
    }

    private static let tokens = try! NSRegularExpression(pattern: #"(\d{1,2}[:：]\d{2})|(\d+[％%])|[A-Za-z]+(?: [A-Za-z]+)*[,.]?(?: —)?|\d+"#)

    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorage.EditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), let base = fonts[.chinese] ?? fonts[.latin] ?? fonts[.clock] ?? fonts[.battery] else { return }
        let paragraph = (storage.string as NSString).paragraphRange(for: range)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        storage.addAttributes([.font: base, .paragraphStyle: style, .foregroundColor: textColor], range: paragraph)
        for match in Self.tokens.matches(in: storage.string, range: paragraph) {
            let part: FontPart = match.range(at: 1).location != NSNotFound ? .clock :
                (match.range(at: 2).location != NSNotFound ? .battery : .latin)
            if let font = fonts[part] {
                storage.addAttribute(.font, value: font, range: match.range)
            }
        }
    }
}
