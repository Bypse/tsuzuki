import Testing
@testable import SourceKit

@Test func sourceKindsKeepStableRawValues() {
    #expect(SourceKind.allCases.map(\.rawValue) == ["mangaDex", "suwayomi", "komga", "kavita", "files"])
}
