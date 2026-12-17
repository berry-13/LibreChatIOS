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

    private func searchPage(_ directory: SharePointDirectory, site: SharePointSite) throws -> SharePointDirectoryPage {
        let data = Data(#"""
        {"PrimaryQueryResult":{"RelevantResults":{"TotalRows":5,"Table":{"Rows":[
          {"Cells":[{"Key":"Title","Value":"Plan"},{"Key":"Path","Value":"https://demo.sharepoint.com/sites/Plan?ignored=true"},
            {"Key":"SiteId","Value":"{10000000-1111-2222-3333-444444444444}"},
            {"Key":"WebId","Value":"20000000-1111-2222-3333-444444444444"},
            {"Key":"ListId","Value":"30000000-1111-2222-3333-444444444444"},{"Key":"ListItemID","Value":"12"}]},
          {"Cells":[{"Key":"Title","Value":"Outside"},{"Key":"Path","Value":"https://other.sharepoint.com/sites/Plan"},
            {"Key":"SiteId","Value":"10000000-1111-2222-3333-444444444444"},
            {"Key":"WebId","Value":"40000000-1111-2222-3333-444444444444"}]}
        ]}}}}
        """#.utf8)
        return try SharePointDirectoryPage(data: data, directory: directory, start: 0, tenant: site)
    }

    @Test func organizationSearchKeepsTenantAndUsesUnfilteredCursor() throws {
        let config = try configuration()
        let site = try #require(SharePointSite(configuration: config, provider: "openid"))
        let page = try searchPage(.organization, site: site)
        #expect(page.locations.map(\.name) == ["Plan"])
        #expect(page.next == 2)
        let location = try #require(page.locations.first)
        let url = try site.listing(parent: nil, next: nil, location: location)
        #expect(url.host == "demo.sharepoint.com")
        #expect(url.path.hasSuffix("/drives"))
        #expect(url.query == nil)
        let search = try site.search(.organization, text: "Design & planning", start: 2)
        let query = URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.contains(URLQueryItem(name: "startrow", value: "2")) == true)
        #expect(query?.first?.value?.contains("contentclass:STS_Site") == true)
    }

    @Test func sharedFilesAndLibrariesResolveDriveCoordinates() throws {
        let config = try configuration()
        let site = try #require(SharePointSite(configuration: config, provider: "openid"))
        let files = try searchPage(.files, site: site)
        let file = try #require(files.locations.first)
        let url = try site.listing(parent: nil, next: nil, location: file)
        #expect(url.path.hasSuffix("/items/12/driveItem"))
        let record = Data(#"{"id":"doc","file":{},"name":"plan.docx","parentReference":{"driveId":"b!team"}}"#.utf8)
        let page = try SharePointPage(data: record, parent: nil, location: file)
        let item = try #require(page.items.first)
        let download = try item.downloadQuery
        #expect(download.map(\.value) == ["b!team", "doc"])
        let libraries = try searchPage(.libraries, site: site)
        let library = try #require(libraries.locations.first)
        let children = try site.listing(parent: nil, next: nil, location: library)
        #expect(children.path.hasSuffix("/drive/root/children"))
        let folders = try SharePointPage(data: Data(#"""
        {"value":[{"id":"folder","folder":{},"name":"Work","parentReference":{"driveId":"b!team"}}]}
        """#.utf8), parent: nil, location: library)
        let folder = try #require(folders.items.first)
        let nested = try site.listing(parent: folder, next: nil, location: library)
        #expect(nested.path == "/_api/v2.0/drives/b!team/items/folder/children")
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
