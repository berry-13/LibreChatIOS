import Foundation
import LibreChatProtocol
import Testing

struct SharePointTests {
    private func configuration() throws -> StartupConfigDTO {
        try JSONDecoder().decode(StartupConfigDTO.self, from: Data("""
        {"sharePointFilePickerEnabled":true,"sharePointBaseUrl":"https://demo.sharepoint.com",
         "sharePointPickerSharePointScope":"https://demo.sharepoint.com/AllSites.Read"}
        """.utf8))
    }

    @Test func onlyConfiguredOpenIDTenantCanBeUsed() throws {
        var config = try configuration()
        #expect(SharePointSite(configuration: config, provider: "local") == nil)
        let site = try #require(SharePointSite(configuration: config, provider: "openid"))
        #expect(site.pickerRequest.path == "api/auth/graph-token")
        #expect(site.pickerRequest.queryItems.first?.value == config.sharePointPickerSharePointScope)
        let url = try site.listing(parent: nil, next: nil, siteAddress: "https://demo.sharepoint.com/sites/Work/Documents?x=1")
        #expect(url.absoluteString == "https://demo.sharepoint.com/sites/Work/_api/v2.0/drives")
        #expect(throws: SharePointFailure.self) {
            try site.siteURL("https://other.sharepoint.com/sites/Work")
        }
        #expect(throws: SharePointFailure.self) {
            try site.listing(parent: nil, next: "https://other.sharepoint.com/_api/v2.0/drives?page=2")
        }
        config.sharePointPickerSharePointScope = "https://other.sharepoint.com/AllSites.Read"
        #expect(SharePointSite(configuration: config, provider: "openid") == nil)
        config = try configuration()
        config.sharePointFilePickerEnabled = false
        #expect(SharePointSite(configuration: config, provider: "openid") == nil)
    }

    @Test func oneDrivePersonalSiteUsesOnlyConfiguredOrigin() throws {
        let config = try configuration()
        let site = try #require(SharePointSite(configuration: config, provider: "openid"))
        let url = try site.listing(parent: nil, next: nil,
                                   siteAddress: "https://demo-my.sharepoint.com/personal/user_demo_com/Documents?x=1")
        #expect(url.host == "demo.sharepoint.com")
        #expect(url.path == "/_api/v2.0/sites/demo-my.sharepoint.com:/personal/user_demo_com:/drives")
        #expect(url.query == nil)
        #expect(throws: SharePointFailure.self) {
            try site.listing(parent: nil, next: nil, siteAddress: "https://other-my.sharepoint.com/personal/user")
        }
    }

    @Test func nestedSelectionUsesLibraryAndItemCoordinates() throws {
        let config = try configuration()
        let site = try #require(SharePointSite(configuration: config, provider: "openid"))
        let libraries = try SharePointPage(
            data: Data(#"{"value":[{"id":"b!docs","name":"Documents"}]}"#.utf8), parent: nil
        )
        let library = try #require(libraries.items.first)
        let folders = try SharePointPage(
            data: Data(#"{"value":[{"id":"f","name":"Work","folder":{}}]}"#.utf8), parent: library
        )
        let folder = try #require(folders.items.first)
        let url = try site.listing(parent: folder, next: nil)
        #expect(url.path == "/_api/v2.0/drives/b!docs/items/f/children")
        let page = try SharePointPage(data: Data("""
        {"value":[{"id":"a","name":"plan.pdf","file":{"mimeType":"application/pdf"}},
                  {"id":"..","name":"ignore","file":{}}]}
        """.utf8), parent: folder)
        #expect(page.items.count == 1)
        let file = try #require(page.items.first)
        let query = try file.downloadQuery
        #expect(query.map(\.name) == ["driveId", "itemId"])
        #expect(query.map(\.value) == ["b!docs", "a"])
    }
}
