import XCTest
import RxSwift
import ReactorKit
@testable import Mobit

final class UpgradeDataTests: XCTestCase {
  // v_1.3.0의 실제 보유 모델로 생성한 저장 데이터다.
  private let olderHoldings = #"[{"dynamicData":{"evaluationPrice":220,"evaluationProfitLoss":20,"marketName":"BTC\/KRW","profitRate":10},"staticData":{"averageBuyPrice":100,"buyAmount":200,"holdingQuantity":2,"marketName":"BTC\/KRW"}}]"#
  // v_1.3.0에서 생성한 주문 내역이다.
  private let olderTrades = #"[{"executedAmount":200,"executedDate":"2025.02.19 12:00","executedPrice":100,"executedQuantity":2,"marketName":"BTC\/KRW","orderType":{"bid":{}}}]"#
  // v_1.3.0의 보유 수량 계산에 사용된 주문 내역이다.
  private let olderValidTrades = #"[{"marketName":"BTC\/KRW","transaction":[{"buyPrice":100,"orderType":{"bid":{}},"quantity":2}]}]"#
  // 거래소별 계좌 도입 전의 단일 현금 잔고다.
  private let olderBalance = #"{"userAvailableBalance":123456}"#
  // v_1.3.8의 식별자가 포함된 보유 데이터다.
  private let laterHoldings = #"[{"dynamicData":{"evaluationPrice":3600,"evaluationProfitLoss":600,"identifier":"33333333-3333-4333-8333-333333333333","marketName":"ETH\/KRW","profitRate":20},"identifier":"22222222-2222-4222-8222-222222222222","staticData":{"averageBuyPrice":1000,"buyAmount":3000,"cryptoName":"Ethereum","holdingQuantity":3,"marketName":"ETH\/KRW"}}]"#
  // v_1.3.8의 문자열 날짜를 포함한 실현손익이다.
  private let laterPNL = #"[{"entryPrice":100,"exitPrice":120,"marketName":"BTC\/KRW","orderQuantity":2,"pnl":40,"transactionDate":"07.29 12:00"}]"#

  // 테스트 종료 시 이전 설치 상태를 복원할 저장 키다.
  private let keys = [
    UserDataManager.Keys.isFirstLaunch, UserDataManager.Keys.userFavoriteList,
    UserDataManager.Keys.userCryptoList, UserDataManager.Keys.userTransactionList,
    UserDataManager.Keys.userValidTransactionList, UserDataManager.Keys.userPNLHistory,
    UserDataManager.Keys.userInformation, UserDataManager.Keys.userInformationByExchange,
    UserDataManager.Keys.pendingInvestmentState
  ]

  func testVersion130StoredLedgerSurvivesUpgradeAndResave() throws {
    try withCleanDefaults {
      // v_1.3.0 원본 모델로 인코딩한 현물 원장과 단일 잔고를 주입한다.
      let defaults = UserDefaults.standard
      defaults.set(false, forKey: UserDataManager.Keys.isFirstLaunch)
      defaults.set(["BTC/KRW"], forKey: UserDataManager.Keys.userFavoriteList)
      defaults.set(Data(olderHoldings.utf8), forKey: UserDataManager.Keys.userCryptoList)
      defaults.set(Data(olderTrades.utf8), forKey: UserDataManager.Keys.userTransactionList)
      defaults.set(Data(olderValidTrades.utf8), forKey: UserDataManager.Keys.userValidTransactionList)
      defaults.set(Data(olderBalance.utf8), forKey: UserDataManager.Keys.userInformation)

      XCTAssertFalse(UserDataManager.seedInitialUserInformationIfNeeded())
      XCTAssertEqual(UserDataManager.userInformation(for: .upbit)?.userAvailableBalance, 123456)
      XCTAssertEqual(UserDataManager.userFavoritePairs.first?.displayMarket, "BTC/KRW")
      try UserDataManager.performAtomicInvestmentUpdate {}

      // 현재 형식으로 저장한 뒤 다시 읽어도 보유와 주문 기록이 유지되어야 한다.
      let holding = try XCTUnwrap(UserDataManager.userCryptoList?.first)
      XCTAssertEqual(holding.staticData.exchange, .upbit)
      XCTAssertEqual(holding.staticData.holdingQuantity, 2)
      XCTAssertEqual(holding.staticData.averageBuyPrice, 100)
      XCTAssertEqual(holding.staticData.buyAmount, 200)
      XCTAssertEqual(holding.dynamicData.evaluationPrice, 220)
      XCTAssertEqual(UserDataManager.userTransactionList?.first?.executedDate, "2025.02.19 12:00")
      XCTAssertEqual(UserDataManager.userTransactionList?.first?.executedAmount, 200)
      XCTAssertEqual(UserDataManager.userValidTransactionList?.first?.transaction.first?.quantity, 2)
      XCTAssertEqual(UserDataManager.userInformation(for: .upbit)?.userAvailableBalance, 123456)
    }
  }

