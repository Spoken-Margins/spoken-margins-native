import Foundation
import SessionKit
import SessionKitTestInputs
import XCTest

/// Help's share-sheet guide says what the share extension accepts (#5305). These tests hold that list to the
/// extension's real activation rule, so the guide can't promise a type the extension dropped or miss one it added.
final class ShareSheetHelpTests: XCTestCase {
    /// Types the extension takes that the guide deliberately doesn't name: Safari's page script hands over a
    /// property list, which a listener never shares by name.
    private static let unnamedTypes: Set<String> = ["com.apple.property-list"]

    static func conformedUTIs(inRule rule: String) -> Set<String> {
        let regex = try! NSRegularExpression(pattern: #"UTI-CONFORMS-TO "([^"]+)""#)
        let range = NSRange(rule.startIndex..., in: rule)
        return Set(regex.matches(in: rule, range: range).compactMap { match in
            Range(match.range(at: 1), in: rule).map { String(rule[$0]) }
        })
    }

    private func activationRule() throws -> String {
        let data = try TestInputs.data(.appShareExtension, "Info.plist")
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let ext = try XCTUnwrap(plist["NSExtension"] as? [String: Any])
        let attributes = try XCTUnwrap(ext["NSExtensionAttributes"] as? [String: Any])
        return try XCTUnwrap(attributes["NSExtensionActivationRule"] as? String)
    }

    private var expected: Set<String> {
        Set(ShareSheetHelp.acceptedTypeIdentifiers).union(Self.unnamedTypes)
    }

    func testTheGuideNamesExactlyTheTypesTheShareExtensionAccepts() throws {
        let rule = try activationRule()
        let found = Self.conformedUTIs(inRule: rule)
        XCTAssertFalse(found.isEmpty, "No UTI-CONFORMS-TO clause found in the activation rule")
        XCTAssertEqual(found, expected, "Update ShareSheetHelp.acceptsLine and acceptedTypeIdentifiers with the extension's rule")
    }

    func testDroppingATypeFromTheRuleIsCaught() throws {
        let rule = try activationRule()
        let withoutPDF = rule.replacingOccurrences(
            of: #"ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO "com.adobe.pdf" || "#,
            with: ""
        )
        XCTAssertNotEqual(withoutPDF, rule, "The drift check didn't remove anything")
        XCTAssertNotEqual(Self.conformedUTIs(inRule: withoutPDF), expected)
    }

    func testStepsAreFiveFullSentences() {
        XCTAssertEqual(ShareSheetHelp.steps.count, 5)
        for step in ShareSheetHelp.steps {
            XCTAssertFalse(step.trimmingCharacters(in: .whitespaces).isEmpty)
            XCTAssertTrue(step.hasSuffix("."), "Step should end in a full stop: \(step)")
        }
    }

    /// #5529: iOS 26 has no Done button in the share sheet's Apps list (it closes with checkmarks) and no Share
    /// button in Safari's compact tab bar (Share is in the ••• menu). A revert to either old word fails here.
    func testStepsUseTheLabelsIOS26Shows() {
        XCTAssertEqual(
            ShareSheetHelp.steps.first,
            "In any app, tap Share. In Safari, tap Share, or tap ••• at the bottom of the screen and then Share."
        )
        XCTAssertEqual(
            ShareSheetHelp.steps.last,
            "Drag Spoken Margins to where you want it, then tap the checkmark at the top right to save. Tap the one at the top left to close the list."
        )
        for step in ShareSheetHelp.steps {
            XCTAssertFalse(step.contains("Done"), "iOS 26's Apps list has no Done button: \(step)")
        }
    }
}
