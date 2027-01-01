import SwiftUI

extension View {
    /// Slides this page in and out faster than iOS does. Its own slide cannot be sped up.
    func quickPage() -> some View {
        background(QuickPageAnchor().frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

/// Opens a page marked `quickPage()` without the standard slide.
func withoutSlide(_ open: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, open)
}

extension Binding where Value == NavigationPath {
    func open<Page: Hashable>(_ page: Page) {
        withoutSlide { wrappedValue.append(page) }
    }
}

private struct QuickPageAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> QuickPageController { QuickPageController() }
    func updateUIViewController(_ controller: QuickPageController, context: Context) {}
}

final class QuickPageController: UIViewController {
    /// Shorter, so both look equally fast: a new page is built first, and slows down in full view.
    static let openingTime: TimeInterval = 0.14
    static let closingTime: TimeInterval = 0.2
    private var isShown = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !isShown, let page else { return }
        isShown = true
        if !animated { slide(.moveIn, .fromRight, Self.openingTime) }
        // Replaces only the button's slide. Swiping back still follows the finger.
        page.navigationItem.backAction = UIAction { [weak self] _ in self?.close() }
    }

    private func close() {
        guard let navigationController, navigationController.topViewController === page else { return }
        slide(.reveal, .fromLeft, Self.closingTime)
        navigationController.popViewController(animated: false)
    }

    private func slide(_ type: CATransitionType, _ side: CATransitionSubtype, _ duration: TimeInterval) {
        let slide = CATransition()
        slide.type = UIAccessibility.isReduceMotionEnabled ? .fade : type
        slide.subtype = side
        slide.duration = duration
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        navigationController?.view.layer.add(slide, forKey: kCATransition)
    }

    /// The screen in the navigation stack that holds this view.
    private var page: UIViewController? {
        var controller: UIViewController = self
        while let parent = controller.parent, !(parent is UINavigationController) { controller = parent }
        return controller.parent == nil ? nil : controller
    }
}
