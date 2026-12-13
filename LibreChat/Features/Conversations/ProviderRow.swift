import LibreChatDomain
import SwiftUI

/// First page row: provider icon, name, and model count.
struct ProviderRow: View {
    let provider: TargetProviderGroup

    var body: some View {
        HStack(spacing: 12) {
            EndpointBrandIcon(
                endpoint: providerEndpointKey,
                model: provider.options.first?.target.model,
                iconURL: provider.iconURL,
                iconEndpoint: provider.iconEndpoint,
                size: 28
            )

            Text(provider.name)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 12)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(provider.name)
    }

    private var providerEndpointKey: String? {
        if provider.id == "agents" { return "agents" }
        if provider.id.hasPrefix("endpoint:") {
            return String(provider.id.dropFirst("endpoint:".count))
        }
        // A model spec without its own image falls back to its endpoint's
        // brand mark, matching LibreChat-web's spec icon chain.
        return provider.options.first?.target.endpoint
    }
}
