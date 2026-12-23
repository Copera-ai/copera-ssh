@testable import APIKit
import Foundation
import Testing

@Suite struct PlatformTests {
    @Test(arguments: [("macos", APIPlatform.macos), ("windows", .windows), ("web", .web), ("toaster", .unknown)])
    func readsWhatADeviceRunsOn(value: String, platform: APIPlatform) throws {
        #expect(try JSONDecoder().decode([APIPlatform].self, from: Data("[\"\(value)\"]".utf8)) == [platform])
    }
}
