import Foundation
import Testing
@testable import LibreChatProtocol

struct FileCatalogContractTests {
    @Test func catalogRequestMatchesTheWeb() throws {
        let request = LibreChatFileCatalogAPI.page(search: "report", view: .documents, cursor: "123.abc")
        #expect(request.method == .get)
        #expect(request.pathComponents == ["api", "files", "catalog"])
        #expect(request.queryItems == [
            URLQueryItem(name: "search", value: "report"),
            URLQueryItem(name: "view", value: "documents"),
            URLQueryItem(name: "cursor", value: "123.abc"),
        ])
        let page = try JSONDecoder().decode(FileCatalogPageDTO.self, from: Data("""
        {"files":[{"file_id":"f1","filename":"report.pdf","type":"application/pdf","bytes":10,"source":"local"}],"nextCursor":null}
        """.utf8))
        #expect(try page.files.first?.domainModel().id == "f1")
        #expect(page.nextCursor == nil)
    }
}
