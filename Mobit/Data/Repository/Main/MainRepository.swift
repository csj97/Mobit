//
//  MainRepository.swift
//  Mobit
//
//  Created by openobject on 2024/07/18.
//

import Foundation
import Moya
import RxMoya
import RxSwift

protocol MainRepositoryProtocol {
  // 거래소에서 거래 가능한 마켓 목록을 조회한다.
  func fetchCryptoList() -> Observable<CryptoList>
  // 지정한 마켓들의 현재 시세를 조회한다.
  func fetchCryptoTicker(markets: [String]) -> Observable<CryptoTickerList>
  // CoinMarketCap에서 시장 공포·탐욕 지수를 조회한다.
  func fetchFearGreedIndex() -> Observable<FearGreedIndex>
}

class MainRepository: MainRepositoryProtocol {
  private struct TickerBatchPolicy {
    let batchSize: Int
    let maxConcurrentRequests: Int
    let maxRetryCount: Int

    static let upbit = TickerBatchPolicy(
      batchSize: 100,
      maxConcurrentRequests: 3,
      maxRetryCount: 2
    )

    static let bithumb = TickerBatchPolicy(
      batchSize: 150,
      maxConcurrentRequests: 3,
      maxRetryCount: 3
    )
  }

  private struct IndexedTickerBatch {
    let index: Int
    let tickers: [CryptoTicker]
  }

  let provider: MoyaProvider<MultiTarget>
  private var disposeBag = DisposeBag()
  private let exchangeProvider: ExchangeMarketDataProviding
  private let tickerRequestScheduler = SerialDispatchQueueScheduler(qos: .utility)

  init(
    exchangeProvider: ExchangeMarketDataProviding = ExchangeAdapterRegistry.default,
    provider: MoyaProvider<MultiTarget> = MoyaProvider<MultiTarget>()
  ) {
    self.exchangeProvider = exchangeProvider
    self.provider = provider
  }

  private func tickerBatchPolicy(for exchange: Exchange) -> TickerBatchPolicy {
    switch exchange {
    case .upbit, .binance, .okx:
      return .upbit
    case .bithumb:
      return .bithumb
    }
  }

  private func retryDelayMilliseconds(for attempt: Int) -> Int {
    switch attempt {
    case 0: return 700
    case 1: return 1400
    default: return 2200
    }
  }

  private func requestTickerBatch(
    markets: [String],
    batchNumber: Int,
    totalBatches: Int,
    retryAttempt: Int,
    policy: TickerBatchPolicy,
    exchangeProvider: ExchangeMarketDataProviding
  ) -> Observable<[CryptoTicker]> {
	// repository는 target이 upbit인지 bithumb인지 몰라도 된다.
    self.provider.rx.request(
      exchangeProvider.makeCryptoTickerTarget(markets: markets)
    )
    .asObservable()
    .flatMap { [weak self] response -> Observable<[CryptoTicker]> in
      guard let self = self else { return .empty() }

      if response.statusCode == 429 {
        let body = String(data: response.data, encoding: .utf8) ?? "N/A"
        guard retryAttempt < policy.maxRetryCount else {
          Log.error("❌ 티커 요청 제한으로 재시도 종료 [\(batchNumber)/\(totalBatches)] retryCount=\(policy.maxRetryCount) batchCount=\(markets.count) sample=\(markets.prefix(5)) body=\(body)")
          return .error(ErrorType.tooManyRequests)
        }

        let nextAttempt = retryAttempt + 1
        let delayMilliseconds = self.retryDelayMilliseconds(for: retryAttempt)
        Log.error("⏳ 티커 요청 제한으로 재시도 예정 [\(batchNumber)/\(totalBatches)] attempt=\(nextAttempt)/\(policy.maxRetryCount) delay=\(delayMilliseconds)ms batchCount=\(markets.count) sample=\(markets.prefix(5)) body=\(body)")

        return Observable<Int>
          .timer(.milliseconds(delayMilliseconds), scheduler: self.tickerRequestScheduler)
          .flatMap { _ in
            self.requestTickerBatch(
              markets: markets,
              batchNumber: batchNumber,
              totalBatches: totalBatches,
              retryAttempt: nextAttempt,
              policy: policy,
              exchangeProvider: exchangeProvider
            )
          }
      }

      do {
        try NetworkResponseValidator.validate(response: response)

        let cryptoTickerList = try exchangeProvider.decodeCryptoTickerList(
          from: response.data
        )
        Log.info("✅ 티커 배치 요청 성공 [\(batchNumber)/\(totalBatches)] status=\(response.statusCode) itemCount=\(cryptoTickerList.count)")
        return .just(cryptoTickerList)
      } catch let error as ErrorType {
        let body = NetworkResponseValidator.bodyPreview(from: response.data)
        Log.error("❌ 티커 배치 응답 오류 [\(batchNumber)/\(totalBatches)] status=\(response.statusCode) batchCount=\(markets.count) sample=\(markets.prefix(5)) body=\(body)")
        return .error(error)
      } catch {
        Log.error("❌ 디코딩 실패: \(error)")
        return .error(ErrorType.decodingFailed)
      }
    }
    .catch { error in
      Log.error(error.localizedDescription)
      return .error(NetworkResponseValidator.mapRequestError(error))
    }
  }
  
