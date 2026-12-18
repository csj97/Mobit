//
//  CryptoDetailRepository.swift
//  Mobit
//
//  Created by 조성재 on 8/19/24.
//

import Foundation
import Moya
import RxMoya
import RxSwift

protocol CryptoDetailRepositoryProtocol {
  // 종목의 시세·시가총액 정보를 조회한다.
  func fetchCryptoInformation(market: String) -> Observable<CryptoQuoteResponse>
}

class CryptoDetailRepository: CryptoDetailRepositoryProtocol {
  let provider: MoyaProvider<MultiTarget>
  private var disposeBag = DisposeBag()
  private let exchangeProvider: ExchangeMarketDataProviding

  init(
    exchangeProvider: ExchangeMarketDataProviding = ExchangeAdapterRegistry.default,
    provider: MoyaProvider<MultiTarget> = MoyaProvider<MultiTarget>()
  ) {
    self.exchangeProvider = exchangeProvider
    self.provider = provider
  }
  
  // 종목의 시세·시가총액 정보를 조회한다.
  func fetchCryptoInformation(market: String) -> Observable<CryptoQuoteResponse> {
	return Observable.create { observer in
	  let disposable = self.provider.rx.request(
        self.exchangeProvider.makeCryptoInformationTarget(
          market: market,
          currency: "KRW"
        )
      )
		.subscribe { event in
		  switch event {
		  case .success(let response):
			do {
			  try NetworkResponseValidator.validate(response: response)
			  guard let quote = try? self.exchangeProvider.decodeCryptoInformation(
                from: response.data,
                symbol: market
              ) else {
				observer.onError(ErrorType.decodingFailed)
				return
			  }
			  observer.onNext(quote)
			  observer.onCompleted()
			} catch let error as ErrorType {
			  observer.onError(error)
			} catch {
			  observer.onError(ErrorType.decodingFailed)
			}
		  case .failure(let error):
			Log.error(error.localizedDescription)
			observer.onError(NetworkResponseValidator.mapRequestError(error))
		  }
		}
	  return Disposables.create {
		disposable.disposed(by: self.disposeBag)
	  }
	}
  }
  
  /// 종목·봉 간격·종료 시각·개수를 지정해 거래소의 분봉 데이터를 조회한다.
  func fetchCandleListMinutes(market: String, unit: Int32, to: String?, count: Int?) -> Observable<[MinuteResponseModel]> {
	return Observable.create { observer in
	  let disposable = self.provider.rx.request(
        self.exchangeProvider.makeCandleMinutesTarget(
          market: market,
          unit: unit,
          to: to,
          count: count
        )
      ).subscribe { event in
		switch event {
		case .success(let response):
		  do {
			try NetworkResponseValidator.validate(response: response)
			let candles = try self.exchangeProvider.decodeMinuteCandles(from: response.data)
			observer.onNext(candles)
			observer.onCompleted()
		  } catch let error as ErrorType {
			let body = NetworkResponseValidator.bodyPreview(from: response.data)
			Log.error("분봉 조회 실패 status=\(response.statusCode) market=\(market) unit=\(unit) to=\(to ?? "nil") url=\(response.request?.url?.absoluteString ?? "") body=\(body)")
			observer.onError(error)
		  } catch {
			let body = NetworkResponseValidator.bodyPreview(from: response.data)
			Log.error("분봉 디코딩 실패 market=\(market) unit=\(unit) to=\(to ?? "nil") url=\(response.request?.url?.absoluteString ?? "") error=\(error) body=\(body)")
			observer.onError(ErrorType.decodingFailed)
		  }
		case .failure(let error):
		  Log.error("분봉 요청 전송 실패 market=\(market) unit=\(unit) to=\(to ?? "nil") error=\(error.localizedDescription)")
		  observer.onError(NetworkResponseValidator.mapRequestError(error))
		}
	  }
	  return Disposables.create {
		disposable.disposed(by: self.disposeBag)
	  }
	}
  }
  
