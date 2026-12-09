//
//  HomeUseCase.swift
//  Mobit
//
//  Created by 조성재 on 7/11/24.
//

import Foundation
import RxSwift

// Observing할 함수나 프로퍼티 정의
protocol MainUseCaseProtocol {
  // 거래소에서 거래 가능한 마켓 목록을 조회한다.
  func fetchCryptoList() -> Observable<CryptoList>
  // 지정한 마켓들의 현재 시세를 조회한다.
  func fetchCryptoTicker(markets: [String]) -> Observable<CryptoTickerList>
  // CoinMarketCap에서 시장 공포·탐욕 지수를 조회한다.
  func fetchFearGreedIndex() -> Observable<FearGreedIndex>
}

class MainUseCase: MainUseCaseProtocol {
  let cryptoList = PublishSubject<Crypto>()
  private var disposeBag: DisposeBag = DisposeBag()
  // 첫 메인 화면에서 인트로 중 시작한 요청을 한 번만 이어받는다.
  private var launchMarketList: Observable<CryptoList>?
  private let mainRepository: MainRepository
  
  init(mainRepository: MainRepository) {
    self.mainRepository = mainRepository
  }
  
  func prefetchLaunchMarketList() {
    guard launchMarketList == nil else { return }
    // 메인 화면이 늦게 구독해도 완료된 목록 또는 오류를 전달한다.
    let result = AsyncSubject<CryptoList>()
    // 화면의 타임아웃·이탈도 인트로에서 시작한 원래 HTTP 요청을 취소한다.
    let connection = mainRepository.fetchCryptoList().subscribe(result)
    launchMarketList = result.do(onDispose: connection.dispose)
    connection.disposed(by: disposeBag)
  }

  // 첫 요청 이후 재시도와 새로고침은 거래소에서 다시 읽는다.
  func fetchCryptoList() -> Observable<CryptoList> {
    if let result = launchMarketList {
      launchMarketList = nil
      return result
    }
	return self.mainRepository.fetchCryptoList()
  }

  // 활성 보상과 거래지원 종료 정산 모두 거래소의 유효한 마켓 목록으로 지원 여부를 확인한다.
  func fetchSupportedMarketPairIDs(for exchange: Exchange) -> Observable<Set<ExchangePairID>> {
    return fetchCryptoList()
      .take(1)
      .map { cryptoList in
        // 잘못된 코드가 하나라도 있으면 부분 누락을 정상 목록으로 오인하지 않는다.
        let markets = cryptoList.map(\.market)
        guard !markets.isEmpty, markets.allSatisfy({ market in
          let display = ExchangeMarketCodeConverter.displayMarket(fromRawMarketCode: market, exchange: exchange)
          let components = display.split(separator: "/", omittingEmptySubsequences: false)
          return ExchangeMarketCodeConverter.rawMarketCode(fromDisplayMarket: display, exchange: exchange) == market
            && components.count == 2 && components.allSatisfy { component in
            !component.isEmpty && component.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
          }
        }) else { throw ErrorType.decodingFailed }
        return MarketFormat.exchangePairIDs(fromAPIMarkets: markets, exchange: exchange)
      }
      .ifEmpty(switchTo: .error(ErrorType.decodingFailed))
  }

  // 지정한 마켓들의 현재 시세를 조회한다.
  func fetchCryptoTicker(markets: [String]) -> Observable<CryptoTickerList> {
    return self.mainRepository.fetchCryptoTicker(markets: markets)
  }

  // 정산 대상 거래소마다 최신 체결가를 조회한다.
  func fetchLegacyBTCSettlementQuotes(
    holdings: [CryptoTransactionDataModel]
  ) -> Observable<[ExchangePairID: UserDataManager.LegacyBTCSettlementQuote]> {
    // 같은 마켓의 보유 항목이 여러 개여도 한 번만 조회한다.
    let pairs = Set(holdings.map { $0.staticData.exchangePairID })
    return Observable.from(pairs)
      .compactMap { [mainRepository] pair -> Observable<(ExchangePairID, UserDataManager.LegacyBTCSettlementQuote)>? in
        guard let exchange = pair.exchange, exchange == .upbit || exchange == .bithumb,
              let market = pair.rawMarketCode, market.hasPrefix("BTC-")
        else { return nil }
        return mainRepository.fetchLegacyBTCSettlementQuote(exchange: exchange, market: market)
          .timeout(.seconds(20), scheduler: MainScheduler.instance)
          .map { (pair, $0) }
          .catch { _ in .empty() }
      }
      .merge(maxConcurrent: 3)
      .toArray()
      .map { Dictionary(uniqueKeysWithValues: $0) }
      .asObservable()
  }
  // CoinMarketCap에서 시장 공포·탐욕 지수를 조회한다.
  func fetchFearGreedIndex() -> Observable<FearGreedIndex> {
    return self.mainRepository.fetchFearGreedIndex()
  }
}
