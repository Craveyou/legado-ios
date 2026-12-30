import SwiftUI
import UIKit

struct ReaderInteractivePopEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.enableInteractivePopIfAvailable()
    }

    static func dismantleUIViewController(_ uiViewController: Controller, coordinator: Void) {
        uiViewController.restoreInteractivePopDelegate()
    }

    final class Controller: UIViewController {
        private weak var popGesture: UIGestureRecognizer?
        private var previousDelegate: (any UIGestureRecognizerDelegate)?
        private var releasedDelegate = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableInteractivePopIfAvailable()
        }

        func enableInteractivePopIfAvailable() {
            guard let navigationController,
                  navigationController.viewControllers.count > 1,
                  let gesture = navigationController.interactivePopGestureRecognizer else { return }
            if gesture.delegate != nil {
                previousDelegate = gesture.delegate
                gesture.delegate = nil
                releasedDelegate = true
            }
            gesture.isEnabled = true
            popGesture = gesture
        }

        func restoreInteractivePopDelegate() {
            guard releasedDelegate, let popGesture, popGesture.delegate == nil else { return }
            popGesture.delegate = previousDelegate
            previousDelegate = nil
            releasedDelegate = false
        }

    }
}

struct ReaderMenuDismissShape: Shape {
    var leadingExclusion: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: min(max(leadingExclusion, 0), rect.width),
            y: 0,
            width: max(rect.width - leadingExclusion, 0),
            height: rect.height
        ))
    }
}

@MainActor enum ReaderScreenOrientation {
    static private(set) var supportedOrientations: UIInterfaceOrientationMask = .allButUpsideDown

    static func apply(_ value: String) {
        let mask: UIInterfaceOrientationMask = switch value {
        case "1": .portrait
        case "2": .landscape
        case "3": .all
        case "4": .portraitUpsideDown
        case "5": .landscapeLeft
        default: .allButUpsideDown
        }
        supportedOrientations = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    static func restoreApplicationDefault() { apply("0") }
}

/// Shared 3x3 tap-zone policy for the paged text reader, the continuous
/// scroll reader and the EPUB reader (upstream 05a573d). Keeping one
/// implementation prevents the surfaces from disagreeing about which zone
/// a tap fell in -- in particular an EPUB edge tap must turn the page
/// without also toggling the reader chrome.
enum ReaderTapZone {
    static let defaultActions = [2, 2, 1, 2, 0, 1, 2, 1, 1]
    static let labels = ["左上", "上中", "右上", "左中", "中央", "右中", "左下", "下中", "右下"]

    /// Actions the EPUB reader can actually perform. Speech/edit/replace/
    /// search actions only exist in the text reader, so they are not
    /// offered here (a value persisted by the text reader is preserved by
    /// `ReaderClickActionsGrid.choicesIncluding`).
    static let epubChoices: [(Int, String)] = [
        (-1, "无动作"), (0, "菜单"), (1, "下一页"), (2, "上一页"),
        (3, "下一章"), (4, "上一章"), (7, "添加书签"), (10, "目录")
    ]

    static func normalized(_ raw: Int) -> Int {
        // Keep persisted action IDs stable; the removed sync action becomes a no-op.
        raw == 12 ? -1 : raw
    }

    /// `point` is in the view's content coordinate space (a scroll view's
    /// bounds origin moves with its content offset), `bounds` is the
    /// view's bounds; the zone is computed in viewport coordinates.
    static func action(at point: CGPoint, in bounds: CGRect, clickActions: [Int]) -> Int {
        guard bounds.width > 0, bounds.height > 0 else { return 0 }
        let viewportX = point.x - bounds.minX
        let viewportY = point.y - bounds.minY
        let column = min(max(Int(viewportX / max(bounds.width / 3, 1)), 0), 2)
        let row = min(max(Int(viewportY / max(bounds.height / 3, 1)), 0), 2)
        let index = row * 3 + column
        if index == 4 { return 0 }
        return clickActions.indices.contains(index) ? normalized(clickActions[index]) : 0
    }
}

struct ReaderClickActionsGrid: View {
    var choices: [(Int, String)]

    @AppStorage("clickActionTopLeft") private var clickActionTL = 2
    @AppStorage("clickActionTopCenter") private var clickActionTC = 2
    @AppStorage("clickActionTopRight") private var clickActionTR = 1
    @AppStorage("clickActionMiddleLeft") private var clickActionML = 2
    @AppStorage("clickActionMiddleRight") private var clickActionMR = 1
    @AppStorage("clickActionBottomLeft") private var clickActionBL = 2
    @AppStorage("clickActionBottomCenter") private var clickActionBC = 1
    @AppStorage("clickActionBottomRight") private var clickActionBR = 1

