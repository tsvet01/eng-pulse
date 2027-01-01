import SwiftUI

extension View {
    /// Opens and closes this page with the same short fade. The standard slide takes half a second.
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
    static let fadeDuration: TimeInterval = 0.15
    private var isShown = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !isShown, let page else { return }
        isShown = true
        if !animated { fade() }
        // Replaces only the button's slide. Swiping back still follows the finger.
        page.navigationItem.backAction = UIAction { [weak self] _ in self?.close() }
    }

    private func close() {
        guard let navigationController, navigationController.topViewController === page else { return }
        fade()
        navigationController.popViewController(animated: false)
    }

    private func fade() {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Self.fadeDuration
        navigationController?.view.layer.add(fade, forKey: kCATransition)
    }

    /// The screen in the navigation stack that holds this view.
    private var page: UIViewController? {
        var controller: UIViewController = self
        while let parent = controller.parent, !(parent is UINavigationController) { controller = parent }
        return controller.parent == nil ? nil : controller
    }
}
