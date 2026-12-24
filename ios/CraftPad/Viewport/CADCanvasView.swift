import MetalKit
import QuartzCore
import UIKit

/// What the canvas reports. Points are in the view's coordinates.
@MainActor
protocol CADCanvasInput: AnyObject {
    func strokeBegan(at point: CGPoint, pencil: Bool)
    func strokeMoved(to point: CGPoint, predicted: CGPoint?, pencil: Bool)
    func strokeEnded(at point: CGPoint, pencil: Bool)
    func strokeCancelled()
    /// A finger, mouse or trackpad tap (the Pencil's taps arrive as short strokes).
    func tapped(at point: CGPoint)
    func hover(at point: CGPoint?)
    /// Whether a touch here grabs a 3D handle (the tool's arrow), so a finger drags it instead
    /// of moving the view.
    func hitsHandle(at point: CGPoint) -> Bool
    func orbit(dx: CGFloat, dy: CGFloat)
    func pan(dx: CGFloat, dy: CGFloat)
    func zoom(by scale: CGFloat)
    func fitView()
    func undo()
    func redo()
    /// The Pencil's double-tap (or tap on the barrel, Pencil Pro).
    func pencilTap()
    /// Pencil Pro's squeeze, with the hover point if the tip is near the screen.
    func pencilSqueeze(at point: CGPoint?)
}

