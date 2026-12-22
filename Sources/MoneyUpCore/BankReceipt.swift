import Foundation

/// A screenshot can suggest fields. It cannot establish settlement or prove
/// that the sender and recipient accounts belong to the same person.
public enum BankReceiptReview: Equatable, Sendable {
    case merchantPayment
    case checkTransfer
    case unconfirmed
    case unclearAmount
}

enum BankReceipt {
    typealias Parser = ReceiptTextParser

    private static let transferMarkers = [
        "transfer successful", "transfer unsuccessful", "transfer failed", "transfer pending",
        "transfer amount", "transfer completed", "transfer to", "transferred to", "transfer receipt",
        "fast transfer", "bank payment", "funds transfer", "fund transfer", "bank transfer", "instant transfer", "interbank giro",
        "pindahan dana", "pindahan wang", "resit pindahan", "转账回执", "轉帳收據",
        "pindahan berjaya", "pemindahan berjaya", "jumlah pindahan", "amaun pindahan",
        "转账成功", "转账金额", "转账失败", "轉帳成功", "轉帳金額", "轉帳失敗"
    ]
    private static let stopMarkers = [
        "not approved", "incomplete", "not paid", "not sent", "on hold", "unsuccessful", "fail", "not successful", "not completed", "pending", "scheduled", "processing",
        "declined", "rejected", "revers", "refund", "cancel", "in progress",
        "received", "incoming", "credited to", "not authorised", "not authorized", "not processed",
        "has expired", "timed out", "unsent", "in review", "awaiting", "under review", "waiting for approval",
        "not yet completed", "not made", "not yet paid", "not yet sent", "payment request", "request to pay",
        "please confirm", "confirm payment", "confirm transfer", "slide to confirm", "swipe to confirm",
        "swipe to pay", "please approve", "approval required", "authorisation required", "authorization required",
        "on the way", "will be made", "will be transferred", "will be processed", "being processed",
        "money added to", "funds credited", "credit advice", "money credited", "credited into", "transfer in progress",
        "sila sahkan", "sahkan pembayaran", "permintaan bayaran", "pindahan masuk", "dalam semakan",
        "请确认", "請確認", "确认付款", "確認付款", "待授权", "待授權", "等待批准", "转账申请", "轉帳申請",
        "已收钱", "已收錢", "收款通知", "转账中", "轉帳中", "待付款", "待支付", "款项已存入", "款項已存入",
        "gagal", "dalam proses", "ditolak", "tidak berjaya", "tertunda", "belum", "diproses", "menunggu", "dijadualkan",
        "dibatalkan", "bayaran balik", "diterima", "dikreditkan", "tidak selesai", "tidak lulus",
        "已到账", "已到賬", "已入账", "已入帳", "未成功", "未完成", "不成功", "未付款", "支付中",
        "已退回", "冲正", "沖正", "交易关闭", "交易關閉", "拒绝", "拒絕", "过期", "過期", "退款", "撤销", "撤銷", "取消", "失败", "失敗",
        "待处理", "待處理", "处理中", "處理中", "预约", "預約", "收款成功", "已收款", "转入", "轉入"
    ]
    private static let completed = [
        "success", "successful", "completed", "payment successful", "payment completed",
        "transaction successful", "transaction completed", "transfer successful", "transfer completed",
        "berjaya", "pembayaran berjaya", "bayaran berjaya", "transaksi berjaya", "pemindahan berjaya",
        "pindahan berjaya", "成功", "交易成功", "付款成功", "支付成功", "转账成功", "轉帳成功"
    ]
    private static let amountLabels = [
        "transaction amount", "transfer amount", "payment amount", "amount paid", "amount transferred",
        "total amount", "amount in", "amount", "jumlah pembayaran", "jumlah bayaran", "jumlah pindahan",
        "amaun pindahan", "amaun transaksi", "jumlah transaksi", "jumlah", "amaun",
        "实付金额", "實付金額", "实付", "實付", "交易金额", "交易金額", "支付金额", "支付金額", "付款金额", "付款金額", "转账金额", "轉帳金額", "金额", "金額"
    ]
    private static let merchantLabels = [
        "merchant name", "merchant", "nama peniaga", "peniaga", "商户名称", "商戶名稱", "商家名称", "商家", "商户", "商戶"
    ]

