//
//  BithumbTickerDTO.swift
//  Mobit
//
//  Created by 조성재 on 7/9/26.
//

import Foundation

// MARK: - Bithumb REST DTO
// 현재 Bithumb v1 REST 응답은 Upbit 스키마와 사실상 동일하지만,
// 추후 스펙 분기에 대비해 Upbit DTO와 분리된 전용 타입으로 디코딩한다.
// 필드가 달라지면 이 파일의 DTO만 수정하면 되고 Upbit 경로에는 영향이 없다.

typealias BithumbTickerListDTO = [BithumbTickerDTO]

struct BithumbTickerDTO: Decodable {
  let market: String
  let tradeDate: String?
  let tradeTime: String?
  let tradeDateKst: String?
  let tradeTimeKst: String?
  let tradeTimestamp: Int64?
  let openingPrice: Double?
  let highPrice: Double?
  let lowPrice: Double?
  let tradePrice: Double?
  let prevClosingPrice: Double?
  let change: String?
  let changePrice: Double?
  let changeRate: Double?
  let signedChangePrice: Double?
  let signedChangeRate: Double?
  let tradeVolume: Double?
  let accTradePrice: Double?
  let accTradePrice24h: Double?
  let accTradeVolume: Double?
  let accTradeVolume24h: Double?
  let highest52WeekPrice: Double?
  let highest52WeekDate: String?
  let lowest52WeekPrice: Double?
  let lowest52WeekDate: String?
  let timestamp: Int64?

  enum CodingKeys: String, CodingKey {
    case market
    case tradeDate = "trade_date"
    case tradeTime = "trade_time"
    case tradeDateKst = "trade_date_kst"
    case tradeTimeKst = "trade_time_kst"
    case tradeTimestamp = "trade_timestamp"
    case openingPrice = "opening_price"
    case highPrice = "high_price"
    case lowPrice = "low_price"
    case tradePrice = "trade_price"
    case prevClosingPrice = "prev_closing_price"
    case change
    case changePrice = "change_price"
    case changeRate = "change_rate"
    case signedChangePrice = "signed_change_price"
    case signedChangeRate = "signed_change_rate"
    case tradeVolume = "trade_volume"
    case accTradePrice = "acc_trade_price"
    case accTradePrice24h = "acc_trade_price_24h"
    case accTradeVolume = "acc_trade_volume"
    case accTradeVolume24h = "acc_trade_volume_24h"
    case highest52WeekPrice = "highest_52_week_price"
    case highest52WeekDate = "highest_52_week_date"
    case lowest52WeekPrice = "lowest_52_week_price"
    case lowest52WeekDate = "lowest_52_week_date"
    case timestamp
  }
}

extension BithumbTickerDTO {
  static func verifiedTradeTimestamp(_ timestamp: Int64, tradeDate: String?, tradeTime: String?) -> Int64? {
    guard let tradeDate, tradeDate.utf8.count == 8, let tradeTime, tradeTime.utf8.count == 6 else { return nil }
    // UTC 체결 일시와 정확히 9시간 차이 나는 초만 보정하고 밀리초는 보존한다.
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    formatter.isLenient = false
    // API 일시가 올바른 날짜인지 변환 전후 문자열로 검증한다.
    let utcText = tradeDate + tradeTime
    guard let date = formatter.date(from: utcText), formatter.string(from: date) == utcText,
          date.timeIntervalSince1970 > 0 else { return nil }
    // 날짜 필드는 초 단위여서 원본의 밀리초 부분은 그대로 둔다.
    let utcSeconds = Int64(date.timeIntervalSince1970)
    if timestamp / 1000 == utcSeconds { return timestamp }
    // UTC 문자열과 정확히 일치하는 KST 차이만 보정한다.
    let offsetInSeconds: Int64 = 9 * 60 * 60
    guard timestamp / 1000 == utcSeconds + offsetInSeconds else { return nil }
    return timestamp - offsetInSeconds * 1000
  }

  func toDomain() -> CryptoTicker {
    .init(
      market: market,
      tradeDate: tradeDate ?? "",
      tradeTime: tradeTime ?? "",
      tradeDateKst: tradeDateKst ?? "",
      tradeTimeKst: tradeTimeKst ?? "",
      tradeTimestamp: tradeTimestamp ?? 0,
      openingPrice: openingPrice,
      highPrice: highPrice,
      lowPrice: lowPrice,
      tradePrice: tradePrice,
      prevClosingPrice: prevClosingPrice,
      change: change ?? "EVEN",
      changePrice: changePrice,
      changeRate: changeRate,
      signedChangePrice: signedChangePrice,
      signedChangeRate: signedChangeRate,
      tradeVolume: tradeVolume,
      accTradePrice: accTradePrice,
      accTradePrice24h: accTradePrice24h,
      accTradeVolume: accTradeVolume,
      accTradeVolume24h: accTradeVolume24h,
      highest52WeekPrice: highest52WeekPrice,
      highest52WeekDate: highest52WeekDate ?? "",
      lowest52WeekPrice: lowest52WeekPrice,
      lowest52WeekDate: lowest52WeekDate ?? "",
      timestamp: timestamp ?? 0
    )
  }
}

extension Array where Element == BithumbTickerDTO {
  func toDomain() -> [CryptoTicker] {
    map { $0.toDomain() }
  }
}

