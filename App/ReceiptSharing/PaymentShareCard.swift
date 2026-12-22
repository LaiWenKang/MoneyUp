import MoneyUpCore
import SwiftUI

struct PaymentShareCard: View {
    enum Phase {
        case loading
        case ready(SharedPayment)
        case failed(SharedPayment.Problem)
    }

    let phase: Phase
    let busy: Bool
    let save: (SharedPayment) -> Void
    let close: () -> Void
    @State private var concealed = false

    private var ink: Color {
        .accentColor
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "wallet.bifold.fill").foregroundStyle(ink).accessibilityHidden(true)
                Text(verbatim: "MoneyUp").font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .label))
                        .frame(width: 30, height: 30)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("share.close")
                .disabled(busy)
            }
            .padding(.horizontal, 20).padding(.vertical, 6)
            ScrollView {
                VStack(spacing: 18) {
                    switch phase {
                    case .loading:
                        ProgressView("share.loading").padding(.top, 70)
                    case let .ready(item):
                        preview(item)
                    case let .failed(reason):
                        Image(systemName: "doc.text.magnifyingglass").font(.largeTitle).foregroundStyle(ink)
                            .accessibilityHidden(true).padding(.top, 28)
                        Text("share.unavailable").font(.title2.bold())
                        Text(problem(reason)).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 8).frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            if case let .ready(item) = phase {
                Button { save(item) } label: {
                    HStack {
                        if busy { ProgressView().tint(Color(uiColor: .systemBackground)) }
                        else { Label("share.add", systemImage: "tray.and.arrow.down") }
                    }
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .tint(ink)
                .disabled(busy)
                .accessibilityIdentifier("share-payment-add")
                .padding(.horizontal, 22).padding(.vertical, 12)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .privacySensitive()
    }

    private func preview(_ item: SharedPayment) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                HStack {
                    Label("share.payment", systemImage: "doc.text").font(.subheadline.weight(.medium))
                    Spacer()
                    Button { concealed.toggle() } label: {
                        Image(systemName: concealed ? "eye.slash" : "eye").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(concealed ? "share.show" : "share.hide")
                }
                .foregroundStyle(ink)
                Text(verbatim: concealed ? "••••" : item.money.currency.value + " " +
                     item.money.amount.formatted(.number.precision(.fractionLength(2))))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                    .accessibilityIdentifier("share-payment-amount")
                if let merchant = item.merchant {
                    if !concealed { Text(verbatim: merchant).font(.headline).multilineTextAlignment(.center) }
                } else {
                    Label("share.transfer", systemImage: "arrow.left.arrow.right").font(.subheadline.weight(.medium))
                }
                if let day = item.date(in: FinancialPeriodBoundary.gregorianCalendar()) {
                    Text(day, style: .date).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("share.date").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 26).padding(.top, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            Text("share.next").multilineTextAlignment(.center).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func problem(_ value: SharedPayment.Problem) -> LocalizedStringKey {
        switch value {
        case .status: "share.status"
        case .amount: "share.amount_error"
        case .tooLarge: "share.limit"
        case .setup: "share.setup"
        case .full: "share.full"
        case .unsupported: "share.unsupported"
        case .unavailable: "share.storage"
        }
    }
}
