import Foundation
import Testing
import UpliftUpdate

@Suite struct ReleaseVersionTests {
    @Test func parsesVersionsAndTags() {
        #expect(ReleaseVersion("1.2.3") == ReleaseVersion(major: 1, minor: 2, patch: 3))
        #expect(ReleaseVersion("v10.0.12") == ReleaseVersion(major: 10, minor: 0, patch: 12))
        #expect(ReleaseVersion("1.2.3")?.description == "1.2.3")
    }

    @Test(arguments: ["", "1.2", "1.2.3.4", "1..3", "v1.2.3-rc1", "1.2.3.post1.dev3+g1a2b3c4", "vv1.2.3", "1.2.+3", "1.2.٣"])
    func rejectsAnythingButXYZ(_ string: String) {
        #expect(ReleaseVersion(string) == nil)
    }

    @Test func comparesNumericallyNotAsText() {
        #expect(ReleaseVersion("1.10.0")! > ReleaseVersion("1.9.9")!)
        #expect(ReleaseVersion("2.0.0")! > ReleaseVersion("1.99.99")!)
        #expect(ReleaseVersion("1.2.10")! > ReleaseVersion("1.2.9")!)
        #expect(!(ReleaseVersion("1.2.3")! > ReleaseVersion("1.2.3")!))
    }

    @Test func readsTheVersionTheLatestReleaseRedirectsTo() {
        let tag = URL(string: "https://github.com/mjspeck/uplift-connect/releases/tag/v1.6.0")!
        #expect(ReleaseVersion(latestReleaseURL: tag) == ReleaseVersion("1.6.0"))
        // No release yet: GitHub redirects to the release list.
        #expect(ReleaseVersion(latestReleaseURL: URL(string: "https://github.com/mjspeck/uplift-connect/releases")!) == nil)
        // The redirect didn't happen, or went somewhere else.
        #expect(ReleaseVersion(latestReleaseURL: URL(string: "https://github.com/mjspeck/uplift-connect/releases/latest")!) == nil)
        #expect(ReleaseVersion(latestReleaseURL: URL(string: "https://github.com/login")!) == nil)
    }
}
