import Foundation

/// One explicitly selected account and one currency per preview. The caller
/// owns review. No record, source file, reference or balance is persisted here.
public struct BankStatement: Sendable {
    public struct Row: Sendable, Identifiable {
        public let id: Int
        public let date: Date
        public let dayKey: Int
        public let detail: String
        public let amount: Decimal

        /// The date printed on a statement is a civil day, not an instant.
        /// Preserve it when the phone's time zone differs from the book's.
        public func captureDate(in calendar: Calendar) -> Date? {
            let parts = DateComponents(year: dayKey / 10000, month: dayKey / 100 % 100,
                                       day: dayKey % 100, hour: 12)
            guard let local = calendar.date(from: parts),
                  FinancialPeriodBoundary.dayKey(for: local, calendar: calendar) == dayKey else { return nil }
            return local
        }
    }

    public enum Issue: Error { case format, currency, limit }
    public let rows: [Row]
    public let skipped: Int
    public let currency: CurrencyCode
    public let interval: DateInterval

    public init(text: String, isPDF: Bool, currency: CurrencyCode, calendar: Calendar) throws {
        guard ["SGD", "MYR"].contains(currency.value) else { throw Issue.currency }
        guard text.utf8.count <= 2_000_000 else { throw Issue.limit }
        let source = try isPDF ? Self.pdfRows(text) : TransactionCSVImporter.tableRows(text)
        try self.init(source: source, currency: currency, calendar: calendar)
    }

    public enum Field: String, CaseIterable, Sendable {
        case date, description, amount, debit, credit, currency, direction
    }

    /// Keep a bounded, in-memory table only while the user identifies a
    /// non-standard export. Only the column titles are exposed to the picker.
    public struct CSV: Sendable {
        private let rows: [[String]]
        public let headers: [String]

        public init(_ text: String) throws {
            guard text.utf8.count <= 2_000_000 else { throw Issue.limit }
            rows = try TransactionCSVImporter.tableRows(text)
            guard rows.count <= 5_001 else { throw Issue.limit }
            guard let first = rows.first, rows.count >= 2 else { throw Issue.format }
            headers = first
        }

        public func statement(
            mapping: [Field: Int], currency: CurrencyCode, calendar: Calendar
        ) throws -> BankStatement {
            guard Set(mapping.values).count == mapping.count, mapping.values.allSatisfy(headers.indices.contains)
            else { throw Issue.format }
            var labels = headers.indices.map { "unused\($0)" }
            for (field, index) in mapping { labels[index] = field.rawValue }
            // Never discard an explicit currency column or reinterpret a labelled balance.
            for (index, header) in headers.enumerated() {
                let key = header.lowercased().filter(\.isLetter)
                if BankColumns.currencyKeys.contains(key), mapping[.currency] != index { throw Issue.currency }
                if BankColumns.directionKeys.contains(key), mapping[.direction] != index { throw Issue.format }
                if [mapping[.debit], mapping[.credit], mapping[.amount]].contains(index) {
                    let forbidden = #"(?i)balance|baki|余额|結餘|结余|reference|account|card number|电话|账号|编号"#
                    guard header.range(of: forbidden, options: .regularExpression) == nil else { throw Issue.format }
                    let pattern = #"(?i)(?<![A-Z])(?:[A-Z]{3}|RM|S\$)(?![A-Z])"#
                    let regex = try NSRegularExpression(pattern: pattern)
                    let ns = header as NSString
                    for match in regex.matches(in: header, range: NSRange(location: 0, length: ns.length)) {
                        let token = ns.substring(with: match.range).uppercased()
                        let code = token == "RM" ? "MYR" : token == "S$" ? "SGD" : token
                        if Locale.commonISOCurrencyCodes.contains(code), code != currency.value { throw Issue.currency }
                    }
                }
            }
            var copy = rows
            copy[0] = labels
            return try BankStatement(source: copy, currency: currency, calendar: calendar)
        }
    }

