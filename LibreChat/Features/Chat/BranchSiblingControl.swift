import DesignKit
import LibreChatDomain
import SwiftUI

struct BranchSiblingControl: View {
    let entry: MessageTree.BranchEntry
    let select: (MessageID) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                select(entry.siblings[entry.selectedIndex - 1].id)
            } label: {
                Image(systemName: "chevron.left")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(entry.selectedIndex == 0)
            .accessibilityLabel("Previous branch")

            Text("\(entry.selectedIndex + 1) / \(entry.siblings.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel(
                    "Branch \(entry.selectedIndex + 1) of \(entry.siblings.count)"
                )

            Button {
                select(entry.siblings[entry.selectedIndex + 1].id)
            } label: {
                Image(systemName: "chevron.right")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(entry.selectedIndex == entry.siblings.count - 1)
            .accessibilityLabel("Next branch")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .accessibilityElement(children: .contain)
    }
}