  func testVersion138StoredProfitAndHoldingSurviveUpgradeAndResave() throws {
    try withCleanDefaults {
      // v_1.3.8 원본 모델의 UUID와 문자열 날짜 형식을 함께 확인한다.
      let defaults = UserDefaults.standard
      defaults.set(false, forKey: UserDataManager.Keys.isFirstLaunch)
      defaults.set(Data(laterHoldings.utf8), forKey: UserDataManager.Keys.userCryptoList)
      defaults.set(Data(laterPNL.utf8), forKey: UserDataManager.Keys.userPNLHistory)
      defaults.set(Data(olderBalance.utf8), forKey: UserDataManager.Keys.userInformation)
      try UserDataManager.performAtomicInvestmentUpdate {}

      let holding = try XCTUnwrap(UserDataManager.userCryptoList?.first)
      XCTAssertEqual(holding.identifier.uuidString, "22222222-2222-4222-8222-222222222222")
      XCTAssertEqual(holding.staticData.exchange, .upbit)
      XCTAssertEqual(holding.staticData.cryptoName, "Ethereum")
      XCTAssertEqual(holding.staticData.holdingQuantity, 3)
      XCTAssertEqual(holding.staticData.buyAmount, 3000)
      XCTAssertEqual(holding.dynamicData.evaluationPrice, 3600)
      // 재저장 후 문자열 날짜와 손익을 확인할 기록이다.
      let pnl = try XCTUnwrap(UserDataManager.userPNLHistory?.first)
      XCTAssertEqual(pnl.transactionDate, "07.29 12:00")
      XCTAssertEqual(pnl.entryPrice, 100)
      XCTAssertEqual(pnl.exitPrice, 120)
      XCTAssertEqual(pnl.orderQuantity, 2)
      XCTAssertEqual(pnl.pnl, 40)
      XCTAssertEqual(UserDataManager.userInformation(for: .upbit)?.userAvailableBalance, 123456)
    }
  }

  func testDelistedOlderBTCHoldingRefundsSavedValueOnceWithoutRealizedProfit() throws {
    try withCleanDefaults {
      // v1.3.0 보유 원장을 BTC 마켓 수량 오류가 있는 거래로 재현한다.
      let defaults = UserDefaults.standard
      for (key, json) in [
        (UserDataManager.Keys.userCryptoList, olderHoldings),
        (UserDataManager.Keys.userTransactionList, olderTrades),
        (UserDataManager.Keys.userValidTransactionList, olderValidTrades)
      ] {
        defaults.set(Data(json.replacingOccurrences(of: "BTC\\/KRW", with: "OLD\\/BTC").utf8), forKey: key)
      }
      defaults.set(false, forKey: UserDataManager.Keys.isFirstLaunch)
      defaults.set(Data(olderBalance.utf8), forKey: UserDataManager.Keys.userInformation)
      // 시세 목록에 없는 구형 보유분은 실시간 보상에서 제외한다.
      let holding = try XCTUnwrap(UserDataManager.legacyBTCMarketHoldings()?.first)
      XCTAssertEqual(UserDataManager.legacyBTCMarketHoldings(in: []), [])
      // 마지막 저장 평가액을 원화로 확인한 뒤 동일 조건으로 정산한다.
      let quote = try TradeOrderService.delistingSettlementQuote(for: holding).get()
      XCTAssertEqual(quote.currency, .krw)
      XCTAssertEqual(quote.executedAmount, 220)
      _ = try TradeOrderService.executeDelistingSettlement(
        marketName: "OLD/BTC",
        exchange: .upbit,
        expectedQuote: quote
      ).get()
      XCTAssertThrowsError(try TradeOrderService.executeDelistingSettlement(
        marketName: "OLD/BTC",
        exchange: .upbit,
        expectedQuote: quote
      ).get())
      XCTAssertEqual(try UserDataManager.getAvailableBalance(for: .upbit), 123676)
      XCTAssertEqual(UserDataManager.userTransactionList?.map(\.executedAmount), [200, 220])
      XCTAssertEqual(UserDataManager.userTransactionList?.last?.recordType, .legacyBTCSettlement)
      XCTAssertEqual(UserDataManager.userCryptoList, [])
      XCTAssertEqual(UserDataManager.userValidTransactionList, [])
      XCTAssertEqual(UserDataManager.userPNLHistory?.count, 0)
    }
  }