    private init(source: [[String]], currency: CurrencyCode, calendar: Calendar) throws {
        guard ["SGD", "MYR"].contains(currency.value) else { throw Issue.currency }
        guard source.count <= 5_001 else { throw Issue.limit }
        guard let header = source.first else { throw Issue.format }
        let columns = try BankColumns(header, currency: currency)
        var movements: [Row] = []
        for (index, fields) in source.dropFirst().enumerated() {
            guard fields.count == header.count,
                  let date = Self.date(fields[columns.date], calendar: calendar),
                  let amount = try columns.amount(in: fields, currency: currency),
                  amount != 0 else { continue }
            let name = fields[columns.detail].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 180, !name.contains(where: \.isNewline) else { continue }
            movements.append(Row(id: index, date: date, dayKey: FinancialPeriodBoundary.dayKey(
                for: date, calendar: calendar
            ), detail: name, amount: amount))
        }
        guard let first = movements.map(\.date).min(), let last = movements.map(\.date).max(),
              let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last))
        else { throw Issue.format }
        let start = calendar.startOfDay(for: first)
        guard let span = FinancialPeriodBoundary.civilDayDistance(from: start, to: end, calendar: calendar),
              (1...366).contains(span) else { throw Issue.limit }
        self.currency = currency
        interval = DateInterval(start: start, end: end)
        rows = movements
        skipped = source.count - 1 - movements.count
    }

    private static func date(_ raw: String, calendar: Calendar) -> Date? {
        let parts = raw.trimmingCharacters(in: .whitespaces).lowercased()
            .components(separatedBy: CharacterSet(charactersIn: "./- "))
        guard parts.count == 3, !parts.contains("") else { return nil }
        let iso = parts[0].count == 4
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard parts[iso ? 0 : 2].count == 4, parts[iso ? 2 : 0].count <= 2,
              let y = Int(parts[iso ? 0 : 2]), (1900...2200).contains(y),
              let d = Int(parts[iso ? 2 : 0]), (1...31).contains(d),
              let m = Int(parts[1]) ?? months.firstIndex(of: parts[1]).map({ $0 + 1 }), (1...12).contains(m),
              let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
              FinancialPeriodBoundary.dayKey(for: date, calendar: calendar) == y * 10000 + m * 100 + d
        else { return nil }
        return date
    }

    // Without column geometry a PDF balance looks just like a transaction.
    // Only a single signed movement at the end of a dated line is eligible.
    private static func pdfRows(_ text: String) throws -> [[String]] {
        let pattern = #"^(\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/. ](?:\d{1,2}|[A-Za-z]{3})[-/. ]\d{4})\s+(.+?)\s+((?:(?:MYR|SGD|RM|S\$)\s*)?(?:[+-][\d,]+\.\d{2}|[\d,]+\.\d{2}\s*(?:DR|CR)))$"#
        let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        var result = [["date", "description", "amount"]]
        for part in text.split(whereSeparator: \.isNewline) {
            guard result.count <= 5_000, part.utf8.count <= 4_096 else { throw Issue.limit }
            let line = part.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                result.append([])
                continue
            }
            let fields = (1...3).map { ns.substring(with: match.range(at: $0)) }
            let ambiguous = #"(?i)[0-9][.,][0-9]{2}\b|\b(?:balance|brought forward|carried forward|baki|total|MYR|SGD|RM|USD|EUR|AUD|GBP)\b|[$€£¥]|余额"#
            result.append(fields[1].range(of: ambiguous, options: .regularExpression) == nil ? fields : [])
        }
        return result
    }
}

private struct BankColumns {
    let date: Int
    let detail: Int
    let signed: Int?
    let debit: Int?
    let credit: Int?
    let code: Int?
    let direction: Int?

    static let currencyKeys = ["currency", "currencycode", "ccy", "matauang", "matawang", "币种", "货币"]
    static let directionKeys = ["drcr", "crdr", "debitcredit", "creditdebit", "direction", "收支", "借贷标志"]