/// The viewport. Its rule for input is the one iPad drawing and CAD apps share:
/// **the Pencil draws and picks; fingers move the view.**
///
/// - Pencil: tools (draw, pick), hover preview, double-tap and squeeze.
/// - One finger: orbit. Two: pan and pinch-zoom. Double-tap: fit. Two-finger tap: undo;
///   three-finger tap: redo. One-finger tap: pick (so it works without a Pencil too).
/// - Without a Pencil, `fingerDraws` turns a single finger into the pen; orbit moves to two
///   fingers and pan to three.
/// - Trackpad and mouse: click to pick, drag to orbit, two-finger scroll to orbit, pinch to zoom.
final class CADCanvasView: MTKView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    weak var input: CADCanvasInput?

    var fingerDraws = false { didSet { if oldValue != fingerDraws { configureFingerGestures() } } }
    /// A drawing tool (line, rectangle, circle…) is chosen. Until a Pencil touches the screen,
    /// one finger then draws as if `fingerDraws` were on: without a Pencil, a finger is the
    /// only way to draw, and a tool that seemed to do nothing read as a broken button.
    var drawingToolActive = false { didSet { if oldValue != drawingToolActive { configureFingerGestures() } } }
    /// A Pencil has touched the screen: from then on it draws and fingers move the view.
    private(set) var pencilSeen = false { didSet { if oldValue != pencilSeen { configureFingerGestures() } } }
    /// Whether one finger is the pen now.
    var drawsWithFinger: Bool { fingerDraws || (drawingToolActive && !pencilSeen) }

    private var strokeTouch: UITouch?
    private var strokeIsPencil = false
    /// A finger holding a 3D handle: navigation waits until it lets go.
    private var strokeIsHandle = false
    private let orbitGesture = UIPanGestureRecognizer()
    private let panGesture = UIPanGestureRecognizer()
    private let pinchGesture = UIPinchGestureRecognizer()
    private let scrollGesture = UIPanGestureRecognizer()
    private let tapGesture = UITapGestureRecognizer()
    /// Last single tap, for the manual double-tap-to-fit (no failure requirement delay).
    private var lastTapTime: CFTimeInterval = 0
    private var lastTapPoint: CGPoint = .zero
    private let undoGesture = UITapGestureRecognizer()
    private let redoGesture = UITapGestureRecognizer()
    private var lastHover: CGPoint?

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        setUp()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        isMultipleTouchEnabled = true
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let fingersAndPointer = fingers + [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

        orbitGesture.addTarget(self, action: #selector(orbitChanged(_:)))
        orbitGesture.allowedTouchTypes = fingersAndPointer
        panGesture.addTarget(self, action: #selector(panChanged(_:)))
        panGesture.allowedTouchTypes = fingers
        pinchGesture.addTarget(self, action: #selector(pinchChanged(_:)))
        pinchGesture.allowedTouchTypes = fingersAndPointer
        // Two-finger scroll on a trackpad, or a mouse wheel.
        scrollGesture.addTarget(self, action: #selector(scrollChanged(_:)))
        scrollGesture.allowedScrollTypesMask = .all
        scrollGesture.allowedTouchTypes = []
        tapGesture.addTarget(self, action: #selector(tapped(_:)))
        tapGesture.allowedTouchTypes = fingersAndPointer
        undoGesture.addTarget(self, action: #selector(undoTapped))
        undoGesture.numberOfTouchesRequired = 2
        undoGesture.allowedTouchTypes = fingers
        redoGesture.addTarget(self, action: #selector(redoTapped))
        redoGesture.numberOfTouchesRequired = 3
        redoGesture.allowedTouchTypes = fingers

        for g: UIGestureRecognizer in [orbitGesture, panGesture, pinchGesture, scrollGesture, tapGesture,
                                       undoGesture, redoGesture] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        // Pinch and pan run together (zoom while moving), as in Maps and Photos.
        configureFingerGestures()

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        addGestureRecognizer(hover)

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
    }

    private func configureFingerGestures() {
        if drawsWithFinger {
            orbitGesture.minimumNumberOfTouches = 2
            orbitGesture.maximumNumberOfTouches = 2
            panGesture.minimumNumberOfTouches = 3
            panGesture.maximumNumberOfTouches = 3
        } else {
            orbitGesture.minimumNumberOfTouches = 1
            orbitGesture.maximumNumberOfTouches = 1
            panGesture.minimumNumberOfTouches = 2
            panGesture.maximumNumberOfTouches = 2
        }
    }

    // MARK: - Pencil (and the drawing finger)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let onHandle = touches.first { $0.type == .direct && (input?.hitsHandle(at: $0.location(in: self)) ?? false) }
        // The Pencil always wins over a finger even if both land in the same event; a handle
        // comes next, then the drawing finger.
        let pen = touches.first { $0.type == .pencil }
        if pen != nil { pencilSeen = true }
        let drawingFinger = drawsWithFinger ? touches.first { $0.type == .direct } : nil
        guard strokeTouch == nil, let touch = pen ?? onHandle ?? drawingFinger else {
            super.touchesBegan(touches, with: event)
            return
        }
        strokeIsHandle = pen == nil && touch === onHandle && touch.type == .direct
        // A second finger landing turns a finger stroke into navigation.
        if touch.type == .direct, (event?.allTouches?.filter { $0.type == .direct }.count ?? 0) > 1 { return }
        strokeTouch = touch
        strokeIsPencil = touch.type == .pencil
        input?.strokeBegan(at: touch.location(in: self), pencil: strokeIsPencil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = strokeTouch, touches.contains(touch) else {
            super.touchesMoved(touches, with: event)
            return
        }
        // Coalesced touches: the Pencil reports at 240 Hz, faster than the display.
        let last = event?.coalescedTouches(for: touch)?.last ?? touch
        let predicted = event?.predictedTouches(for: touch)?.last?.location(in: self)
        input?.strokeMoved(to: last.location(in: self), predicted: predicted, pencil: strokeIsPencil)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = strokeTouch, touches.contains(touch) else {
            super.touchesEnded(touches, with: event)
            return
        }
        strokeTouch = nil
        input?.strokeEnded(at: touch.location(in: self), pencil: strokeIsPencil)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = strokeTouch, touches.contains(touch) else {
            super.touchesCancelled(touches, with: event)
            return
        }
        strokeTouch = nil
        input?.strokeCancelled()
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            let p = g.location(in: self)
            lastHover = p
            input?.hover(at: p)
        default:
            lastHover = nil
            input?.hover(at: nil)
        }
    }

    // MARK: - Fingers, trackpad, mouse

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let together: Set<UIGestureRecognizer> = [panGesture, pinchGesture, orbitGesture]
        return together.contains(g) && together.contains(other) && !(g === orbitGesture && other === panGesture)
            && !(g === panGesture && other === orbitGesture)
    }

    /// UIView's own method, which is also the delegate method of the same name, so one override
    /// covers both. Recognizers that aren't ours keep UIView's answer.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let ours: [UIGestureRecognizer] = [orbitGesture, panGesture, pinchGesture, scrollGesture, tapGesture,
                                           undoGesture, redoGesture]
        guard ours.contains(where: { $0 === g }) else { return super.gestureRecognizerShouldBegin(g) }
        // In finger-drawing mode, a single-finger tap is a stroke (handled by touches), not a pick.
        if g === tapGesture, drawsWithFinger { return false }
        // While the Pencil draws, fingers resting on the glass don't move the view; nor does the
        // finger dragging a handle.
        if strokeTouch?.type == .pencil || (strokeTouch != nil && strokeIsHandle), g !== pinchGesture { return false }
        // A finger landing on a handle drags it rather than orbiting or picking.
        if g === orbitGesture || g === tapGesture, input?.hitsHandle(at: g.location(in: self)) == true { return false }
        return true
    }

    @objc private func orbitChanged(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .changed { input?.orbit(dx: t.x, dy: t.y) }
    }

    @objc private func panChanged(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .changed { input?.pan(dx: t.x, dy: t.y) }
    }

    @objc private func scrollChanged(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        // Same sign as dragging: scrolling up tilts the same way as dragging up.
        if g.state == .changed { input?.orbit(dx: t.x, dy: t.y) }
    }

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        if g.state == .changed { input?.zoom(by: g.scale) }
        g.scale = 1
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let now = CACurrentMediaTime()
        // A second tap in the same spot within 0.3 s frames the model. Doing it by hand keeps
        // the single tap immediate: requiring the double-tap recognizer to fail first delayed
        // every finger pick by the double-tap timeout.
        if now - lastTapTime <= 0.3, hypot(p.x - lastTapPoint.x, p.y - lastTapPoint.y) <= 44 {
            lastTapTime = 0
            input?.fitView()
            return
        }
        lastTapTime = now
        lastTapPoint = p
        input?.tapped(at: p)
    }
    @objc private func undoTapped() { input?.undo() }
    @objc private func redoTapped() { input?.redo() }

    // MARK: - Pencil double-tap and squeeze

    /// iPadOS 17.5 and later: tap and squeeze, with the user's preferred actions.
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        if UIPencilInteraction.preferredTapAction != .ignore { input?.pencilTap() }
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended, UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        input?.pencilSqueeze(at: squeeze.hoverPose.map { $0.location } ?? lastHover)
    }

    /// Before 17.5.
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        if UIPencilInteraction.preferredTapAction != .ignore { input?.pencilTap() }
    }
}
