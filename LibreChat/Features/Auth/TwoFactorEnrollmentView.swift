import LibreChatDomain
import SwiftUI
import UIKit

/// Required two-factor enrollment, shown when the server will not issue a
/// session until the account sets up an authenticator. Mirrors the web
/// `/login/2fa/setup` journey: generate a key, confirm one code, save the
/// backup codes, then finish signing in.
struct TwoFactorEnrollmentView: View {
    let model: AppModel

    private enum Step: Equatable {
        case introduction
        case authenticator(TwoFactorSetup)
        case backupCodes(RequiredTwoFactorConfirmation)
    }

    @State private var step: Step = .introduction
    @State private var code = ""
    @State private var hasSavedCodes = false
    /// Acknowledgement is single-use, so a failed finalize retries with the
    /// finalization token instead of acknowledging again.
    @State private var finalizationToken: String?
    /// Kept so a failure while installing the session locally retries only
    /// that step, never the spent finalization token.
    @State private var enrolledSession: AuthenticatedSession?
    @State private var errorMessage: String?
    @FocusState private var isCodeFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // The code field needs the room above the keyboard.
                    if !isEnteringCode {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 44, weight: .regular))
                            .foregroundStyle(.tint)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(title)
                            .font(.largeTitle.bold())
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    switch step {
                    case .introduction: EmptyView()
                    case let .authenticator(setup): authenticatorStep(setup)
                    case let .backupCodes(confirmation): backupCodesStep(confirmation)
                    }

                    if let errorMessage {
                        ProblemLabel(errorMessage)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("problem")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollsToProblem(errorMessage)
            .hidesBehindTheClock()
            .safeAreaInset(edge: .bottom, spacing: 0) { mainAction }
            .background { AppBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back to sign in", action: cancel)
                        .disabled(model.isWorking)
                        .accessibilityHint("Signs out and returns to the sign-in screen.")
                }
            }
            .animation(.default, value: step)
        }
    }

    @ViewBuilder
    private var mainAction: some View {
        switch step {
        case .introduction:
            MainActionBar(title: "Set up authenticator", isWorking: model.isWorking, action: begin)
        case .authenticator:
            MainActionBar(title: "Verify", isWorking: model.isWorking, action: confirm)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case let .backupCodes(confirmation):
            MainActionBar(title: "Finish signing in", isWorking: model.isWorking) { finish(confirmation) }
                .disabled(!hasSavedCodes)
        }
    }

    private var isEnteringCode: Bool {
        if case .authenticator = step { true } else { false }
    }

    private var title: String {
        switch step {
        case .introduction: "Set up two-factor authentication"
        case .authenticator: "Add to your authenticator"
        case .backupCodes: "Save your backup codes"
        }
    }

    private var subtitle: String {
        let server = model.selectedServer?.displayName ?? "This server"
        return switch step {
        case .introduction:
            "\(server) requires two-factor authentication. Set it up now to finish signing in."
        case .authenticator:
            "Add the key to an authenticator app, then enter the 6-digit code it shows."
        case .backupCodes:
            "Each code signs you in once if you lose your authenticator. They are not shown again."
        }
    }

    @ViewBuilder
    private func authenticatorStep(_ setup: TwoFactorSetup) -> some View {
        if let url = setup.otpauthURL {
            Link(destination: url) {
                Label("Open in authenticator app", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }

        if let secret = setup.secret {
            VStack(alignment: .leading, spacing: 6) {
                Text("Setup key")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline) {
                    SetupKeyText(secret: secret)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyButton(title: "Copy setup key", text: secret)
                        .labelStyle(.iconOnly)
                }
                .hiddenWhileAway()
                .padding(14)
                .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }

        TextField("Authentication code", text: $code)
            .textContentType(.oneTimeCode)
            .keyboardType(.numberPad)
            .submitLabel(.go)
            .focused($isCodeFocused)
            .onSubmit(confirm)
            .hiddenWhileAway()
            .loginFieldStyle()
    }

    @ViewBuilder
    private func backupCodesStep(_ confirmation: RequiredTwoFactorConfirmation) -> some View {
        let codes = confirmation.backupCodes.joined(separator: "\n")
        BackupCodeList(codes: confirmation.backupCodes)
            .padding(14)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        let row = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout())
        row {
            CopyButton(title: "Copy", spokenTitle: "Copy backup codes", text: codes) { hasSavedCodes = true }
            ShareLink(item: codes) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .simultaneousGesture(TapGesture().onEnded { hasSavedCodes = true })
        }
        .labelStyle(FullWidthLabelStyle())
        .buttonStyle(.bordered)
        .controlSize(.large)

        Toggle("I saved these codes somewhere safe", isOn: $hasSavedCodes)
            .font(.subheadline)
    }

    private func begin() {
        run {
            step = .authenticator(try await model.beginRequiredTwoFactorSetup())
            isCodeFocused = true
        }
    }

    private func confirm() {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isWorking else { return }
        run {
            let confirmation = try await model.confirmRequiredTwoFactorSetup(code: trimmed)
            code = ""
            step = .backupCodes(confirmation)
        }
    }

    private func finish(_ confirmation: RequiredTwoFactorConfirmation) {
        run {
            if let enrolledSession {
                try await model.adoptEnrolledSession(enrolledSession)
                return
            }
            let token: String
            if let finalizationToken {
                token = finalizationToken
            } else {
                token = try await model.acknowledgeRequiredTwoFactorSetup(
                    acknowledgementToken: confirmation.acknowledgementToken
                )
                finalizationToken = token
            }
            let session = try await model.finalizeRequiredTwoFactorSetup(finalizationToken: token)
            enrolledSession = session
            try await model.adoptEnrolledSession(session)
        }
    }

    private func cancel() {
        run { try await model.cancelRequiredTwoFactorSetup() }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !model.isWorking else { return }
        errorMessage = nil
        Task {
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.userFacingMessage
            }
        }
    }
}

/// In groups of four, which authenticator apps accept too. As one long word it
/// gets hyphens at the end of a line, and those are not part of the key.
struct SetupKeyText: View {
    let secret: String

    var body: some View {
        Text(Self.grouped(secret))
            .font(.system(.body, design: .monospaced))
            .speechSpellsOutCharacters()
            .textSelection(.enabled)
    }

    static func grouped(_ secret: String) -> String {
        stride(from: 0, to: secret.count, by: 4)
            .map { String(secret.dropFirst($0).prefix(4)) }
            .joined(separator: " ")
    }
}

/// Each code on one line: two beside each other where they fit, else below each
/// other, and smaller before one would break.
struct BackupCodeList: View {
    let codes: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: codes.count, by: 2)), id: \.self) { index in
                    GridRow {
                        ForEach(codes[index..<min(index + 2, codes.count)], id: \.self) { Text($0) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(codes, id: \.self) { Text($0).minimumScaleFactor(0.4) }
            }
        }
        .font(.system(.body, design: .monospaced))
        .lineLimit(1)
        .speechSpellsOutCharacters()
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hiddenWhileAway()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Backup codes")
    }
}

private struct FullWidthLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration).frame(maxWidth: .infinity)
    }
}