    init(_ header: [String], currency: CurrencyCode) throws {
        let keys = header.map { $0.lowercased().filter { $0.isLetter || $0 == "$" } }
        func column(_ names: [String]) throws -> Int? {
            let indices = keys.indices.filter { names.contains(keys[$0]) }
            guard indices.count < 2 else { throw BankStatement.Issue.format }
            return indices.first
        }
        func monetary(_ names: [String]) throws -> Int? {
            let codes = ["myr", "rm", "sgd", "s$"]
            let index = try column(names.flatMap { name in [name] + codes.map { name + $0 } })
            if let index, !names.contains(keys[index]) {
                let myr = keys[index].hasSuffix("myr") || keys[index].hasSuffix("rm")
                guard myr == (currency.value == "MYR") else { throw BankStatement.Issue.currency }
            }
            return index
        }
        guard let date = try column(["transactiondate", "txndate", "date", "tarikh", "tarikhtransaksi", "交易日期", "日期"])
                ?? column(["postingdate", "posteddate", "valuedate", "入账日期"]),
              let detail = try column(["description", "transactiondescription", "details", "transactiondetails",
                                        "narrative", "particulars", "payee", "keterangan", "butiran", "摘要", "说明", "交易详情"])
        else { throw BankStatement.Issue.format }
        self.date = date
        self.detail = detail
        signed = try monetary(["amount", "transactionamount", "jumlah", "amaun", "金额", "交易金额"])
        debit = try monetary(["debit", "debitamount", "withdrawal", "withdrawals", "dr", "pengeluaran", "支出", "借方"])
        credit = try monetary(["credit", "creditamount", "deposit", "deposits", "cr", "kredit", "存入", "收入", "贷方"])
        code = try column(Self.currencyKeys)
        direction = try column(Self.directionKeys)
        if signed != nil, direction == nil,
           !Set(["type", "transactiontype", "txntype", "类型", "交易类型"]).isDisjoint(with: keys) {
            // An unsigned amount may be a debit. Require the user to map type explicitly.
            throw BankStatement.Issue.format
        }
        guard signed == nil ? (debit != nil && credit != nil && direction == nil) : (debit == nil && credit == nil)
        else { throw BankStatement.Issue.format }
    }

    func amount(in row: [String], currency: CurrencyCode) throws -> Decimal? {
        func field(_ index: Int) -> String { row[index].trimmingCharacters(in: .whitespaces).uppercased() }
        if let code, field(code) != currency.value { throw BankStatement.Issue.currency }
        if let signed {
            let flag = direction.map(field)
            let sign: Int?
            switch flag {
            case nil: sign = nil
            case "DR", "D", "DEBIT", "EXPENSE", "WITHDRAWAL", "OUT", "支出", "借": sign = -1
            case "CR", "C", "CREDIT", "INCOME", "DEPOSIT", "IN", "KREDIT", "收入", "贷": sign = 1
            default: return nil
            }
            return try Self.number(field(signed), sign: sign, currency: currency)
        }
        guard let debit, let credit else { return nil }
        func side(_ index: Int, sign: Int) throws -> Decimal? {
            let value = field(index)
            return ["", "-"].contains(value) ? 0 : try Self.number(value, sign: sign, currency: currency)
        }
        guard let out = try side(debit, sign: -1), let incoming = try side(credit, sign: 1),
              (out == 0) != (incoming == 0) else { return nil }
        return out == 0 ? incoming : out
    }

    private static func number(_ value: String, sign: Int?, currency: CurrencyCode) throws -> Decimal? {
        var text = value
        if let marker = ["MYR", "RM", "SGD", "S$"].first(where: { text.hasPrefix($0) }) {
            let expected = ["MYR", "RM"].contains(marker) ? "MYR" : "SGD"
            guard currency.value == expected else { throw BankStatement.Issue.currency }
            text = text.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        }
        var explicit: Int?
        if text.hasSuffix("DR") || text.hasSuffix("CR") {
            explicit = text.hasSuffix("DR") ? -1 : 1
            text = text.dropLast(2).trimmingCharacters(in: .whitespaces)
        } else if text.hasPrefix("(") && text.hasSuffix(")") {
            explicit = -1
            text = String(text.dropFirst().dropLast())
        } else if text.hasPrefix("+") || text.hasPrefix("-") {
            explicit = text.removeFirst() == "-" ? -1 : 1
        }
        guard sign == nil || explicit == nil || sign == explicit,
              text.range(of: #"^(?:[0-9]{1,12}|[0-9]{1,3}(?:,[0-9]{3}){1,3})(?:\.[0-9]{1,2})?$"#,
                         options: .regularExpression) != nil,
              let magnitude = Decimal(string: text.replacingOccurrences(of: ",", with: ""),
                                      locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return (sign ?? explicit ?? 1) == -1 ? -magnitude : magnitude
    }
}
