import SwiftUI

extension View {
    /// Makes the back button close this page at once, just as it opens. Swiping back still follows the finger.
    func quickPage() -> some View {
        background(QuickPageAnchor().frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

extension Binding where Value == NavigationPath {
    /// Opens a page marked `quickPage()` without the standard slide. Pages opened with `isPresented` still slide.
    func open<Page: Hashable>(_ page: Page) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { wrappedValue.append(page) }
    }
}

private struct QuickPageAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> QuickPageController { QuickPageController() }
    func updateUIViewController(_ controller: QuickPageController, context: Context) {}
}

final class QuickPageController: UIViewController {
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        page?.navigationItem.backAction = UIAction { [weak self] _ in self?.close() }
    }

    private func close() {
        guard let navigationController, navigationController.topViewController === page else { return }
        navigationController.popViewController(animated: false)
    }

    /// The screen in the navigation stack that holds this view.
    private var page: UIViewController? {
        var controller: UIViewController = self
        while let parent = controller.parent, !(parent is UINavigationController) { controller = parent }
        return controller.parent == nil ? nil : controller
    }
}
