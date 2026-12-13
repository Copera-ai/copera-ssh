@testable import TermioCore
import Testing

@Test func displayNameIsNeverEmpty() {
    #expect(!AppBrand.displayName().isEmpty)
}
