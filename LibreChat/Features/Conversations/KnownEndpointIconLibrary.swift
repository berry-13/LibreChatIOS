import LibreChatDomain
import SwiftUI

/// LibreChat's selector resets most non-modular target changes to a new
/// conversation. The native client does not yet implement modular multi-chat,
/// so this sheet makes that boundary explicit and never rewrites the routing
/// of an existing history in place. The dropdown has two pages: providers
/// first, then a smooth in-place push to the selected provider's models.

/// The known-endpoint logo library, mirroring LibreChat-web's
/// `UnknownIcon`: custom providers whose logo ships with the web client
/// (ollama, deepseek, groq, …) render that bundled mark, keyed by the
/// endpoint name, plus the xAI and Moonshot component marks. The web ships
/// these in its own bundle, so the native client bundles them too.
enum KnownEndpointIconLibrary {
    static let imagesByEndpoint: [String: String] = [
        "anyscale": "EndpointAnyscale",
        "apipie": "EndpointApipie",
        "cohere": "EndpointCohere",
        "deepseek": "EndpointDeepseek",
        "fireworks": "EndpointFireworks",
        "groq": "EndpointGroq",
        "helicone": "EndpointHelicone",
        "huggingface": "EndpointHuggingface",
        "mistral": "EndpointMistral",
        "mlx": "EndpointMlx",
        "ollama": "EndpointOllama",
        "openrouter": "EndpointOpenrouter",
        "perplexity": "EndpointPerplexity",
        "qwen": "EndpointQwen",
        "shuttleai": "EndpointShuttleai",
        "together.ai": "EndpointTogether",
        "unify": "EndpointUnify",
        "xai": "EndpointXai",
        "moonshot": "EndpointMoonshot",
    ]

    static func imageName(for endpoint: String?) -> String? {
        endpoint.flatMap { imagesByEndpoint[$0.lowercased()] }
    }
}
