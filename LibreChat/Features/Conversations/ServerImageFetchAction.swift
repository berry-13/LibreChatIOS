import LibreChatDomain
import SwiftUI

/// LibreChat's endpoint branding, mirrored from the web client: white marks
/// on brand chips (OpenAI's chip color follows the model generation), the
/// agents quill and assistants sparkles, a bundled logo for the known
/// custom providers, and the generic custom-endpoint bot glyph last. An
/// explicit image, the agent avatar, a spec's iconURL, or a custom
/// endpoint's configured logo, always wins, falling back to the mark if
/// the image fails to load.
/// Authenticated fetcher for server-hosted entity images, injected through
/// the environment. Servers with secure image links reject plain image
/// requests without the session's refresh cookie, so views can never load
/// these with a bare AsyncImage, the fetcher rides the profile's transport.
struct ServerImageFetchAction {
    var fetch: @MainActor (URL) async -> Data?

    @MainActor
    func callAsFunction(_ url: URL) async -> Data? { await fetch(url) }
}
