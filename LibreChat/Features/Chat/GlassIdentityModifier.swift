import DesignKit
import LibreChatDomain
import SwiftUI

/// Tags one end of a matched-geometry Liquid Glass morph. Only one end may
/// own the identity at a time; handing it over (pill closes its identity as
/// the dropdown opens) makes the glass visibly grow out of the control.
private struct GlassIdentityModifier: ViewModifier {    let id: String
    let namespace: Namespace.ID
    let active: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if active {
                content.glassEffectID(id, in: namespace)
            } else {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    func glassIdentity(
        _ id: String,
        in namespace: Namespace.ID,
        active: Bool
    ) -> some View {
        modifier(GlassIdentityModifier(id: id, namespace: namespace, active: active))
    }
}