    static func read(
        _ input: Parser.CleanedReceiptInput, now: Date, calendar: Calendar,
        prefersDayFirst: Bool, requiresReview: Bool, fromPaymentShare: Bool = false
    ) -> ReceiptParseResult? {
        // Normalize only status/network evidence. Never rewrite the numeric
        // input, for example to turn an OCR guess into a valid digit.
        let text = input.lines.joined(separator: " ").precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"\p{Cf}"#, with: "", options: .regularExpression)
            .lowercased()
        let layout = fromPaymentShare ? ShareLayout.match(input.lines, text: text) : nil
        let lines = layout?.normalize(input.lines) ?? input.lines
        let duitNow = text.contains("duitnow") || text.contains("duit now")
        let fast = lines.contains { $0.lowercased() == "fast" } || text.contains("fast transfer")
        let singapore = fast || Parser.containsAny(["paynow", "pay now qr", "sgqr", "sg qr"], in: text)
        let transfer = layout != nil || fast || Parser.containsAny(transferMarkers, in: text)
            || lines.contains { ["transfer", "pindahan", "pemindahan", "转账", "轉帳"].contains($0.lowercased()) }
        // A generic payment with no network name is also common on a shop
        // receipt. Only the dedicated share action opts in to this format.
        let labelledPayment = fromPaymentShare && !fields(lines, labels: merchantLabels).isEmpty
            && Parser.containsAny(["payment successful", "payment completed", "pembayaran berjaya",
                                   "付款成功", "支付成功", "payment status"], in: text)
        guard duitNow || singapore || transfer || labelledPayment else { return nil }
        // A payment method footer alone does not turn a normal till receipt into a bank transfer.
        if !transfer, !lines.contains(where: isSuccess), !Parser.containsAny(stopMarkers, in: text),
           Parser.containsAny(["tax invoice", "sales receipt", "subtotal", "sub total"], in: text) {
            return nil
        }
        let currency = Parser.currencyEvidence(in: lines)
        let confidence = [input.ocrConfidence, input.lineConfidences?.min()].compactMap { $0 }.min()
        let unfinished = ["confirm", "review transfer", "review and confirm",
                          "transfer now", "slide to pay", "pay now", "enter sms otp", "enter your pin"]
        let completedPayment = lines.contains { isSuccess($0) || layout?.isCompletion($0) == true }
        guard !requiresReview, !Parser.containsAny(stopMarkers, in: text),
              !lines.contains(where: { unfinished.contains($0.lowercased()) }),
              completedPayment, (confidence ?? 1) >= 0.5 else {
            return unavailable(.unconfirmed, currency: currency)
        }
        guard let code = currency.identifiedCurrency, ["SGD", "MYR"].contains(code.value),
              (!duitNow || code.value == "MYR"), (!singapore || code.value == "SGD"),
              !currency.hasAmbiguousSymbol, layout == nil || layout?.code == code.value,
              let amount = amountCandidate(lines, currency: code, confidence: confidence, layout: layout) else {
            return unavailable(.unclearAmount, currency: currency)
        }
        let merchantRail = (duitNow && text.contains("qr")) || singapore || (!duitNow && labelledPayment)
        let transferLanguage = Parser.containsAny(["transfer", "pindahan", "pemindahan", "转账", "轉帳"], in: text)
        let merchant = merchantRail && !transfer && !transferLanguage
            ? merchantCandidate(lines, confidence: confidence) : nil
        let dates = Parser.rankedDates(in: lines, now: now, calendar: calendar, prefersDayFirst: prefersDayFirst)
            .filter { $0.evidence.contains(.transactionDateLabel) }
        let dateChoices = Parser.dateDetails(dates, input: input)
        let date = dateChoices.count == 1 ? dateChoices.first : nil
        // Never give an expense draft to a consumer without a review UI for
        // person-to-person payments or movement between the user's accounts.
        let draft = merchant == nil ? TransactionDraft(source: .receipt) : TransactionDraft(
            amount: amount.value, occurredAt: date?.value, payee: merchant?.value, source: .receipt
        )
        return ReceiptParseResult(
            draft: draft, amountCandidates: [amount.value], merchantCandidates: [merchant?.value].compactMap { $0 },
            dateCandidates: [date?.value].compactMap { $0 }, categoryHint: nil, noteCandidate: nil,
            ocrConfidence: confidence, overallConfidence: amount.confidence,
            amountCandidateDetails: [amount], merchantCandidateDetails: [merchant].compactMap { $0 },
            dateCandidateDetails: [date].compactMap { $0 }, currencyEvidence: currency,
            requiresExplicitReview: merchant == nil, bankReview: merchant == nil ? .checkTransfer : .merchantPayment
        )
    }

    private static func unavailable(
        _ reason: BankReceiptReview, currency: ReceiptCurrencyEvidence
    ) -> ReceiptParseResult {
        ReceiptParseResult(
            draft: TransactionDraft(source: .receipt), amountCandidates: [], merchantCandidates: [],
            dateCandidates: [], categoryHint: nil, noteCandidate: nil,
            currencyEvidence: currency, requiresExplicitReview: true, bankReview: reason
        )
    }

