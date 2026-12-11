import XCTest
@testable import SessionKit

final class BuildIdentityTests: XCTestCase {
    func testWithoutCommitKeepsTheShippedFormat() {
        XCTAssertEqual(BuildIdentity.describe(info: ["CFBundleShortVersionString": "0.1", "CFBundleVersion": "29"]),
                       "0.1 (29)")
    }

    func testPhoneBuildNamesItsCommit() {
        let info = ["CFBundleShortVersionString": "0.1", "CFBundleVersion": "29",
                    BuildIdentity.commitInfoKey: "9d422f623d0ab775f657ad9352a23fca51280e8d"]
        XCTAssertEqual(BuildIdentity.describe(info: info), "0.1 (29) · 9d422f6")
    }

    func testEmptyOrUnexpandedCommitIsIgnored() {
        for commit in ["", "  ", "$(SM_BUILD_COMMIT)"] {
            let info = ["CFBundleShortVersionString": "0.1", "CFBundleVersion": "30", BuildIdentity.commitInfoKey: commit]
            XCTAssertEqual(BuildIdentity.describe(info: info), "0.1 (30)")
        }
    }

    func testMissingKeysSayUnknown() {
        XCTAssertEqual(BuildIdentity.describe(info: [:]), "unknown (unknown)")
    }

    func testWholeBuildReadsOwnerTestFlightNumbers() {
        // #6036: owner builds are numbered 39.1, 39.2 after upload 39; Int("39.2") is nil and turned Bridge off.
        XCTAssertEqual(BuildIdentity.wholeBuild("39"), 39)
        XCTAssertEqual(BuildIdentity.wholeBuild("39.2"), 39)
        XCTAssertEqual(BuildIdentity.wholeBuild(" 40.12 "), 40)
        XCTAssertEqual(BuildIdentity.wholeBuild("1.2.3"), 1)
        for bad in [nil, "", "0", "0.4", "abc", "39.", ".2", "39.2.1.4", "39a", "$(CURRENT_PROJECT_VERSION)"] {
            XCTAssertNil(BuildIdentity.wholeBuild(bad), String(describing: bad))
        }
    }
}
