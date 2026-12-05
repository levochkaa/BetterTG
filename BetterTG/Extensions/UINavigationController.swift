// UINavigationController.swift

import UIKit

// MARK: - TelegramTransitionReadiness

/// A screen that is shown only once its first content is in place, as Telegram's `ViewController.ready`: its push
/// holds until then (NavigationContainer keeps it as the pending child), so the transition carries the finished
/// screen rather than one that fills in after it.
@MainActor protocol TelegramTransitionReadiness: AnyObject {
    /// Calls `ready` once the first content is in place: at most once, and at once when it already is.
    func whenReadyForTransition(_ ready: @escaping () -> Void)
}

// MARK: - TelegramNavigationController

final class TelegramNavigationController: UINavigationController, UIGestureRecognizerDelegate,
UINavigationControllerDelegate {
    /// True while the split hands screens from one pane to the other: they aren't leaving navigation.
    static var isRelocatingScreens = false

    /// The longest a push waits: a screen whose content takes longer, such as one still downloading, shows as it is.
    private static let readinessTimeout: TimeInterval = 0.5

    /// Called after every completed push, pop or replacement, once classic chrome is settled.
    var onDidShow: ((UIViewController) -> Void)?
    weak var splitController: TelegramSplitViewController?

    private var chromeStates = [ObjectIdentifier: TelegramNavigationChromeState]()
    /// A push waiting for its screen's first content, held until then; a later push takes its place, as Telegram's
    /// pending child.
    private var pendingPush: UIViewController?
    private var attachmentReplacement: UIViewController?
    private var pendingAttachmentReplacement: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        super.setNavigationBarHidden(true, animated: false)

        let panGesture = UIPanGestureRecognizer(
            target: interactivePopGestureRecognizer?.delegate,
            action: Selector(("handleNavigationTransition:")),
        )
        panGesture.maximumNumberOfTouches = 1
        panGesture.delegate = self
        view.addGestureRecognizer(panGesture)
        interactivePopGestureRecognizer?.isEnabled = false
    }

    /// An animated push of a screen that reports its readiness loads the screen at its size and starts the push
    /// once the screen is ready, or after `readinessTimeout`.
    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        if let splitController, splitController.redirectsPush(of: viewController, on: self) {
            return splitController.replaceDetail(with: viewController)
        }
        guard animated, let readiness = viewController as? TelegramTransitionReadiness else {
            pendingPush = nil
            super.pushViewController(viewController, animated: animated)
            return
        }
        pendingPush = viewController
        viewController.loadViewIfNeeded()
        viewController.view.frame = view.bounds
        viewController.view.layoutIfNeeded()
        var isPushed = false
        let push = { [weak self, weak viewController] in
            guard !isPushed, let self, let viewController, pendingPush === viewController else { return }
            isPushed = true
            pendingPush = nil
            pushReady(viewController)
        }
        readiness.whenReadyForTransition(push)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readinessTimeout, execute: push)
    }

    /// In a split window the one stack spreads over both panes.
    override func setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        if let splitController, splitController.isSplit, splitController.master === self {
            return splitController.setLogicalStack(viewControllers, animated: animated)
        }
        super.setViewControllers(viewControllers, animated: animated)
    }

    override func setNavigationBarHidden(_: Bool, animated _: Bool) {
        // Native iOS 26 navigation stays out of every transition, including its
        // first frame. Each screen either owns chrome or uses the 44pt host below.
        super.setNavigationBarHidden(true, animated: false)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The root inherits this from RootViewController; a full-screen modal stands outside it.
        if presentingViewController != nil { applyBarTopSafeArea() }
        for state in chromeStates.values {
            state.layout()
        }
    }

    /// Sets this navigation controller's own screens; the split uses it to place them.
    func setStackDirectly(_ viewControllers: [UIViewController], animated: Bool) {
        super.setViewControllers(viewControllers, animated: animated)
    }

    /// Shows `controller` directly above the root, once it is ready as a push waits, without a slide: the split's
    /// detail pane changes chats in place.
    func replaceStackAboveRoot(with controller: UIViewController) {
        guard let root = viewControllers.first else { return }
        pendingPush = controller
        controller.loadViewIfNeeded()
        controller.view.frame = view.bounds
        controller.view.layoutIfNeeded()
        var isShown = false
        let show = { [weak self, weak controller] in
            guard !isShown, let self, let controller, pendingPush === controller else { return }
            isShown = true
            pendingPush = nil
            setStackDirectly([root, controller], animated: false)
        }
        guard let readiness = controller as? TelegramTransitionReadiness else { return show() }
        readiness.whenReadyForTransition(show)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readinessTimeout, execute: show)
    }

    /// The first real screen of the split's detail pane has nothing to go back to.
    func isDetailPaneRoot(_ controller: UIViewController) -> Bool {
        splitController?.detail === self && viewControllers.dropFirst().first === controller
    }

    /// Re-reads a screen's navigation item and search for a change KVO doesn't report, such as a conditional search.
    func refreshChrome(of controller: UIViewController) {
        chromeStates[ObjectIdentifier(controller)]?.refresh()
    }

    /// A dismissed sheet may retain its screen for retry in another navigation container.
    func releaseChrome(of controller: UIViewController) {
        chromeStates.removeValue(forKey: ObjectIdentifier(controller))?.detach()
    }

    /// AttachmentController.animateSwitchTransition's 0.23 s fade, keeping the sheet and its panel still.
    /// UIKit owns both live screens until completion, including their glass content and appearance callbacks.
    func replaceAttachmentSheetContent(with controller: UIViewController) {
        guard !isBeingDismissed else { return }
        if attachmentReplacement != nil {
            pendingAttachmentReplacement = controller
            return
        }
        if let coordinator = transitionCoordinator {
            pendingAttachmentReplacement = controller
            // A tap can arrive during the sheet's presentation, which has no navigation didShow callback.
            if !coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
                self?.schedulePendingAttachmentReplacement()
            }) {
                schedulePendingAttachmentReplacement()
            }
            return
        }
        pendingAttachmentReplacement = nil
        guard topViewController !== controller else { return }
        pendingPush = nil
        let animated = isViewLoaded && view.window != nil
        attachmentReplacement = animated ? controller : nil
        setViewControllers([controller], animated: animated)
    }

    func navigationController(
        _: UINavigationController,
        animationControllerFor _: UINavigationController.Operation,
        from _: UIViewController,
        to controller: UIViewController,
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        guard attachmentReplacement === controller else { return nil }
        return AttachmentSheetContentTransition()
    }

    func navigationController(
        _: UINavigationController, willShow controller: UIViewController, animated: Bool,
    ) {
        controller.loadViewIfNeeded()
        if !(controller is TelegramEmbeddedNavigationChrome) {
            let key = ObjectIdentifier(controller)
            let state = chromeStates[key] ?? TelegramNavigationChromeState(controller: controller, navigation: self)
            chromeStates[key] = state
            state.refresh()
            state.bar.layoutIfNeeded()
        } else {
            // The screen isn't in its window yet. The morph needs to know where its bar's buttons will be.
            // A tab's bar sits in the tab's view, one level further down.
            let bar = (controller.view.subviews + controller.children.flatMap(\.view.subviews))
                .lazy
                .compactMap { $0 as? TelegramListNavigationBar }
                .first
            bar?.applyIPhoneDuoLayout(view.iPhoneDuoLayout, windowControlsInset: view.windowControlsLeadingInset)
        }
        // The bars' glass platters morph into the incoming screen's, as UIKit's iOS 26 bar does.
        if animated, attachmentReplacement !== controller, let coordinator = transitionCoordinator,
           let source = coordinator.viewController(forKey: .from),
           coordinator.viewController(forKey: .to) === controller
        {
            if controller.view.bounds.size != view.bounds.size {
                controller.view.frame = view.bounds
            }
            TelegramGlassNavigationMorph.run(
                in: self,
                coordinator: coordinator,
                from: glassPlatters(of: source),
                to: glassPlatters(of: controller),
                destinationView: controller.view,
            )
        }
    }

    func navigationController(
        _: UINavigationController, didShow controller: UIViewController, animated _: Bool,
    ) {
        defer { onDidShow?(controller) }
        attachmentReplacement = nil
        // Headers travel inside the same view as their content, so UIKit also
        // owns their exact push/pop and interactive-cancellation geometry.
        let retained = Set(viewControllers.map(ObjectIdentifier.init))
        for (key, state) in chromeStates where !retained.contains(key) {
            state.detach()
        }
        chromeStates = chromeStates.filter { retained.contains($0.key) }
        schedulePendingAttachmentReplacement()
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A trim/scrub or segment-selection drag belongs to its control even when it moves toward Back.
        var touchedView = touch.view
        while let candidate = touchedView, candidate !== view {
            if candidate is VoiceRecordingTrimView || candidate is UISlider || candidate is UISegmentedControl {
                return false
            }
            touchedView = candidate.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard viewControllers.count > 1,
              transitionCoordinator == nil,
              let panGesture = gestureRecognizer as? UIPanGestureRecognizer
        else { return false }

        let velocity = panGesture.velocity(in: view)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        let movesBack =
            switch view.effectiveUserInterfaceLayoutDirection {
            case .leftToRight:
                velocity.x > 0
            case .rightToLeft:
                velocity.x < 0
            @unknown default:
                velocity.x > 0
            }
        guard movesBack else { return false }
        // The swipe asks the screen as Back does (Telegram's NavigationController checks attemptNavigation).
        if let handler = topViewController as? TelegramNavigationAttemptHandling { return handler.attemptNavigation() }
        return true
    }

    private func pushReady(_ viewController: UIViewController) {
        super.pushViewController(viewController, animated: true)
    }

    private func schedulePendingAttachmentReplacement() {
        guard pendingAttachmentReplacement != nil else { return }
        // The coordinator may still be installed during didShow. Take the latest request next turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending = pendingAttachmentReplacement else { return }
            pendingAttachmentReplacement = nil
            guard presentingViewController != nil, !isBeingDismissed else { return }
            replaceAttachmentSheetContent(with: pending)
        }
    }

    private func glassPlatters(of controller: UIViewController) -> [TelegramGlassPlatter] {
        if let host = controller as? TelegramGlassPlatterHost { return host.telegramGlassPlatters }
        return chromeStates[ObjectIdentifier(controller)]?.bar.glassPlatters ?? []
    }
}

// MARK: - AttachmentSheetContentTransition

/// Fade the old live view over the new one. A snapshot of the sheet loses UIKit's glass content compositing.
private final class AttachmentSheetContentTransition: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using _: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0.23 }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let source = context.view(forKey: .from),
              let destination = context.view(forKey: .to),
              let controller = context.viewController(forKey: .to)
        else {
            context.completeTransition(false)
            return
        }
        let container = context.containerView
        destination.frame = context.finalFrame(for: controller)
        container.insertSubview(destination, belowSubview: source)
        destination.layoutIfNeeded()
        let sourceAlpha = source.alpha
        UIView.animate(withDuration: transitionDuration(using: context), animations: {
            source.alpha = 0
        }, completion: { _ in
            let completed = !context.transitionWasCancelled
            context.completeTransition(completed)
            source.alpha = sourceAlpha
        })
    }
}
