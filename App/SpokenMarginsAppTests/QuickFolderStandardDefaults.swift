import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// `Gate1AppModel`'s Quick Folder reads and writes `UserDefaults.standard`, which every app-hosted test shares (#6175).
/// A model built while another test's folder is still saved there scans that folder at launch, and the scan's late answer
/// replaces whatever the test set. A test that builds a model and depends on its Quick Folder state starts with no folder
/// and puts the keys back as they were after it ends.
@MainActor
enum QuickFolderStandardDefaults {
    static let keys: [String] = [
        QuickFolderList.LegacyKeys.bookmarkKey, QuickFolderList.LegacyKeys.nameKey, QuickFolderList.LegacyKeys.pathKey,
        QuickFolderList.LegacyKeys.lastCheckedAtKey, QuickFolderList.LegacyKeys.problemKey,
        QuickFolderList.LegacyKeys.dismissedKey, QuickFolderList.LegacyKeys.chosenAtKey,
        QuickFolderListStore.listKey, QuickFolderListStore.retiredDismissalsKey,
    ] + QuickAccessFolderState.retiredKeys

    /// Clears every Quick Folder key now and restores the earlier values in `test`'s teardown. Call it before building the
    /// model, and before any teardown block that ends the model's scans, so those run first (teardown blocks run last-in,
    /// first-out).
    static func startEmpty(in test: XCTestCase) {
        let defaults = UserDefaults.standard
        let prior = keys.map { ($0, defaults.object(forKey: $0)) }
        keys.forEach(defaults.removeObject(forKey:))
        test.addTeardownBlock {
            for (key, value) in prior {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
    }

    /// Forgets the model's folders, which ends their scans: a scan that answers after the test would otherwise save its
    /// folder back into the shared defaults after `startEmpty`'s restore, and the next test's model would scan it (#6175).
    static func endScans(of model: Gate1AppModel, in test: XCTestCase) {
        test.addTeardownBlock { @MainActor in
            while let first = model.quickAccess.folders.first { model.removeQuickAccessFolder(first.id) }
        }
    }
}
