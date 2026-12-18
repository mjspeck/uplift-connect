import Foundation

/// A release's semantic version, `X.Y.Z`. Release tags are `vX.Y.Z`, and build-app.sh writes the
/// bare `X.Y.Z` into the app's `CFBundleShortVersionString`.
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `X.Y.Z` or a tag, `vX.Y.Z`. Anything else, such as a pre-release suffix, is nil.
    public init?(_ string: String) {
        let bare = string.hasPrefix("v") ? string.dropFirst() : Substring(string)
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        // Int() alone would also take a sign, such as `1.2.+3`.
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2])
        else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    /// The version GitHub's `releases/latest` page redirected to: `…/releases/tag/vX.Y.Z`. A
    /// repository with no release redirects to `…/releases`, which is nil.
    public init?(latestReleaseURL url: URL) {
        let components = url.pathComponents
        guard components.count >= 3, components[components.count - 2] == "tag",
              components[components.count - 3] == "releases"
        else { return nil }
        self.init(components[components.count - 1])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
