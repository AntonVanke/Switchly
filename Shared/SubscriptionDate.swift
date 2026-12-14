import Foundation

/// Subscriptions are billed in calendar days. Retain the day the person entered
/// even if the Mac's time zone changes between editing and display.
struct SubscriptionDateRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case expiration, renewal }
    enum Source: String, Codable, Sendable { case manual, billing }
    let kind: Kind
    let source: Source
    private let year: Int
    private let month: Int
    private let day: Int

    private enum CodingKeys: String, CodingKey { case kind, source, year, month, day }

    init(date: Date, kind: Kind, source: Source = .manual) {
        let calendar = Calendar(identifier: .gregorian)
        year = calendar.component(.year, from: date)
        month = calendar.component(.month, from: date)
        day = calendar.component(.day, from: date)
        self.kind = kind
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        kind = try data.decode(Kind.self, forKey: .kind)
        source = try data.decode(Source.self, forKey: .source)
        year = try data.decode(Int.self, forKey: .year)
        month = try data.decode(Int.self, forKey: .month)
        day = try data.decode(Int.self, forKey: .day)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard (1...9999).contains(year), components.isValidDate(in: calendar) else {
            throw DecodingError.dataCorruptedError(forKey: .day, in: data, debugDescription: "Invalid subscription date")
        }
    }

    var date: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }
}

struct BillingPeriod: Codable, Equatable, Sendable {
    let plan: String
    let day: SubscriptionDateRecord
}

enum BillingStatus: String, Codable, Sendable {
    case pending, checking, login, offline, restricted, mismatch, unconfirmed

    var message: String {
        switch self {
        case .pending: "待核对账单"
        case .checking: "正在核对账单"
        case .login: "需登录网页版"
        case .offline: "账单连接失败"
        case .restricted: "账单访问受限"
        case .mismatch: "网页账号不符"
        case .unconfirmed: "未获取到日期"
        }
    }
}
