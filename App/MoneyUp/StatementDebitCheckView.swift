import MoneyUpCore
import SwiftUI

/// Selections live only while this comparison is visible. They never change the journal.
struct StatementDebitCheckView: View {
    typealias Check = BankStatement.DebitCheck
    let check: Check

    @State private var bank = Check.BankResult.unverified
    @State private var purchases = Check.Purchases.unsure

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("banks.check.rows", value: String(check.statementCount))
                LabeledContent("banks.check.postings", value: String(check.ledgerCount))
                Text("banks.check.scope")
                    .font(.footnote)
                    .foregroundStyle(Color.moneyUpSecondary)
                if check.supportsPairReview {
                    questions
                } else {
                    Text("banks.check.many")
                }
            }
            .padding(.vertical, 8)
        } label: {
            Label("banks.check.title", systemImage: "doc.text.magnifyingglass")
        }
        .privacySensitive()
    }

    @ViewBuilder
    private var questions: some View {
        let result = check.assess(bank: bank, purchases: purchases)
        Picker("banks.check.bank", selection: $bank) {
            Text("banks.check.unverified").tag(Check.BankResult.unverified)
            Text("banks.check.one").tag(Check.BankResult.oneDebit)
            if check.statementCount == 2 {
                Text("banks.check.two").tag(Check.BankResult.twoDebits)
                Text("banks.check.reversed").tag(Check.BankResult.oneReversed)
            }
        }
        .pickerStyle(.menu)
        if bank != .unverified {
            Picker("banks.check.purchases", selection: $purchases) {
                Text("banks.check.unsure").tag(Check.Purchases.unsure)
                Text("banks.check.once").tag(Check.Purchases.once)
                Text("banks.check.twice").tag(Check.Purchases.twice)
            }
            .pickerStyle(.menu)
        }
        if let outflow = result.netOutflow {
            ReviewMoneyRow("banks.check.net", outflow, emphasized: true)
        }
        Text(message(result.guidance))
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ guidance: Check.Guidance) -> LocalizedStringKey {
        switch guidance {
        case .verifyBank: "banks.check.verifyBank"
        case .verifyPurchases: "banks.check.verifyPurchases"
        case .checkExtraDebit: "banks.check.extra"
        case .checkOtherPayment: "banks.check.other"
        case .checkLedger: "banks.check.ledger"
        case .onePurchase: "banks.check.single"
        case .twoPurchases: "banks.check.both"
        case .reversal: "banks.check.reversal"
        }
    }
}
