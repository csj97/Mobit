import Foundation

/// 저장된 차트 주기와 거래소 요청이 같은 값을 사용한다.
enum TradeChartInterval: String, Codable, CaseIterable {
  case minute15 = "15"
  case hour1 = "60"
  case hour4 = "240"
  case day1 = "1D"
  case week1 = "1W"
  case month1 = "1M"
}

enum CalendarCandlePeriod: String {
  case day = "days"
  case week = "weeks"
  case month = "months"
}

struct TradeChartCandle: Encodable {
  // 같은 봉을 식별하는 UTC 시작 시각(ms)이다.
  let timestamp: Int64
  // 봉 안의 첫 체결가다.
  let open: Double
  // 봉 안의 최고 체결가다.
  let high: Double
  // 봉 안의 최저 체결가다.
  let low: Double
  // 마지막 체결가로 현재 봉을 갱신한다.
  let close: Double
  // 해당 봉에서 체결된 수량만 차트에 표시한다.
  let volume: Double
}
