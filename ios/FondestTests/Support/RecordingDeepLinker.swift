import Foundation
@testable import Regards

/// A `DeepLinker` that records every call, for channel-action tests.
@MainActor
final class RecordingDeepLinker {
    private(set) var queried: [URL] = []
    private(set) var opened: [URL] = []
    var canOpenResult: Bool
    var openResult: Bool

    init(canOpen: Bool = true, open: Bool = true) {
        self.canOpenResult = canOpen
        self.openResult = open
    }

    var linker: DeepLinker {
        DeepLinker(
            canOpen: { [self] url in
                queried.append(url)
                return canOpenResult
            },
            open: { [self] url in
                opened.append(url)
                return openResult
            }
        )
    }
}
