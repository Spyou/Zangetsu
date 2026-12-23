import CoreText
import UIKit

/// The card shown while an episode loads: its number painted in like brush ink, a
/// red cut, the names, and the status with the download speed. Same design as the
/// Android players' EpisodeCardView.
///
/// It only ever covers loading: the video is prepared behind it, so nothing waits
/// for the card. One view is one loading; the player makes a new one each time.
final class EpisodeCardView: UIView {
    struct Info {
        var number: String?
        var show = ""
        var name = ""
        var meta = ""
    }

    /// A video ready sooner than this goes straight on screen, with no card.
    static let hold: TimeInterval = 0.4

    var status = "" { didSet { statusLabel.text = status } }
    var speed = "" { didSet { speedLabel.text = speed; if up { layoutStatus() } } }
    var artwork: UIImage? {
        didSet {
            art.image = artwork
            if up { fadeInArtwork() }
        }
    }

    /// The card has just covered the screen, after the hold.
    var onRevealed: () -> Void = {}

    private let info: Info
    private let from: String?
    private let solid: Bool
    private let still: Bool
    private let rtl: Bool

    private var up = false
    private var leaving = false
    private var builtSize = CGSize.zero
    private var revealWork: DispatchWorkItem?

    private let art = UIImageView()
    private let shade = CAGradientLayer()
    private let content = UIView()
    private let numberLabel = UILabel()
    private let oldLabel = UILabel()
    private let ink = CAShapeLayer()
    private let rule = CAShapeLayer()
    private let showLabel = UILabel()
    private let nameLabel = UILabel()
    private let metaLabel = UILabel()
    private let statusLabel = UILabel()
    private let speedLabel = UILabel()
    private let line = UIView()
    private let runner = UIView()
    private var statusFrame = CGRect.zero

