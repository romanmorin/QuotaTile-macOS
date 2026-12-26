import AppKit

public struct StripWindow: Equatable, Sendable {
    public let duration: String
    public let remaining: String
    public let reset: String
    public let value: Double?
    public let accessibility: String
    public init(duration: String, remaining: String, reset: String, value: Double?, accessibility: String) {
        self.duration = duration; self.remaining = remaining; self.reset = reset
        self.value = value; self.accessibility = accessibility
    }
}

@MainActor private final class RailView: NSView {
    var value: Double? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill(); NSBezierPath(rect: bounds).fill()
        if let value, UsageSeverity(remaining: value) != .unavailable {
            UsageSeverity(remaining: value).color.setFill()
            let fillWidth = value == 0 ? 2 : bounds.width * value / 100
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: fillWidth, height: bounds.height)).fill()
        }
    }
}

@MainActor private final class SegmentView: NSView {
    let duration = NSTextField(labelWithString: "")
    let remaining = NSTextField(labelWithString: "")
    let reset = NSTextField(labelWithString: "")
    let rail = RailView()
    var requiredWidth: CGFloat { max(ceil(duration.fittingSize.width) + ceil(remaining.fittingSize.width) + 10, ceil(reset.fittingSize.width)) }
    override init(frame: NSRect) {
        super.init(frame: frame)
        duration.font = .systemFont(ofSize: 11, weight: .medium)
        remaining.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        reset.font = .systemFont(ofSize: 10)
        for label in [duration, remaining, reset] {
            label.textColor = .labelColor
            label.lineBreakMode = .byClipping
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(label)
        }
        addSubview(rail)
        setAccessibilityElement(true); setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
    }
    required init?(coder: NSCoder) { nil }
    func update(_ value: StripWindow) {
        duration.stringValue = value.duration; remaining.stringValue = value.remaining; reset.stringValue = value.reset
        rail.value = value.value; rail.isHidden = UsageSeverity(remaining: value.value) == .unavailable
        setAccessibilityLabel(value.accessibility)
    }
    override func layout() {
        super.layout()
        let right = ceil(remaining.fittingSize.width)
        duration.frame = NSRect(x: 0, y: 17, width: ceil(duration.fittingSize.width), height: 13)
        remaining.frame = NSRect(x: bounds.width - right, y: 17, width: right, height: 13)
        reset.frame = NSRect(x: 0, y: 3, width: bounds.width, height: 13)
        rail.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 2)
    }
}

/// Public AppKit content shared by the account-free allocation probe and app.
/// The enclosing Touch Bar owns the available width; this view never probes hardware.
@MainActor open class UsageStripView: NSView {
    private var values: [StripWindow] = []
    private var segments: [SegmentView] = []
    private let empty = NSTextField(labelWithString: "")
    private var fallback: (full: String, compact: String, fullWidth: CGFloat)?
    private let pager = NSButton(title: "", target: nil, action: nil)
    public private(set) var page = 0
    public private(set) var paging = false
    public private(set) var essentialTextFits = true
    public var onLayout: ((CGFloat, CGFloat, Bool, Bool) -> Void)?
    public var pageLabel = "Next usage window" { didSet { pager.setAccessibilityLabel(pageLabel) } }
    public var requiredPairWidth: CGFloat { segments.map(\.requiredWidth).reduce(0, +) + CGFloat(max(0, segments.count - 1)) * 16 }
    public override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    public override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        // A soft preference asks AppKit for all remaining space, not a hardware width.
        let expand = widthAnchor.constraint(equalToConstant: 10_000)
        expand.priority = NSLayoutConstraint.Priority(2); expand.isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        empty.font = .systemFont(ofSize: 11)
        empty.lineBreakMode = .byClipping
        addSubview(empty); addSubview(pager)
        pager.target = self; pager.action = #selector(nextPage)
        pager.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    public required init?(coder: NSCoder) { nil }
    public func update(_ windows: [StripWindow], unavailable: String, compactUnavailable: String? = nil) {
        if windows != values {
            values = windows
            while segments.count > windows.count { segments.removeLast().removeFromSuperview() }
            while segments.count < windows.count { let view = SegmentView(); segments.append(view); addSubview(view) }
            for (view, value) in zip(segments, windows) { view.update(value) }
            page = min(page, max(0, windows.count - 1))
        }
        empty.stringValue = unavailable
        empty.setAccessibilityLabel(unavailable)
        fallback = compactUnavailable.map { (unavailable, $0, ceil(empty.fittingSize.width)) }
        needsLayout = true
    }
    @objc public func nextPage() {
        guard paging, !values.isEmpty else { return }
        page = (page + 1) % values.count
        needsLayout = true
    }
    public override func layout() {
        super.layout()
        paging = segments.count > 1 && (segments.count > 2 || requiredPairWidth > bounds.width)
        pager.isHidden = !paging; empty.isHidden = !segments.isEmpty
        if let fallback, segments.isEmpty {
            let label = bounds.width < fallback.fullWidth ? fallback.compact : fallback.full
            if empty.stringValue != label { empty.stringValue = label }
        }
        empty.frame = bounds
        pager.title = "\(page + 1)/\(segments.count)"
        let pagerWidth: CGFloat = paging ? max(44, pager.fittingSize.width) : 0
        pager.frame = NSRect(x: bounds.width - pagerWidth, y: 0, width: pagerWidth, height: 30)
        let visible = paging ? [page] : Array(segments.indices)
        let contentWidth = max(0, bounds.width - (paging ? pagerWidth + 10 : 0))
        let minimum = visible.map { segments[$0].requiredWidth }.reduce(0, +)
        let extra = max(0, contentWidth - CGFloat(max(0, visible.count - 1)) * 16 - minimum) / CGFloat(max(1, visible.count))
        var x: CGFloat = 0
        essentialTextFits = segments.isEmpty ? ceil(empty.fittingSize.width) <= bounds.width : true
        for (index, segment) in segments.enumerated() {
            segment.isHidden = !visible.contains(index)
            if visible.contains(index) {
                let cellWidth = paging ? contentWidth : segment.requiredWidth + extra
                segment.frame = NSRect(x: x, y: 0, width: cellWidth, height: 30)
                segment.needsLayout = true
                x += cellWidth + 16
                essentialTextFits = essentialTextFits && cellWidth >= segment.requiredWidth
            }
        }
        onLayout?(bounds.width, requiredPairWidth, paging, essentialTextFits)
    }
}
