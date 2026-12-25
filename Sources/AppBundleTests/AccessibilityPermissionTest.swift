@testable import AppBundle
import Testing

/// The permission check's constants are looked up by name, so a build made on an older macOS works on a newer one.
struct AccessibilityPermissionTest {
    @Test func testConstantsAreFoundByName() {
        #expect(applicationServicesConstant("kAXTrustedCheckOptionPrompt") == axTrustedCheckOptionPrompt)
        #expect(applicationServicesConstant("kAXNoSuchConstant") == nil)
    }

    @Test func testAllAppsConstantsAreThereFromMacOS27_3() {
        let names = ["kAXTrustedCheckOptionTargetBundleIdentifier", "kAXTrustedCheckTargetAllApplications"]
        if #available(macOS 27.3, *) {
            for name in names { #expect(applicationServicesConstant(name)?.isEmpty == false) }
        }
    }
}