    /// Covers the screen at once when `solid` (nothing has played yet). Otherwise the
    /// old picture stays until the hold is over, and `from` rolls to the new number.
    init(info: Info, from: String? = nil, solid: Bool, still: Bool, rtl: Bool) {
        self.info = info
        self.from = info.number == nil || from == info.number ? nil : from
        self.solid = solid
        self.still = still || UIAccessibility.isReduceMotionEnabled
        self.rtl = rtl
        super.init(frame: .zero)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = solid ? Self.black : .clear

        art.contentMode = .scaleAspectFill
        art.clipsToBounds = true
        art.alpha = 0
        addSubview(art)
        shade.colors = [Self.black.withAlphaComponent(0.85).cgColor, Self.black.withAlphaComponent(0.33).cgColor]
        shade.startPoint = CGPoint(x: rtl ? 1 : 0, y: 0.5)
        shade.endPoint = CGPoint(x: rtl ? 0 : 1, y: 0.5)
        layer.addSublayer(shade)
        addSubview(content)
        rule.fillColor = Self.red.cgColor
        rule.anchorPoint = .zero
        content.layer.addSublayer(rule)
        line.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        line.clipsToBounds = true
        runner.backgroundColor = Self.ink
        line.addSubview(runner)
        for view in [oldLabel, numberLabel, showLabel, nameLabel, metaLabel, line, statusLabel, speedLabel] {
            content.addSubview(view)
        }
        nameLabel.numberOfLines = 2
        statusLabel.textColor = Self.dim
        speedLabel.textColor = Self.ink
        for label in [showLabel, nameLabel, metaLabel, statusLabel] {
            label.textAlignment = rtl ? .right : .left
            label.lineBreakMode = .byTruncatingTail
        }
        speedLabel.textAlignment = rtl ? .left : .right
        for view in [shade, content.layer] { view.isHidden = true }

        var spoken: [String] = []
        for text in [info.show, info.name, info.meta] where !text.isEmpty && !spoken.contains(text) {
            spoken.append(text)
        }
        isAccessibilityElement = true
        accessibilityLabel = spoken.joined(separator: ", ")

        let work = DispatchWorkItem { [weak self] in self?.reveal() }
        revealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold, execute: work)
    }

    required init?(coder: NSCoder) { nil }

    /// Shows the card now instead of after the hold.
    func reveal() {
        revealWork?.cancel()
        guard !up, !leaving else { return }
        up = true
        for view in [shade, content.layer] { view.isHidden = false }
        backgroundColor = Self.black
        build()
        if !solid { fade(layer, from: 0, to: 1, after: 0, for: 0.16) }
        fadeInArtwork()
        playEntrance()
        onRevealed()
    }

    /// The first picture is on screen.
    func leave() {
        revealWork?.cancel()
        guard !leaving else { return }
        leaving = true
        guard up, !still else { removeFromSuperview(); return }
        UIView.animate(withDuration: 0.09) { self.content.alpha = 0 }
        UIView.animate(withDuration: 0.1) { self.art.alpha = 0 }
        UIView.animate(withDuration: 0.15, delay: 0.05, options: .curveLinear) {
            self.alpha = 0
        } completion: { _ in self.removeFromSuperview() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        art.frame = bounds
        content.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        CATransaction.commit()
        if up, builtSize != bounds.size { build() }
    }

    // MARK: - Layout

    /// The rows top to bottom, for the staggered entrance.
    private var rows: [UIView] { [showLabel, nameLabel, metaLabel].filter { !$0.isHidden } }

    private func build() {
        layoutIfNeeded()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        builtSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let k = min(w / 760, h / 352)
        let ruleX = w * (info.number == nil ? 0.084 : 0.363)
        let colX = ruleX + 36 * k
        let colW = max(w - colX - 44 * k, 1)

        numberLabel.isHidden = info.number == nil
        oldLabel.isHidden = from == nil
        if let number = info.number {
            var size = 250 * k
            // The one being replaced has to fit as well.
            let widest = max(Self.numberText(number, size).size().width,
                             from.map { Self.numberText($0, size).size().width } ?? 0)
            size *= min(1, (ruleX - 64 * k) / widest)
            let tall = size * 0.72
            for (label, text) in [(numberLabel, number), (oldLabel, from ?? "")] {
                label.attributedText = Self.numberText(text, size)
                label.sizeToFit()
                let edge = ruleX - 26 * k
                // Placed by its baseline, so the digits sit in the middle of the screen.
                label.frame.origin = CGPoint(
                    x: rtl ? w - edge : edge - label.bounds.width,
                    y: (h + tall) / 2 - Self.title(size).ascender)
            }
            buildInk(numberLabel.bounds, top: Self.title(size).ascender - tall, tall: tall)
        }

        let ruleH = min(h * 0.78, 317 * k), half = 2.5 * k
        let cut = UIBezierPath()
        cut.move(to: .zero)
        cut.addQuadCurve(to: CGPoint(x: 0, y: ruleH), controlPoint: CGPoint(x: half * 1.6, y: ruleH * 0.45))
        cut.addQuadCurve(to: .zero, controlPoint: CGPoint(x: -half * 1.6, y: ruleH * 0.45))
        rule.path = cut.cgPath
        rule.position = CGPoint(x: rtl ? w - ruleX : ruleX, y: (h - ruleH) / 2)

        let left = rtl ? w - colX - colW : colX
        var y: CGFloat = 0
        func row(_ label: UILabel, _ text: String, _ font: UIFont, _ color: UIColor, gap: CGFloat) {
            label.isHidden = text.isEmpty
            guard !text.isEmpty else { return }
            label.text = text
            label.font = font
            label.textColor = color
            let height = label.sizeThatFits(CGSize(width: colW, height: .greatestFiniteMagnitude)).height
            if y > 0 { y += gap * k }
            label.frame = CGRect(x: left, y: y, width: colW, height: height)
            y += height
        }
        row(showLabel, info.show == info.name ? "" : info.show, Self.text(18 * k, 700), Self.soft, gap: 0)
        row(nameLabel, info.name, Self.title(38 * k), Self.ink, gap: 3)
        row(metaLabel, info.meta, Self.text(18 * k, 500), Self.soft, gap: 6)
        statusLabel.font = Self.text(15 * k, 500)
        speedLabel.font = Self.text(15 * k, 700)
        let statusH = statusLabel.font.lineHeight
        let top = (h - (y + 22 * k + 3 * k + 8 * k + statusH)) / 2
        for view in rows { view.frame.origin.y += top }

        let lineW = min(colW, 260 * k), lineX = rtl ? w - colX - lineW : colX
        line.frame = CGRect(x: lineX, y: top + y + 22 * k, width: lineW, height: 3 * k)
        line.layer.cornerRadius = 1.5 * k
        runner.isHidden = still
        runner.frame = CGRect(x: 0, y: 0, width: lineW * 0.4, height: 3 * k)
        runner.layer.cornerRadius = 1.5 * k
        if !still { runLine(lineW) }
        statusFrame = CGRect(x: lineX, y: line.frame.maxY + 8 * k, width: lineW, height: statusH)
        layoutStatus()
    }

    private func layoutStatus() {
        let room = statusFrame.width
        let speedW = speed.isEmpty ? 0 : min(speedLabel.sizeThatFits(statusFrame.size).width, room)
        let gap = speed.isEmpty ? 0 : statusFrame.height * 0.5
        speedLabel.frame = CGRect(x: rtl ? statusFrame.minX : statusFrame.maxX - speedW, y: statusFrame.minY,
                                  width: speedW, height: statusFrame.height)
        statusLabel.frame = CGRect(x: rtl ? statusFrame.minX + speedW + gap : statusFrame.minX, y: statusFrame.minY,
                                   width: max(room - speedW - gap, 0), height: statusFrame.height)
    }

    /// A block with a ragged, dripping lower edge that is pulled down over the number.
    private func buildInk(_ box: CGRect, top: CGFloat, tall: CGFloat) {
        // Fixed drips: the same brush every time.
        var seed: UInt64 = 41
        func random() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
        let streaks = 46, step = box.width / CGFloat(streaks)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: -tall))
        for i in 0..<streaks {
            path.addLine(to: CGPoint(x: CGFloat(i) * step, y: tall * 1.08))
            path.addLine(to: CGPoint(x: (CGFloat(i) + 0.5) * step,
                                     y: tall * (1.12 + 0.1 * sin(CGFloat(i) * 0.3) + 0.22 * random())))
        }
        path.addLine(to: CGPoint(x: box.width, y: tall * 1.08))
        path.addLine(to: CGPoint(x: box.width, y: -tall))
        path.close()
        ink.path = path.cgPath
        ink.anchorPoint = .zero
        ink.position = CGPoint(x: 0, y: top)
        inkDrop = tall * 1.45
    }
    private var inkDrop: CGFloat = 0

    // MARK: - Motion

    private static let easeOut = CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1)

    private func animate(
        _ layer: CALayer, _ key: String, from: CGFloat, to: CGFloat,
        after delay: TimeInterval, for duration: TimeInterval,
        timing: CAMediaTimingFunction = EpisodeCardView.easeOut
    ) {
        guard !still else { return }
        let move = CABasicAnimation(keyPath: key)
        move.fromValue = from
        move.toValue = to
        move.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        move.duration = duration
        move.timingFunction = timing
        move.fillMode = .backwards
        layer.add(move, forKey: key)
    }

    private func fade(_ layer: CALayer, from: CGFloat, to: CGFloat, after: TimeInterval, for duration: TimeInterval) {
        animate(layer, "opacity", from: from, to: to, after: after, for: duration,
                timing: CAMediaTimingFunction(name: .linear))
    }

    private func fadeInArtwork() {
        guard art.image != nil, !leaving else { return }
        art.alpha = 0.3
        fade(art.layer, from: 0, to: 0.3, after: 0, for: 0.6)
    }

    private func playEntrance() {
        guard !still else { oldLabel.isHidden = true; return }
        if let from, let number = info.number {
            // The old number rolls away and the new one takes its place.
            let up: CGFloat = (Double(number) ?? 0) >= (Double(from) ?? 0) ? 1 : -1
            let step = up * numberLabel.bounds.height * 0.36
            oldLabel.layer.opacity = 0
            animate(oldLabel.layer, "opacity", from: 1, to: 0, after: 0.18, for: 0.34)
            animate(oldLabel.layer, "transform.translation.y", from: 0, to: -step, after: 0.18, for: 0.34)
            animate(numberLabel.layer, "opacity", from: 0, to: 1, after: 0.18, for: 0.34)
            animate(numberLabel.layer, "transform.translation.y", from: step, to: 0, after: 0.18, for: 0.34)
            for view in rows + [line, statusLabel, speedLabel] {
                fade(view.layer, from: 0, to: 1, after: 0.06, for: 0.2)
            }
            return
        }
        if info.number != nil {
            // Without the mask from then on: it would clip the number's edges.
            numberLabel.layer.mask = ink
            animate(ink, "transform.translation.y", from: -inkDrop, to: 0, after: 0.12, for: 0.62)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.76) { [weak self] in
                self?.numberLabel.layer.mask = nil
            }
        }
        animate(rule, "transform.scale.y", from: 0, to: 1, after: 0.1, for: 0.42)
        let shift = 16 * min(bounds.width / 760, bounds.height / 352) * (rtl ? 1 : -1)
        for (i, view) in rows.enumerated() {
            let delay = 0.3 + 0.08 * Double(i)
            animate(view.layer, "opacity", from: 0, to: 1, after: delay, for: 0.38)
            animate(view.layer, "transform.translation.x", from: shift, to: 0, after: delay, for: 0.38)
        }
        for view in [line, statusLabel, speedLabel] {
            animate(view.layer, "opacity", from: 0, to: 1, after: 0.54, for: 0.36)
        }
    }

    /// Slides the light part back and forth, all the way out on both sides.
    private func runLine(_ width: CGFloat) {
        let run = CABasicAnimation(keyPath: "transform.translation.x")
        run.fromValue = -0.4 * width
        run.toValue = width
        run.duration = 0.575
        run.autoreverses = true
        run.repeatCount = .infinity
        run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        run.isRemovedOnCompletion = false
        runner.layer.add(run, forKey: "run")
    }

    // MARK: - Look

    private static let black = UIColor(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0B / 255, alpha: 1)
    private static let ink = UIColor(red: 0xF4 / 255, green: 0xF2 / 255, blue: 0xEA / 255, alpha: 1)
    private static let soft = UIColor(red: 0xC9 / 255, green: 0xC5 / 255, blue: 0xBA / 255, alpha: 1)
    private static let dim = UIColor(red: 0xAA / 255, green: 0xA6 / 255, blue: 0x9B / 255, alpha: 1)
    private static let red = UIColor(red: 0xE0 / 255, green: 0x18 / 255, blue: 0x2A / 255, alpha: 1)

    /// Where the app's own fonts are; tests point it at the repository.
    static var fontFolder = Bundle.main.bundlePath + "/flutter_assets/assets/fonts/"

    private static func descriptor(_ file: String) -> CTFontDescriptor? {
        let url = URL(fileURLWithPath: fontFolder + file) as CFURL
        return (CTFontManagerCreateFontDescriptorsFromURL(url) as? [CTFontDescriptor])?.first
    }
    private static let rubik = descriptor("Rubik-SemiBold.ttf")
    private static let nunito = descriptor("Nunito-Regular.ttf")

    /// The number and the name.
    private static func title(_ size: CGFloat) -> UIFont {
        rubik.map { CTFontCreateWithFontDescriptor($0, size, nil) as UIFont } ?? .systemFont(ofSize: size, weight: .semibold)
    }

    private static func text(_ size: CGFloat, _ weight: Int) -> UIFont {
        guard let nunito else { return .systemFont(ofSize: size, weight: weight > 600 ? .bold : .medium) }
        let wght = 0x7767_6874 // 'wght'
        let heavier = CTFontDescriptorCreateCopyWithAttributes(
            nunito, [kCTFontVariationAttribute: [wght: weight]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(heavier, size, nil) as UIFont
    }

    private static func numberText(_ value: String, _ size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .font: title(size), .foregroundColor: ink, .kern: -0.02 * size,
        ])
    }
}
