import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5535: with nothing stored under `skipUnit` (a fresh install, or a listener who never opened Text Navigation), Back
/// and Forward on text move by sentence. A stored choice, paragraph included, is kept. The host tests cover the rule
/// (TextSkipRuleTests); these cover the model reading it at launch.
@MainActor
final class TextSkipDefaultTests: XCTestCase {
    private var savedSkipUnit: String?

    override func setUp() {
        super.setUp()
        savedSkipUnit = UserDefaults.standard.string(forKey: "skipUnit")
    }

    override func tearDown() {
        if let savedSkipUnit {
            UserDefaults.standard.set(savedSkipUnit, forKey: "skipUnit")
        } else {
            UserDefaults.standard.removeObject(forKey: "skipUnit")
        }
        super.tearDown()
    }

    func testAModelWithNoStoredChoiceSkipsTextBySentence() {
        UserDefaults.standard.removeObject(forKey: "skipUnit")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        XCTAssertEqual(model.skipUnit, "sentence")
    }

    func testAStoredParagraphChoiceIsKeptAndStillUsed() {
        UserDefaults.standard.set("paragraph", forKey: "skipUnit")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        XCTAssertEqual(model.skipUnit, "paragraph")
        model.resetAndSeed()
        XCTAssertEqual(model.skipUnit, "paragraph", "seeding a Library never resets the listener's choice")
    }

    func testAStoredSectionChoiceIsKept() {
        UserDefaults.standard.set("section", forKey: "skipUnit")
        XCTAssertEqual(Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient()).skipUnit, "section")
    }
}
