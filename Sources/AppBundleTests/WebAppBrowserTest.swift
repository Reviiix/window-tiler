@testable import AppBundle
import Testing

/// Which browser a web app belongs to (closeButtonQuits.swift): the one that's quit after it if it's left with no window.
@Suite
struct WebAppBrowserTest {
    @Test func testAWebAppBelongsToTheBrowserItWasInstalledFrom() {
        #expect(browserId(ofWebApp: "com.brave.Browser.app.abcdef") == "com.brave.Browser")
        #expect(browserId(ofWebApp: "com.brave.Browser.business.app.abcdef") == "com.brave.Browser.business")
        #expect(browserId(ofWebApp: "com.google.Chrome.app.abcdef") == "com.google.Chrome")
    }

    @Test func testOtherAppsHaveNone() {
        #expect(browserId(ofWebApp: "com.brave.Browser") == nil)
        #expect(browserId(ofWebApp: "com.brave.Browser.business") == nil)
        #expect(browserId(ofWebApp: "com.example.app.thing") == nil)
    }
}