  @MainActor
  func testConfirmSettlesAnOlderBTCHoldingOnceAtTheNewlyFetchedPrice() throws {
    try withCleanDefaults {
      // 식별자가 없던 구버전에서 보유·거래 내역을 저장한 상태로 시작한다.
      let defaults = UserDefaults.standard
      // 기존 저장 형식을 그대로 쓰되 BTC 마켓의 보유 건과 매수 내역을 재현한다.
      let btcHoldings = olderHoldings.replacingOccurrences(of: "BTC\\/KRW", with: "ETH\\/BTC")
      // 보유분을 정산한 뒤에도 당시 매수 기록이 남아 있어야 한다.
      let btcTrades = olderTrades.replacingOccurrences(of: "BTC\\/KRW", with: "ETH\\/BTC")
      defaults.set(false, forKey: UserDataManager.Keys.isFirstLaunch)
      defaults.set(Data(btcHoldings.utf8), forKey: UserDataManager.Keys.userCryptoList)
      defaults.set(Data(btcTrades.utf8), forKey: UserDataManager.Keys.userTransactionList)
      defaults.set(Data(olderBalance.utf8), forKey: UserDataManager.Keys.userInformation)

      // 안내를 연 시점의 평가금액과 확인 이후 조회한 체결가를 구분한다.
      let holding = try XCTUnwrap(UserDataManager.legacyBTCMarketHoldings()?.first)
      // 거래소 응답이 오기 전의 연속 입력도 재현한다.
      let useCase = SettlementQuoteUseCase(mainRepository: MainRepository())
      // 사용자 확인 액션에서 실제 원장 저장까지 검증한다.
      let reactor = MainReactor(mainUseCase: useCase)
      XCTAssertEqual(holding.dynamicData.evaluationPrice, 220)
      XCTAssertEqual(useCase.requestCount, 0)
      // 동일 정산에 대해 사용자에게 전달된 모든 상태다.
      var states: [MainReactor.LegacyBTCSettlementState] = []
      // 테스트 종료까지 Reactor의 실제 액션 구독을 유지한다.
      let subscription = reactor.state.map(\.legacyBTCSettlementState).distinctUntilChanged()
        .subscribe(onNext: { states.append($0) })
      defer { subscription.dispose() }
      // 안내 후 지원이 종료되면 최근 체결가를 조회하거나 보유분을 정리하지 않는다.
      reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: [holding.staticData.exchangePairID]))
      XCTAssertEqual(useCase.requestCount, 0)
      XCTAssertEqual(UserDataManager.userCryptoList?.map(\.identifier), [holding.identifier])
      XCTAssertEqual(states, [.idle, .loading, .completed(remainingHoldingCount: 0)])
      states.removeAll()
      useCase.listedMarkets = [holding.staticData.exchangePairID]
      reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: [holding.staticData.exchangePairID]))
      reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: [holding.staticData.exchangePairID]))
      XCTAssertEqual(useCase.requestCount, 1)
      XCTAssertEqual(states, [.loading])
      XCTAssertEqual(try UserDataManager.getAvailableBalance(for: .upbit), 123456)
      useCase.response.onNext([
        holding.staticData.exchangePairID: .init(price: 3, tradeTimestamp: TradeTimestampFormatter.timestamp(from: Date()))
      ])
      useCase.response.onCompleted()
      reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: [holding.staticData.exchangePairID]))
      XCTAssertEqual(states, [.loading, .completed(remainingHoldingCount: 0)])
      XCTAssertEqual(useCase.requestCount, 1)
      XCTAssertEqual(try UserDataManager.getAvailableBalance(for: .upbit), 123462)
      XCTAssertEqual(UserDataManager.userCryptoList?.count, 0)
      XCTAssertEqual(UserDataManager.userTransactionList?.map(\.executedAmount), [200, 6])
      XCTAssertEqual(UserDataManager.userTransactionList?.map(\.recordType), [.userOrder, .legacyBTCSettlement])
    }
  }

  private func withCleanDefaults(_ body: () throws -> Void) rethrows {
    // 테스트가 종료된 후에도 실행 중인 앱의 기존 설정을 보존한다.
    let defaults = UserDefaults.standard
    // 테스트 후 복원할 원래 저장값이다.
    let original = keys.reduce(into: [String: Any]()) { result, key in
      result[key] = defaults.object(forKey: key)
      defaults.removeObject(forKey: key)
    }
    defer {
      for key in keys {
        if let value = original[key] { defaults.set(value, forKey: key) }
        else { defaults.removeObject(forKey: key) }
      }
    }
    try body()
  }
}

private final class SettlementQuoteUseCase: MainUseCase {
  // 테스트가 확인 버튼과 체결가 도착 순서를 제어한다.
  let response = PublishSubject<[ExchangePairID: UserDataManager.LegacyBTCSettlementQuote]>()
  // 연속 입력으로 동일 보유분을 여러 번 조회하는지 확인한다.
  private(set) var requestCount = 0

  // 사용자 확인 시점의 거래지원 여부를 제어한다.
  var listedMarkets: Set<ExchangePairID> = []

  override func fetchSupportedMarketPairIDs(for exchange: Exchange) -> Observable<Set<ExchangePairID>> {
    .just(listedMarkets)
  }

  override func fetchLegacyBTCSettlementQuotes(
    holdings: [CryptoTransactionDataModel]
  ) -> Observable<[ExchangePairID: UserDataManager.LegacyBTCSettlementQuote]> {
    requestCount += 1
    return response.asObservable()
  }
}
