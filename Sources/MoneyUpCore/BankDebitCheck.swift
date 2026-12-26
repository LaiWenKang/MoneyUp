import Foundation

extension BankStatement {
    /// An in-memory comparison, scoped to one statement and the selected account.
    /// Identical rows are not proof of distinct charges or a reversal.
    public struct DebitCheck: Equatable, Sendable {
        public let statementCount: Int
        public let ledgerCount: Int
        public let unitAmount: Money

        public enum BankResult: Hashable, Sendable {
            case unverified, oneDebit, twoDebits, oneReversed
        }

        public enum Purchases: Hashable, Sendable {
            case unsure, once, twice
        }

        public enum Guidance: Equatable, Sendable {
            case verifyBank, verifyPurchases, checkExtraDebit, checkOtherPayment
            case checkLedger, onePurchase, twoPurchases, reversal
        }

        public struct Assessment: Equatable, Sendable {
            public let netOutflow: Money?
            public let guidance: Guidance
        }

        /// Only offer the short comparison for one or two rows. Larger groups
        /// need a line-by-line review rather than an assumed two-charge result.
        public var supportsPairReview: Bool { statementCount <= 2 && ledgerCount <= 2 }

        public func assess(bank: BankResult, purchases: Purchases) -> Assessment {
            guard supportsPairReview, bank != .unverified,
                  bank == .oneDebit || statementCount == 2 else {
                return Assessment(netOutflow: nil, guidance: .verifyBank)
            }
            let twice = bank == .twoDebits
            let outflow = twice ? try? unitAmount.adding(unitAmount) : unitAmount
            let guidance: Guidance
            switch purchases {
            case .unsure: guidance = .verifyPurchases
            case .once where twice: guidance = .checkExtraDebit
            case .twice where !twice: guidance = .checkOtherPayment
            case .twice: guidance = .twoPurchases
            case .once where bank == .oneReversed: guidance = .reversal
            case .once where ledgerCount > 1: guidance = .checkLedger
            case .once: guidance = .onePurchase
            }
            return Assessment(netOutflow: outflow, guidance: guidance)
        }
    }
}
