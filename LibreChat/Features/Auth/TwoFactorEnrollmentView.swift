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
    @State private var didCopyKey = false
    @FocusState private var isCodeFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.tint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 44)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.largeTitle.bold())
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                switch step {
                case .introduction:
                    primaryButton("Set up authenticator", action: begin)
                case let .authenticator(setup):
                    authenticatorStep(setup)
                case let .backupCodes(confirmation):
                    backupCodesStep(confirmation)
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button("Back to sign in", action: cancel)
                    .frame(maxWidth: .infinity)
                    .disabled(model.isWorking)
                    .accessibilityHint("Signs out and returns to the sign-in screen.")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .animation(.default, value: step)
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
                    Text(secret)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.string = secret
                        didCopyKey = true
                    } label: {
                        Image(systemName: didCopyKey ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel(didCopyKey ? "Setup key copied" : "Copy setup key")
                }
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
            .loginFieldStyle()

        primaryButton("Verify", action: confirm)
            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @ViewBuilder
    private func backupCodesStep(_ confirmation: RequiredTwoFactorConfirmation) -> some View {
        let codes = confirmation.backupCodes.joined(separator: "\n")
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
            ForEach(confirmation.backupCodes, id: \.self) { code in
                Text(code).font(.system(.body, design: .monospaced))
            }
        }
        .textSelection(.enabled)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Backup codes")

        HStack {
            Button {
                UIPasteboard.general.string = codes
                hasSavedCodes = true
            } label: {
                Label("Copy", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
            }
            ShareLink(item: codes) {
                Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .simultaneousGesture(TapGesture().onEnded { hasSavedCodes = true })
        }
        .buttonStyle(.bordered)
        .controlSize(.large)

        Toggle("I saved these codes somewhere safe", isOn: $hasSavedCodes)
            .font(.subheadline)

        primaryButton("Finish signing in") { finish(confirmation) }
            .disabled(!hasSavedCodes)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                if model.isWorking { ProgressView() }
                Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(GreenContinueButtonStyle())
        .disabled(model.isWorking)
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
