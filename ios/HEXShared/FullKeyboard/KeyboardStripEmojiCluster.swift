import UIKit

/// Renders 2 or 3 compact tappable emoji suggestions inside a single strip slot (typically the
/// trailing slot, matching Apple's predictive strip), stepping down `3 -> 2 -> 1` on narrow
/// slots so each hit target stays at least `minimumItemWidth` points wide.
final class KeyboardStripEmojiCluster: UIView {
    static let minimumItemWidth: CGFloat = 32

    /// How many emoji from a cluster of `total` fit in `slotWidth` without shrinking below
    /// `minimumItemWidth` per target. Always keeps at least 1 when `total > 0`.
    static func visibleCount(for total: Int, slotWidth: CGFloat) -> Int {
        guard total > 0 else { return 0 }
        guard slotWidth > 0 else { return min(total, 3) }
        return min(total, max(1, Int(floor(slotWidth / minimumItemWidth))))
    }

    var textCenterY: CGFloat? { didSet { if textCenterY != oldValue { setNeedsLayout() } } }
    var chipHeight: CGFloat? { didSet { if chipHeight != oldValue { setNeedsLayout() } } }
    var pillInset: CGFloat = 0.5 { didSet { if pillInset != oldValue { setNeedsLayout() } } }
    var onSelect: ((KeyboardSuggestion) -> Void)?

    private let itemButtons: [ItemButton] = [ItemButton(), ItemButton(), ItemButton()]
    private var items: [KeyboardSuggestion] = []
    private var palette = FullKeyboardPalette(isDark: false)

    /// The suggestions currently shown as tappable targets after narrow-slot step-down.
    var visibleSuggestions: [KeyboardSuggestion] {
        guard !isHidden, isUserInteractionEnabled else { return [] }
        return Array(items.prefix(Self.visibleCount(for: items.count, slotWidth: bounds.width)))
    }

    /// Frames of the visible emoji hit targets in this view's coordinates (for layout tests).
    var visibleButtonFrames: [CGRect] {
        guard !isHidden, isUserInteractionEnabled else { return [] }
        let count = Self.visibleCount(for: items.count, slotWidth: bounds.width)
        return itemButtons.prefix(count).map(\.frame)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isHidden = true
        for (idx, button) in itemButtons.enumerated() {
            button.tag = idx
            button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with suggestions: [KeyboardSuggestion], palette: FullKeyboardPalette) {
        self.items = Array(suggestions.prefix(3))
        self.palette = palette
        isUserInteractionEnabled = !items.isEmpty
        applyButtons()
        setNeedsLayout()
    }

    override var isUserInteractionEnabled: Bool {
        didSet {
            if !isUserInteractionEnabled {
                accessibilityElements = nil
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyButtons()
    }

    private func applyButtons() {
        let count = Self.visibleCount(for: items.count, slotWidth: bounds.width)
        let width = count > 0 ? bounds.width / CGFloat(count) : 0
        let font: UIFont = count >= 3 ? Self.compactFont : Self.regularFont
        var visibleA11y: [Any] = []
        for (idx, button) in itemButtons.enumerated() {
            if idx < count {
                let suggestion = items[idx]
                button.isHidden = false
                button.isUserInteractionEnabled = true
                button.textCenterY = textCenterY
                button.chipHeight = chipHeight
                button.pillInset = pillInset
                button.configure(with: suggestion, font: font, palette: palette)
                button.frame = CGRect(x: CGFloat(idx) * width, y: 0, width: width, height: bounds.height)
                visibleA11y.append(button)
            } else {
                button.isHidden = true
                button.isUserInteractionEnabled = false
                button.configure(with: nil, font: font, palette: palette)
            }
        }
        accessibilityElements = (visibleA11y.isEmpty || !isUserInteractionEnabled) ? nil : visibleA11y
    }

    @objc private func handleTap(_ sender: ItemButton) {
        let visible = visibleSuggestions
        guard sender.tag < visible.count else { return }
        onSelect?(visible[sender.tag])
    }

    private static let regularFont = UIFont.systemFont(ofSize: 22, weight: .regular)
    private static let compactFont = UIFont.systemFont(ofSize: 20, weight: .regular)

    private final class ItemButton: UIControl {
        var textCenterY: CGFloat? { didSet { if textCenterY != oldValue { setNeedsLayout() } } }
        var chipHeight: CGFloat? { didSet { if chipHeight != oldValue { setNeedsLayout() } } }
        var pillInset: CGFloat = 0.5 { didSet { if pillInset != oldValue { setNeedsLayout() } } }

        private let pillView = UIView()
        private let label = UILabel()
        private var palette = FullKeyboardPalette(isDark: false)

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            backgroundColor = .clear
            isAccessibilityElement = true
            accessibilityTraits = .button

            pillView.isUserInteractionEnabled = false
            pillView.isHidden = true
            pillView.layer.cornerCurve = .circular
            addSubview(pillView)

            label.isUserInteractionEnabled = false
            label.textAlignment = .center
            addSubview(label)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isHighlighted: Bool {
            didSet {
                guard isHighlighted != oldValue else { return }
                pillView.isHidden = !isHighlighted
                pillView.backgroundColor = palette.stripPillPressedFill
                setNeedsLayout()
            }
        }

        func configure(with suggestion: KeyboardSuggestion?, font: UIFont, palette: FullKeyboardPalette) {
            self.palette = palette
            label.text = suggestion?.displayText
            label.font = font
            accessibilityLabel = suggestion?.accessibilityName ?? suggestion?.displayText
            pillView.isHidden = !isHighlighted
            pillView.backgroundColor = palette.stripPillPressedFill
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let midY = textCenterY ?? bounds.height * 0.5
            let measured = label.sizeThatFits(CGSize(width: bounds.width, height: bounds.height))
            let w = min(bounds.width, ceil(measured.width))
            let h = ceil(measured.height)
            label.frame = CGRect(x: (bounds.width - w) / 2, y: midY - h / 2, width: w, height: h)

            if !pillView.isHidden {
                let pillH = min(bounds.height - 2 * pillInset, chipHeight ?? (bounds.height - 2 * pillInset))
                let pillW = max(28, bounds.width - 2)
                pillView.frame = CGRect(x: (bounds.width - pillW) / 2, y: midY - pillH / 2, width: pillW, height: pillH)
                pillView.layer.cornerRadius = pillH / 2
            }
        }
    }
}
