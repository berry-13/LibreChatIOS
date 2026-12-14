import Foundation
import LibreChatDomain
import Testing
@testable import LibreChatProtocol

struct AgentMarketplaceContractTests {
    private func query(_ request: APIRequest<AgentListResponseDTO>) -> [String: String] {
        Dictionary(uniqueKeysWithValues: request.queryItems.map { ($0.name, $0.value ?? "") })
    }

    @Test func theListAsksForTheTabSortAndAuthorTheWayTheWebGridDoes() {
        let topPicks = query(LibreChatAgentsAPI.list(filter: AgentDirectoryFilter(category: "promoted")))
        #expect(topPicks["promoted"] == "1")
        #expect(topPicks["category"] == nil)
        #expect(topPicks["sort"] == "newest")

        let searched = query(LibreChatAgentsAPI.list(
            search: "tax",
            filter: AgentDirectoryFilter(category: "promoted", sort: .popular, mineOnly: true)
        ))
        #expect(searched["promoted"] == nil)
        #expect(searched["sort"] == "popular")
        #expect(searched["mine"] == "1")

        let finance = query(LibreChatAgentsAPI.list(search: "tax", filter: AgentDirectoryFilter(category: "finance")))
        #expect(finance["category"] == "finance")

        // Pickers that never chose a sort keep the server's recently-edited order.
        #expect(query(LibreChatAgentsAPI.list())["sort"] == nil)
    }

    @Test func categoryTabsGetReadableLabels() throws {
        let dtos = try JSONDecoder().decode([AgentCategoryDTO].self, from: Data("""
        [{"value":"promoted","label":"Promoted","count":2},
         {"value":"hr","label":"com_agents_category_hr","count":1},
         {"value":"legal","label":"Legal team"},
         {"value":"ops","label":"com_agents_category_custom"},
         {"value":"all","label":"All"}]
        """.utf8))
        #expect(LibreChatAgentMarketplaceAPI.categories(from: dtos).map(\.label) == [
            "Top Picks", "Human Resources", "Legal team", "Ops", "All"
        ])
    }
}