    private static func isSuccess(_ line: String) -> Bool {
        let status = line.lowercased()
            .replacingOccurrences(of: #"^(?:(?:transaction |payment )?status|交易状态|交易狀態)\s*[:：]?\s*"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:duit\s?now|pay\s?now|sg\s?qr|fast)(?: qr)?\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!！✓✔ "))
        return completed.contains(status)
    }

    /// These public mobile banking layouts carry an explicit currency but
    /// differ in where the bank prints it. Never use names, logos, account
    /// numbers or the phone's region to infer an amount or currency.
    private enum ShareLayout {
        case payNow, mobileTransfer, duitNowSummary, qrPayment, scanAndPay

        var code: String {
            switch self {
            case .payNow, .mobileTransfer: "SGD"
            case .duitNowSummary, .qrPayment, .scanAndPay: "MYR"
            }
        }

        static func match(_ lines: [String], text: String) -> Self? {
            let rows = Set(lines.map { $0.lowercased() })
            if text.contains("paynow"),
               rows.contains("you have sent money to") || rows.contains("transferred") { return .payNow }
            // Vision can change a separator to an en dash or remove
            // surrounding spaces. Require independent transfer context.
            let mobile = rows.contains {
                $0.range(of: #"^transfer(?:\s*[-‐‑–—−]\s*|\s+)mobile$"#, options: .regularExpression) != nil
            }
            let transferDetails = text.contains("reference no") || text.contains("reference number")
                || (rows.contains("comments") && rows.contains("back to home"))
                || rows.contains("uniplus account")
            if mobile, transferDetails,
               !rows.isDisjoint(with: ["to", "from", "new transfer", "back to home"]) { return .mobileTransfer }
            if text.contains("duitnow to account"), rows.contains("transaction summary") { return .duitNowSummary }
            if rows.contains("payment completed"), text.contains("recipient reference"),
               text.contains("qr payment"), text.contains("make another transfer") { return .qrPayment }
            if rows.contains("payment successful"), rows.contains("share receipt"),
               let index = lines.firstIndex(where: { $0.lowercased() == "payment successful" }),
               index + 1 < lines.count, lines[index + 1].range(of: #"(?i)^(?:RM|MYR)\s*\d"#,
                                                            options: .regularExpression) != nil {
                return .scanAndPay
            }
            return nil
        }

        func isCompletion(_ line: String) -> Bool {
            switch self {
            case .payNow: ["you have sent money to", "transferred"].contains(line.lowercased())
            case .mobileTransfer: line.lowercased() == "@ successful"
            default: false
            }
        }

        func normalize(_ lines: [String]) -> [String] {
            guard self == .payNow else { return lines }
            // OCBC prints the code in the label and the value on the next
            // line. Preserve a conflicting marker for the currency gate.
            var output: [String] = []
            var index = 0
            while index < lines.count {
                let row = lines[index]
                if row.lowercased() == "amount (sgd)", index + 1 < lines.count {
                    index += 1
                    output.append("Amount: SGD " + lines[index])
                } else {
                    output.append(row.replacingOccurrences(
                        of: #"(?i)^amount \(sgd\)\s+"#, with: "Amount: SGD ", options: .regularExpression
                    ))
                }
                index += 1
            }
            return output
        }

        func summaryAmount(_ lines: [String]) -> String? {
            // Only a single, standalone figure directly under the status
            // or summary is eligible. Never hunt through balances or fees.
            let anchors: [String]
            switch self {
            case .mobileTransfer: anchors = ["successful", "@ successful", "✓ successful", "✔ successful"]
            case .scanAndPay: anchors = ["payment successful"]
            case .duitNowSummary: anchors = ["transaction summary"]
            default: return nil
            }
            let indexes = lines.indices.filter { anchors.contains(lines[$0].lowercased()) }
            guard indexes.count == 1, let i = indexes.first, i + 1 < lines.count,
                  lines.filter({ $0.range(of: #"[0-9][.,][0-9]{2}\b"#, options: .regularExpression) != nil }).count == 1
            else { return nil }
            return lines[i + 1]
        }
    }

    /// Accept only a whole labelled row or its immediate continuation. An
    /// unlabelled large figure could just as easily be the account balance.
    private static func fields(_ lines: [String], labels: [String]) -> [String] {
        var values: [String] = []
        for (index, line) in lines.enumerated() {
            let lower = line.lowercased()
            guard let label = labels.first(where: { lower.hasPrefix($0) }) else { continue }
            let suffix = line.dropFirst(label.count)
            let adjacentCurrency = label.last?.isASCII == false
                && ["RM", "MYR", "SGD", "S$"].contains { suffix.uppercased().hasPrefix($0) }
            guard suffix.isEmpty || adjacentCurrency || suffix.first.map({ " :：".contains($0) }) == true else { continue }
            let value = suffix.trimmingCharacters(in: CharacterSet(charactersIn: ":： "))
            if value.isEmpty, lines.indices.contains(index + 1) {
                values.append(lines[index + 1])
            } else {
                values.append(value)
            }
        }
        return values
    }

    /// A second unlabelled amount, debit total or original amount could
    /// represent a different transaction. A clearly labelled balance or fee
    /// may coexist with a labelled payment, but can never supply its value.
    private static func hasCompetingFigures(_ lines: [String]) -> Bool {
        let auxiliary = #"(?i)^(?:(?:available |current |remaining |account )?balance|(?:service |transaction |transfer )?fee|baki(?: tersedia)?|caj(?: perkhidmatan)?|(?:可用|账户|賬戶)?(?:余额|餘額)|手续费|手續費)"#
        let figure = #"(?<![\d.])(?:\d{1,3}(?:,\d{3})+|\d+)[.,]\d{2}(?![\d.])"#
        let standalone = #"(?i)^(?:(?:RM|MYR|SGD|S\$)\s*)?[\d.,]+(?:\s*(?:RM|MYR|SGD|S\$))?$"#
        var figures = 0
        var awaitingAuxiliary = false
        for line in lines {
            let isContinuation = awaitingAuxiliary && line.range(of: standalone, options: .regularExpression) != nil
            awaitingAuxiliary = false
            if isContinuation { continue }
            if let label = line.range(of: auxiliary, options: .regularExpression) {
                let value = line[label.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " :："))
                if value.isEmpty {
                    awaitingAuxiliary = true
                    continue
                }
                if value.range(of: standalone, options: .regularExpression) != nil { continue }
            }
            if line.range(of: figure, options: .regularExpression) != nil {
                figures += 1
                if figures > 1 { return true }
            }
        }
        return false
    }

    private static func amountCandidate(
        _ lines: [String], currency: CurrencyCode, confidence: Float?, layout: ShareLayout?
    ) -> ReceiptCandidate<Decimal>? {
        var values = fields(lines, labels: amountLabels)
        let headlineOnly = layout == .mobileTransfer || layout == .scanAndPay || layout == .duitNowSummary
        if !headlineOnly, hasCompetingFigures(lines) { return nil }
        if let layout, headlineOnly {
            guard values.isEmpty, let headline = layout.summaryAmount(lines) else { return nil }
            values = [headline]
        }
        let number = #"(?:[0-9]{1,3}(?:,[0-9]{3}){1,3}|[0-9]{1,12})\.[0-9]{2}"#
        let marker = #"(?:RM|MYR|SGD|S\$)"#
        let pattern = #"(?i)^(?:\#(marker)\s*\#(number)|\#(number)\s*\#(marker))$"#
        guard values.count == 1, let value = values.first,
              value.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let tokens = Parser.moneyTokens(in: value, locale: Locale(identifier: "en_MY"), currency: currency)
        guard tokens.count == 1, let token = tokens.first, token.value > 0, !token.requiresReview else { return nil }
        return Parser.candidate(
            value: token.value, score: 175, parserConfidence: .high,
            evidence: headlineOnly ? [.currencyMarker, .fractionalAmount]
                : [.payableAmountLabel, .currencyMarker, .fractionalAmount], ocrConfidence: confidence
        )
    }

    private static func merchantCandidate(_ lines: [String], confidence: Float?) -> ReceiptCandidate<String>? {
        let values = fields(lines, labels: merchantLabels)
        guard values.count == 1, let name = values.first, (2...64).contains(name.count),
              name.filter(\.isLetter).count >= 2,
              name.range(of: #"(?:[0-9][\s-]*){3}|[@*:：/]|(?i:\b(?:account|reference|otp|tac|balance|phone|status|id|duitnow|paynow|uen)\b)"#,
                         options: .regularExpression) == nil,
              !isSuccess(name), !Parser.containsAny(amountLabels, in: name.lowercased()) else { return nil }
        return Parser.candidate(
            value: name, score: 110, parserConfidence: .high,
            evidence: [.explicitMerchantLabel], ocrConfidence: confidence
        )
    }
}

extension ReceiptTextParser {
    /// A share must be recognized as a payment. Never fall back to a shop
    /// receipt's general ranking of totals, prices, balances or references.
    public static func analyzeSharedPayment(
        fromLines lines: [String], now: Date, calendar: Calendar,
        ocrConfidence: Float?, ocrLineConfidences: [Float]?
    ) -> ReceiptParseResult? {
        let input = cleanedInput(
            lines: lines, ocrConfidence: ocrConfidence, lineConfidences: ocrLineConfidences
        )
        return BankReceipt.read(
            input, now: now, calendar: calendar, prefersDayFirst: true,
            requiresReview: false, fromPaymentShare: true
        )
    }
}
