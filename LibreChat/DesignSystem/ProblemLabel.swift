import SwiftUI

/// The one way to tell a person that something went wrong, inside a screen.
///
/// Only the symbol is red. A whole red paragraph is hard to read, and in dark
/// mode it glows; the words stay in the colour of the text around them.
struct ProblemLabel: View {
    private let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label {
            Text(message)
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }
}