  // 거래소에서 거래 가능한 마켓 목록을 조회한다.
  func fetchCryptoList() -> Observable<CryptoList> {
    return Observable.create { observer in
      let disposable = self.provider.rx.request(
        self.exchangeProvider.makeCryptoListTarget()
      )
        .subscribe { event in
          switch event {
          case .success(let response):
            do {
              try NetworkResponseValidator.validate(response: response)
              guard let cryptoList = try? self.exchangeProvider.decodeCryptoList(
                from: response.data
              ) else {
                observer.onError(ErrorType.decodingFailed)
                return
              }
              observer.onNext(cryptoList)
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
      return disposable
    }
  }
  
  // 지정한 마켓들의 현재 시세를 조회한다.
  func fetchCryptoTicker(markets: [String]) -> Observable<CryptoTickerList> {
	// 공백, 빈문자열, 중복 제거, 정렬 > 항상 같은 순서로 정리
    let normalizedMarkets = Array(
      Set(
        markets
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
      )
    ).sorted()
    
	// normalizedMarkets emptye > Observable.just([]) 반환
	// 불필요한 네트워크 호출 방지.
    guard !normalizedMarkets.isEmpty else { return .just([]) }

    let policy = self.tickerBatchPolicy(for: self.exchangeProvider.exchange)

	// batchSize 단위 분할
	// 예: 713개면 [100,100,100,100,100,100,100,13] 8개 배치.
    let batchedMarkets = stride(from: 0, to: normalizedMarkets.count, by: policy.batchSize).map {
      Array(normalizedMarkets[$0..<min($0 + policy.batchSize, normalizedMarkets.count)])
    }
    Log.info("📊 티커 배치 요청 계획 exchange=\(self.exchangeProvider.exchange.rawValue) totalMarkets=\(normalizedMarkets.count) batchSize=\(policy.batchSize) totalBatches=\(batchedMarkets.count) maxConcurrentRequests=\(policy.maxConcurrentRequests) maxRetryCount=\(policy.maxRetryCount)")
    
	// 제한 병렬로 호출해 대량 마켓에서도 로딩 지연을 줄인다.
    let indexedBatches = Array(batchedMarkets.enumerated())
    let batchRequests: Observable<IndexedTickerBatch> = Observable.from(indexedBatches)
      .map { [weak self] batchItem -> Observable<IndexedTickerBatch> in
        guard let self = self else { return Observable<IndexedTickerBatch>.empty() }
        let (batchIndex, batchMarkets) = batchItem
        let batchNumber = batchIndex + 1
        let totalBatches = batchedMarkets.count
        let batchPreview = batchMarkets.prefix(5).joined(separator: ",")
        
        Log.info("📡 티커 배치 요청 시작 [\(batchNumber)/\(totalBatches)] batchCount=\(batchMarkets.count) maxConcurrentRequests=\(policy.maxConcurrentRequests) preview=\(batchPreview)")

        return self.requestTickerBatch(
          markets: batchMarkets,
          batchNumber: batchNumber,
          totalBatches: totalBatches,
          retryAttempt: 0,
          policy: policy,
          exchangeProvider: self.exchangeProvider
        )
        .map { IndexedTickerBatch(index: batchIndex, tickers: $0) }
      }
      .merge(maxConcurrent: policy.maxConcurrentRequests)

    return batchRequests
      .reduce([IndexedTickerBatch]()) { result, partial in
        result + [partial]
      }
      .map { batches in
		// 병렬 응답 완료 순서가 달라도 기존 배치 순서를 유지한다.
        batches
          .sorted { $0.index < $1.index }
          .flatMap { $0.tickers }
      }
  }

  func fetchLegacyBTCSettlementQuote(
    exchange: Exchange,
    market: String
  ) -> Observable<UserDataManager.LegacyBTCSettlementQuote> {
    return requestTickerBatch(
      markets: [market],
      batchNumber: 1,
      totalBatches: 1,
      retryAttempt: 0,
      policy: tickerBatchPolicy(for: exchange),
      exchangeProvider: ExchangeAdapterRegistry.provider(for: exchange)
    ).compactMap { tickers in
      guard tickers.count == 1, let ticker = tickers.first, ticker.market == market,
            let price = ticker.tradePrice, price.isFinite, price > 0, ticker.tradeTimestamp > 0
      else { return nil }
      // 체결 시각을 사용해 거래가 드문 종목의 가격을 응답 생성 시각으로 갱신하지 않는다.
      let timestamp: Int64
      if exchange == .bithumb {
        guard let verified = BithumbTickerDTO.verifiedTradeTimestamp(
          ticker.tradeTimestamp,
          tradeDate: ticker.tradeDate,
          tradeTime: ticker.tradeTime
        ) else { return nil }
        timestamp = verified
      } else {
        timestamp = ticker.tradeTimestamp
      }
      return UserDataManager.LegacyBTCSettlementQuote(price: price, tradeTimestamp: timestamp)
    }
  }

  func fetchFearGreedIndex() -> Observable<FearGreedIndex> {
    let decodeTarget = FearGreedIndexResponseDTO.self

    return Observable.create { observer in
      let disposable = self.provider.rx.request(
        self.exchangeProvider.makeFearAndGreedIndexTarget()
      )
        .subscribe { event in
          switch event {
          case .success(let response):
            do {
              try NetworkResponseValidator.validate(response: response)
              guard let dto = try? JSONDecoder().decode(decodeTarget, from: response.data) else {
                observer.onError(ErrorType.decodingFailed)
                return
              }
              observer.onNext(dto.toDomain())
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