  // 지정한 종목의 일봉 데이터를 조회한다.
  func fetchCandleListDays(
  market: String,
  to: String?,
  count: Int?,
  convertingPriceUnit: String?
  ) -> Observable<[DayResponseModel]> {
	return Observable.create { observer in
	  let disposable = self.provider.rx.request(
        self.exchangeProvider.makeCalendarCandlesTarget(
          market: market,
          period: .day,
          to: to,
          count: count,
          convertingPriceUnit: convertingPriceUnit
        )
      ).subscribe { event in
		switch event {
		case .success(let response):
		  do {
			try NetworkResponseValidator.validate(response: response)
			guard let candles = try? self.exchangeProvider.decodeDayCandles(
              from: response.data
            ) else {
			  observer.onError(ErrorType.decodingFailed)
			  return
			}
			observer.onNext(candles)
			observer.onCompleted()
		  } catch let error as ErrorType {
			observer.onError(error)
		  } catch {
			observer.onError(ErrorType.decodingFailed)
		  }
		case .failure(let error):
		  Log.error(error.localizedDescription)
		  observer.onError(NetworkResponseValidator.mapRequestError(error))
		}
	  }
	  return Disposables.create {
		disposable.disposed(by: self.disposeBag)
	  }
	}
  }
}

extension CryptoDetailRepository {
  func fetchChartCandles(
    market: String,
    interval: TradeChartInterval,
    before: Date?,
    count: Int
  ) -> Single<[TradeChartCandle]> {
    // 커서는 동일한 순간을 가리키며 빗썸 어댑터가 KST 요청으로 변환한다.
    let to = before.map { ISO8601DateFormatter().string(from: $0) }
    // 거래소별 기존 마켓 경로와 파라미터 변환을 재사용한다.
    let target: MultiTarget
    switch interval {
    case .minute1, .minute3, .minute5, .minute10, .minute15, .minute30, .hour1, .hour4:
      guard let minutes = Int32(interval.rawValue) else { return .error(ErrorType.decodingFailed) }
      target = exchangeProvider.makeCandleMinutesTarget(market: market, unit: minutes, to: to, count: count)
    case .day1, .week1, .month1:
      // 거래소가 확정한 주·월 경계를 그대로 표시한다.
      let period: CalendarCandlePeriod = interval == .day1 ? .day : (interval == .week1 ? .week : .month)
      target = exchangeProvider.makeCalendarCandlesTarget(
        market: market,
        period: period,
        to: to,
        count: count,
        convertingPriceUnit: nil
      )
    }
    return provider.rx.request(target).map { response in
      try NetworkResponseValidator.validate(response: response)
      return try ChartCandleDTO.decodePage(response.data)
    }
  }
}

/// 분·일·주·월 응답에서 공통으로 제공하는 필드만 읽는다.
private struct ChartCandleDTO: Decodable {
  // 틱 시각과 구분해 봉의 시작 시각을 읽는다.
  let candle_date_time_utc: String
  // 차트에 전달할 시가다.
  let opening_price: Double
  // 차트에 전달할 고가다.
  let high_price: Double
  // 차트에 전달할 저가다.
  let low_price: Double
  // 현재 봉의 종가다.
  let trade_price: Double
  // 거래대금과 구분되는 봉별 누적 수량이다.
  let candle_acc_trade_volume: Double

  static func decodePage(_ data: Data) throws -> [TradeChartCandle] {
    // 거래소의 UTC 문자열에는 시간대 접미사가 없다.
    let formatter = ISO8601DateFormatter()
    // 페이지 경계에서 같은 봉이 오면 한 번만 전달한다.
    var candles: [Int64: TradeChartCandle] = [:]
    for row in try JSONDecoder().decode([Self].self, from: data) {
      guard let start = formatter.date(from: row.candle_date_time_utc + "Z") else {
        throw ErrorType.decodingFailed
      }
      // 거래소가 반환한 봉 시작 초를 차트의 밀리초 단위로 맞춘다.
      let timestamp = Int64(start.timeIntervalSince1970) * 1000
      candles[timestamp] = TradeChartCandle(
        timestamp: timestamp,
        open: row.opening_price,
        high: row.high_price,
        low: row.low_price,
        close: row.trade_price,
        volume: row.candle_acc_trade_volume
      )
    }
    return candles.values.sorted { $0.timestamp < $1.timestamp }
  }
}
