import LibreChatDomain
import SwiftUI

/// LibreChat's endpoint branding, mirrored from the web client: white marks
/// on brand chips (OpenAI's chip color follows the model generation), the
/// agents quill and assistants sparkles, a bundled logo for the known
/// custom providers, and the generic custom-endpoint bot glyph last. An
/// explicit image, the agent avatar, a spec's iconURL, or a custom
/// endpoint's configured logo, always wins, falling back to the mark if
/// the image fails to load. Images load through the environment's
/// authenticated fetcher (AsyncImage cannot carry the session cookie).
struct EndpointBrandIcon: View {
    let endpoint: String?
    let model: String?
    var iconURL: URL?
    /// A bare icon value naming a built-in endpoint glyph
    /// (librechat.yaml `iconURL: openAI`), which overrides `endpoint` for
    /// the mark, like the web's `getIconKey`.
    var iconEndpoint: String? = nil
    var size: CGFloat = 26

    @Environment(\.fetchServerImage) private var fetchServerImage
    @State private var loadedImage: UIImage?
    @State private var loadFailed = false

    var body: some View {
        if let iconURL {
            imageState(for: iconURL)
        } else {
            mark
        }
    }

    @ViewBuilder
    private func imageState(for url: URL) -> some View {
        Group {
            if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .scaledToFill()
                    .clipShape(Circle())
            } else {
                mark
                    .opacity(loadFailed ? 1 : 0.35)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: url) {
            if let cached = ServerEntityImageStore.cachedImage(for: url) {
                loadedImage = cached
                loadFailed = false
                return
            }
            loadedImage = nil
            loadFailed = false
            let sessionGeneration = ServerEntityImageStore.currentSessionGeneration()
            guard let data = await fetchServerImage(url),
                  let decoded = ServerEntityImageStore.downsampledImage(from: data) else {
                loadFailed = true
                return
            }
            ServerEntityImageStore.store(decoded, for: url, sessionGeneration: sessionGeneration)
            loadedImage = decoded
        }
    }

    /// The bundled mark: the known-endpoint logo for custom providers,
    /// else the built-in endpoint glyph. Always bounded to `size`, the
    /// raw logo image has no intrinsic size a row or pill could rely on.
    /// Bundled logos sit on a strongly-rounded tile (app-icon silhouette)
    /// so every provider surface reads as one rounded icon family: circle
    /// server images, rounded-tile bundled marks.
    @ViewBuilder
    private var mark: some View {
        Group {
            if let asset = KnownEndpointIconLibrary.imageName(for: glyphKey) {
                Image(asset)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size * 0.1)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            } else {
                glyph
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var glyph: some View {
        switch glyphKey {
        case "openai":
            brandChip(imageName: "BrandOpenAI", background: openAIChipColor)
        case "azureopenai", "azure":
            Image("BrandAzure")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.92, height: size * 0.92)
                .foregroundStyle(.primary)
        case "anthropic":
            Image("BrandAnthropic")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.85, height: size * 0.85)
                .foregroundStyle(.primary)
        case "bedrock":
            Image("BrandBedrock")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.85, height: size * 0.85)
                .foregroundStyle(.primary)
        case "google":
            Image("BrandGoogleG")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.85, height: size * 0.85)
                .foregroundStyle(.primary)
        case "agents":
            FeatherShape()
                .fill(.primary)
                .frame(width: size * 0.85, height: size * 0.85)
                .accessibilityHidden(true)
        case "assistants", "azureassistants":
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.72, weight: .medium))
                .frame(width: size, height: size)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        default:
            // The web client's generic custom-endpoint mark (lucide's bot).
            BotGlyph()
                .frame(width: size * 0.85, height: size * 0.85)
                .accessibilityHidden(true)
        }
    }

    private func brandChip(
        imageName: String,
        background: Color
    ) -> some View {
        Image(imageName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .padding(size * 0.19)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(background)
            }
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }

    /// LibreChat's `getOpenAIColor`: black for o*/gpt-5+, purple for gpt-4,
    /// green otherwise.
    private var openAIChipColor: Color {
        let lowered = model?.lowercased() ?? ""
        if lowered.range(of: #"\bo\d\b"#, options: .regularExpression) != nil
            || lowered.range(of: #"\bgpt-[5-9](\.\d+)?\b"#, options: .regularExpression) != nil {
            return .black
        }
        if lowered.contains("gpt-4") { return Color(red: 0.671, green: 0.408, blue: 1.0) }
        return Color(red: 0.098, green: 0.765, blue: 0.49)
    }

    private var glyphKey: String {
        (iconEndpoint ?? endpoint ?? "").lowercased()
    }
}