    var body: some View {
        VStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { column in
                        let index = row * 3 + column
                        VStack(spacing: 8) {
                            Text(ReaderTapZone.labels[index])
                                .font(.caption).foregroundStyle(.secondary)
                            if index == 4 {
                                Text("固定：菜单")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .frame(maxWidth: .infinity, minHeight: 32)
                            } else {
                                let selection = binding(at: index)
                                Picker("动作", selection: selection) {
                                    ForEach(choicesIncluding(selection.wrappedValue), id: \.0) { action in
                                        Text(action.1).tag(action.0)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(6)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(10)
    }

    private func choicesIncluding(_ selected: Int) -> [(Int, String)] {
        if choices.contains(where: { $0.0 == selected }) { return choices }
        // A value chosen in the other reader (e.g. a text-only action seen
        // from EPUB settings) must stay selectable/visible, not silently
        // reset the persisted setting.
        return choices + [(selected, "其他动作")]
    }

    private func binding(at index: Int) -> Binding<Int> {
        let storage: Binding<Int> = switch index {
        case 0: $clickActionTL
        case 1: $clickActionTC
        case 2: $clickActionTR
        case 3: $clickActionML
        case 5: $clickActionMR
        case 6: $clickActionBL
        case 7: $clickActionBC
        default: $clickActionBR
        }
        return Binding(
            get: { ReaderTapZone.normalized(storage.wrappedValue) },
            set: { storage.wrappedValue = $0 }
        )
    }
}

/// Tracks consecutive tap-initiated page turns so casual reading keeps the
/// full relaxed animation while rapid tapping accelerates to match the
/// cadence (upstream 48c6178, capped by a89f13f: a pause or a direction
/// reversal restores normal speed, and the multiplier never exceeds 2x so
/// a queued turn stays visible instead of flashing past).
struct ReaderRapidTurnPacer {
    static let burstWindow: TimeInterval = 0.30
    static let maximumMultiplier = 2.0
    private static let multipliers: [Double] = [1.0, 1.25, 1.5, 1.7, 1.85, maximumMultiplier]

    private var lastRequestTime: CFTimeInterval?
    private var lastDirection: Int?
    private(set) var streak = 0

    mutating func recordTurn(_ direction: Int, at now: CFTimeInterval) -> Double {
        if direction == lastDirection, let last = lastRequestTime, now >= last, now - last <= Self.burstWindow {
            streak = min(streak + 1, Self.multipliers.count - 1)
        } else {
            streak = 0
        }
        lastRequestTime = now
        lastDirection = direction
        return Self.multipliers[streak]
    }

    func currentMultiplier(at now: CFTimeInterval) -> Double {
        guard let last = lastRequestTime, now >= last, now - last <= Self.burstWindow else {
            return 1.0
        }
        return Self.multipliers[min(streak, Self.multipliers.count - 1)]
    }

    mutating func reset() {
        lastRequestTime = nil
        lastDirection = nil
        streak = 0
    }

    /// Duration for one full page turn at the given speed. The multiplier
    /// is clamped to `maximumMultiplier` and the result never drops below
    /// 0.12s, so even a burst of queued taps remains a visible turn.
    static func turnDuration(base: TimeInterval, speedMultiplier: Double) -> TimeInterval {
        let speed = min(maximumMultiplier, max(1, speedMultiplier))
        return max(0.12, base / speed)
    }
}

/// TextKit 1 ignores `NSParagraphStyle.paragraphSpacingBefore` on paragraph 0
/// of an `NSTextStorage`, so the chapter heading's top spacing silently did
/// nothing (upstream 05a573d). Expand the opening heading line fragment's
/// height and baseline offset -- matching how `NSATSTypesetter` applies
/// `paragraphSpacingBefore` to subsequent paragraphs -- so UTF-16 offsets and
/// contiguous line-fragment geometry stay exact.
final class ReaderHeadingTopSpacingDelegate: NSObject, NSLayoutManagerDelegate {
    var topSpacing: CGFloat = 0

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard topSpacing > 0, glyphRange.location == 0 else { return false }
        lineFragmentRect.pointee.size.height += topSpacing
        lineFragmentUsedRect.pointee.size.height += topSpacing
        baselineOffset.pointee += topSpacing
        return true
    }
}
