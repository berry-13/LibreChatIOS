import LibreChatDomain
import SwiftUI

/// Formats balance figures in the deployment's display mode, following the
/// web's `formatBalanceAmount` and `usageFigure`.
struct BalanceFormatter {
    /// LibreChat prices one US dollar at a million credits.
    static let creditsPerDollar = 1_000_000.0

    let configuration: BalanceConfiguration

    func amount(_ credits: Double) -> String {
        guard configuration.display == .currency else {
            return credits.formatted(.number.precision(.fractionLength(0...2)))
        }
        return cost(dollars: credits / Self.creditsPerDollar)
    }

    /// The headline figure: what has been used against the allowance, or
    /// what remains when there is no allowance to measure against.
    func headline(_ summary: BalanceSummary) -> (value: String, unit: String)? {
        if configuration.display == .percent {
            return summary.usedPercent.map { ("\($0)%", "used") }
        }
        guard let allotment = summary.allotment, summary.credits <= allotment else {
            return (amount(summary.credits), "remaining")
        }
        let used = min(allotment - summary.credits, allotment)
        return (amount(used), configuration.display == .credits ? "credits used" : "used")
    }

    /// An unsupported currency falls back to US dollars at rate 1, so an
    /// amount is never shown converted under the wrong symbol.
    private func cost(dollars: Double) -> String {
        var code = "USD"
        var rate = 1.0
        if let candidate = configuration.currencyCode?.uppercased(),
           Locale.commonISOCurrencyCodes.contains(candidate) {
            code = candidate
            rate = configuration.currencyRate ?? 1
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        let base = formatter.maximumFractionDigits
        let value = (dollars.isFinite && dollars > 0 ? dollars : 0) * rate
        let smallest = pow(10, -Double(base))
        if value > 0, value < smallest {
            return "<" + (formatter.string(from: NSNumber(value: smallest)) ?? "")
        }
        if value > 0, value < 1, base > 0 {
            formatter.maximumFractionDigits = base + 2
        }
        return formatter.string(from: NSNumber(value: value)) ?? ""
    }
}

struct BalanceSettingsPage: View {
    let appModel: AppModel
    let configuration: BalanceConfiguration

    private enum LoadState {
        case loading
        case empty
        case failed(String)
        case loaded(BalanceSummary)
    }

    @State private var state: LoadState = .loading

    private var formatter: BalanceFormatter { BalanceFormatter(configuration: configuration) }

    var body: some View {
        Form {
            switch state {
            case .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .empty:
                Section {
                    Text("This account has no balance on record yet.")
                        .foregroundStyle(.secondary)
                }
            case let .failed(message):
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Button("Try again") { Task { await load() } }
                }
            case let .loaded(summary):
                summarySection(summary)
                detailsSection(summary)
            }
        }
        .navigationTitle("Balance")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    @ViewBuilder
    private func summarySection(_ summary: BalanceSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let headline = formatter.headline(summary) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(headline.value)
                            .font(.largeTitle.bold())
                            .monospacedDigit()
                        Text(headline.unit)
                            .foregroundStyle(.secondary)
                    }
                }
                if let usedPercent = summary.usedPercent {
                    ProgressView(value: Double(usedPercent), total: 100)
                        .tint(tint(summary.tone))
                        .accessibilityLabel("Allowance used")
                        .accessibilityValue("\(usedPercent) percent")
                }
                if summary.tone != .normal {
                    Text(summary.tone == .danger ? "No credits remain." : "Your balance is running low.")
                        .font(.footnote)
                        .foregroundStyle(tint(summary.tone))
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func detailsSection(_ summary: BalanceSummary) -> some View {
        Section {
            if configuration.display == .percent || summary.allotment != nil {
                LabeledContent("Remaining", value: formatter.amount(summary.credits))
            }
            if let allotment = summary.allotment {
                LabeledContent("Allowance", value: formatter.amount(allotment))
            }
            if let refillAmount = summary.refillAmount {
                LabeledContent(
                    summary.refillsByReset ? "Resets to" : "Refill",
                    value: summary.refillsByReset
                        ? formatter.amount(refillAmount)
                        : "+" + formatter.amount(refillAmount)
                )
            }
            if let nextRefill = summary.nextRefill, nextRefill > .now {
                LabeledContent(summary.refillsByReset ? "Next reset" : "Next refill") {
                    if summary.anchored {
                        Text(nextRefill, format: .dateTime.weekday().month().day().hour().minute())
                    } else {
                        Text(nextRefill, style: .relative)
                    }
                }
            }
        }
    }

    private func tint(_ tone: BalanceSummary.Tone) -> Color {
        switch tone {
        case .normal: .accentColor
        case .warning: .orange
        case .danger: .red
        }
    }

    private func load() async {
        guard let repository = appModel.repository else { return }
        do {
            if let balance = try await repository.balance() {
                state = .loaded(BalanceSummary(balance: balance, startBalance: configuration.startBalance))
            } else {
                state = .empty
            }
        } catch is CancellationError {
            return
        } catch {
            // A stale reading wins over a failed refresh, as on the web.
            if case .loaded = state { return }
            state = .failed(error.userFacingMessage)
        }
    }
}
