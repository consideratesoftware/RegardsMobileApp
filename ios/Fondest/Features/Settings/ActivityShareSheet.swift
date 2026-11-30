import SwiftUI
import UIKit

/// The system share sheet for one file (TF-15 Export my data). Save to Files
/// is one of its actions. `onComplete` runs once the user picks an action and
/// it finishes, or cancels.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onComplete: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let onComplete = onComplete
        controller.completionWithItemsHandler = { _, _, _, _ in
            // UIKit calls this on the main thread.
            MainActor.assumeIsolated { onComplete() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
