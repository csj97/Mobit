//
//  UserDataManager.swift
//  Mobit
//
//  Created by 조성재 on 1/26/25.
//

import Foundation
import RxSwift
import UIKit

class UserDataManager: NSObject {
  struct TradingViewChartSettings: Codable, Equatable {
    typealias Interval = TradeChartInterval

    enum Provider: String, Codable, CaseIterable {
      case tradingView
      case funnest
      case klineChart

      // 번들에서 선택한 차트의 시작 문서를 찾는다.
      var documentName: String {
        rawValue.lowercased()
      }
    }

    // 선택 항목이 없던 버전의 봉 주기와 테마도 그대로 복원한다.
    var chartProvider: Provider?

    // 기존 차트 설정에는 바로가기 목록이 없어도 마지막 봉 간격은 유지한다.
    var preferredIntervals: [Interval]?

    // 네 자리에 중복 없이 표시할 수 있는 설정만 사용한다.
    var quickIntervals: [Interval] {
      guard let preferredIntervals, preferredIntervals.count == 4, Set(preferredIntervals).count == 4 else {
        return [.minute15, .hour1, .hour4, .day1]
      }
      return preferredIntervals
    }

	enum Theme: String, Codable {
	  case light
	  case dark
	}
	
	var interval: Interval
	var theme: Theme
	var showsToolbar: Bool
	
	static let `default` = TradingViewChartSettings(
	  interval: .hour1,
	  theme: .light,
	  showsToolbar: true
	)
  }
  
  enum MarketColorTheme: String, Codable {
	case riseRedFallBlue
	case riseGreenFallRed
  }

  enum AppTheme: String, Codable, CaseIterable {
	case system
	case light
	case dark

	var userInterfaceStyle: UIUserInterfaceStyle {
	  switch self {
	  case .system:
		return .unspecified
	  case .light:
		return .light
	  case .dark:
		return .dark
	  }
	}
  }

  enum Keys {
	static let isFirstLaunch = "isFirstLaunch"
	static let userFavoriteList = "user-favorite-list"
	static let userTransactionList = "user-transaction-list"
	static let userValidTransactionList = "user-valid-transaction-list"
	static let userCryptoList = "user-crypto-list"
	static let userPNLHistory = "user-pnl-list"
	static let userInformation = "user-information"
	static let userInformationByExchange = "user-information-by-exchange"
	static let tradingViewChartSettings = "tradingview-chart-settings"
    // 차트 탭을 처음 열 때만 Funnest의 지표 편집 방법을 안내한다.
    static let hasSeenFunnestChartTip = "has-seen-funnest-chart-tip"
	static let marketColorTheme = "market-color-theme"
	static let marketCellTintEnabled = "market-cell-tint-enabled"
	static let appTheme = "app-theme"
    static let pendingInvestmentState = "pending-investment-state"
  }

  private struct InvestmentState: Codable {
    var cryptoList: [CryptoTransactionDataModel]
    var transactionList: [TransactionInfo]
    var validTransactionList: [ValidTransactionInfo]
    var pnlHistory: [UserPNLHistoryModel]
    var informationByExchange: [String: MobitUserInformation]
    var initialGrantCompleted: Bool?
    var adRewardClaims: [AdRewardClaim]?
  }

  private struct StoredHolding: Decodable {
    // 거래소와 원가는 기존 보유 모델의 호환 디코더로 읽는다.
    let holding: CryptoTransactionDataModel
    // 저장된 보유 건에 identifier 키가 없어서 새 UUID를 발급했는지 나타낸다.
    let needsIdentifier: Bool

    init(from decoder: Decoder) throws {
      holding = try CryptoTransactionDataModel(from: decoder)
      // 구버전의 누락과 잘못 저장된 UUID는 서로 다르게 처리한다.
      let fields = try decoder.container(keyedBy: CryptoTransactionDataModel.CodingKeys.self)
      needsIdentifier = !fields.contains(.identifier)
    }
  }

  private struct SpotCashState: Codable {
    let schemaVersion: Int
    let informationByExchange: [String: MobitUserInformation]
    let adRewardClaims: [AdRewardClaim]
  }

  enum InvestmentStateError: Error {
    case invalidStoredData
  }

  struct LegacyBTCSettlementResult: Equatable {
    let restoredKRWByExchange: [Exchange: Double]
    // 조회 실패나 보유 수량 변경으로 원장에 남긴 구형 보유 건수다.
    let remainingHoldingCount: Int

    var totalRestoredKRW: Double {
      restoredKRWByExchange.values.reduce(0, +)
    }
  }

  struct LegacyBTCSettlementQuote {
    // 정산에 사용할 거래소의 최근 체결 가격이다.
    let price: Double
    // 가격이 마지막으로 체결된 시각이다.
    let tradeTimestamp: Int64
  }

  // 거래가 중단된 마켓의 오래된 가격으로 자동 정산하지 않는 허용 범위다.
  private static let legacyBTCQuoteMaxAge: TimeInterval = 300
  // 거래소와 기기 시계의 작은 차이만 허용한다.
  private static let legacyBTCQuoteFutureTolerance: TimeInterval = 10

  private static let investmentStateLock = NSRecursiveLock()
  private static var stagedInvestmentState: InvestmentState?

  private static func synchronized<T>(_ work: () throws -> T) rethrows -> T {
    investmentStateLock.lock()
    defer { investmentStateLock.unlock() }
    return try work()
  }

  /// 구버전에서 Optional 배열의 nil이 JSON null로 저장된 경우 빈 배열로 복구한다.
  private static func storedArray<Element: Codable>(
    forKey key: String,
    as type: [Element].Type
  ) -> [Element]? {
    let defaults = UserDefaults.standard
    guard defaults.object(forKey: key) != nil else { return [] }
    guard let data = defaults.data(forKey: key) else { return nil }

    if (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) is NSNull {
      if let emptyData = try? JSONEncoder().encode([Element]()) {
        defaults.set(emptyData, forKey: key)
      }
      return []
    }

    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      return nil
    }
  }

  private static func storeArray<Element: Encodable>(
    _ value: [Element]?,
    forKey key: String
  ) {
    let defaults = UserDefaults.standard
    guard let value else {
      defaults.removeObject(forKey: key)
      return
    }
    guard let encodedData = try? JSONEncoder().encode(value) else { return }
    defaults.set(encodedData, forKey: key)
  }

  /// 주문 중 변경분을 메모리에 모은 뒤 한 번에 저장한다. 실패하면 staged state를 버려 부분 체결을 막는다.
  static func performAtomicInvestmentUpdate<T>(_ update: () throws -> T) throws -> T {
    try synchronized {
      if let pending = UserDefaults.standard.object(forKey: Keys.pendingInvestmentState) {
        guard let pendingData = pending as? Data,
              let state = try? JSONDecoder().decode(InvestmentState.self, from: pendingData) else {
          throw InvestmentStateError.invalidStoredData
        }
        try persistInvestmentState(state)
      }
      guard stagedInvestmentState == nil,
            let cryptoList = userCryptoList,
            let transactionList = userTransactionList,
            let validTransactionList = userValidTransactionList,
            let pnlHistory = userPNLHistory,
            let informationByExchange = userInformationStore,
            let claims = storedAdRewardClaims() else {
        throw InvestmentStateError.invalidStoredData
      }

      stagedInvestmentState = InvestmentState(
        cryptoList: cryptoList,
        transactionList: transactionList,
        validTransactionList: validTransactionList,
        pnlHistory: pnlHistory,
        informationByExchange: informationByExchange,
        initialGrantCompleted: !isFirstLaunch,
        adRewardClaims: claims
      )

      do {
        let result = try update()
        guard let committedState = stagedInvestmentState else {
          throw InvestmentStateError.invalidStoredData
        }
        try persistInvestmentState(committedState)
        stagedInvestmentState = nil
        publishInvestmentState()
        return result
      } catch {
        stagedInvestmentState = nil
        throw error
      }
    }
  }

  /// 구버전에서 BTC 가격을 원화처럼 계산한 보유분만 반환한다.
  static func legacyBTCMarketHoldings(in listedPairs: Set<ExchangePairID>? = nil) -> [CryptoTransactionDataModel]? {
    guard let holdings = userCryptoList else { return nil }
    return holdings.filter {
      $0.requiresLegacyBTCRefund && (listedPairs?.contains($0.staticData.exchangePairID) ?? true)
    }
  }

  /// 확인 시점에 조회한 최신 체결가로 검증된 구형 BTC 보유분만 원화 정산한다.
  static func settleLegacyBTCMarketHoldings(
    expectedHoldings: [CryptoTransactionDataModel],
    quotes: [ExchangePairID: LegacyBTCSettlementQuote],
    now: Date = Date()
  ) throws -> LegacyBTCSettlementResult {
    try synchronized {
      guard let holdings = userCryptoList else { throw InvestmentStateError.invalidStoredData }
      // 구형 보유 건과 정상 보유 건에 같은 식별자나 마켓이 있으면 이력을 분리할 수 없다.
      let holdingsByID = Dictionary(grouping: holdings, by: \.identifier)
      // 유효 매매 내역은 UUID가 아닌 거래소와 마켓으로 저장된다.
      let holdingsByPair = Dictionary(grouping: holdings) { $0.staticData.exchangePairID }
      // 조회 도중 매도·재매수되거나 수량이 변경된 보유 건은 재시도 때 다시 확인한다.
      let expectedByID = Dictionary(grouping: expectedHoldings, by: \.identifier)
      // 성공 건만 기존 보유·유효 거래 목록에서 제거한다.
      var settledPairs = Set<ExchangePairID>()
      // 기존 체결 내역 뒤에 추가할 시스템 정산 건이다.
      var settlementTransactions: [TransactionInfo] = []
      // 각 거래소 잔고에 실제로 지급할 금액을 누적한다.
      var restoredKRWByExchange: [Exchange: Double] = [:]
      // 기존 잔고에 지급액을 정확히 더할 수 있는 거래소만 반영한다.
      var updatedBalances: [Exchange: Double] = [:]
      // 현재 거래소에서 이번에 조회한 마켓만 최신 체결가 재시도 대상이다.
      let expectedPairs = Set(expectedHoldings.map { $0.staticData.exchangePairID })
      // 거래지원 종료 종목은 투자내역에서 저장 평가액으로 별도 확인한다.
      let legacyHoldings = holdings.filter { $0.requiresLegacyBTCRefund && expectedPairs.contains($0.staticData.exchangePairID) }
      // 여러 종목이 같은 거래소에 속해도 전체 계좌 원장은 한 번만 읽는다.
      let accounts = userInformationStore
      for holding in legacyHoldings {
        // 정산 금액과 유효 거래를 같은 거래소·마켓에 귀속한다.
        let pair = holding.staticData.exchangePairID
        guard holdingsByID[holding.identifier]?.count == 1, holdingsByPair[pair]?.count == 1,
              let expected = expectedByID[holding.identifier], expected.count == 1,
              expected[0].staticData.exchangePairID == pair,
              expected[0].staticData.holdingQuantity == holding.staticData.holdingQuantity,
              expected[0].staticData.averageBuyPrice == holding.staticData.averageBuyPrice,
              expected[0].staticData.buyAmount == holding.staticData.buyAmount,
              let quote = quotes[pair],
              let record = legacyBTCSettlementRecord(for: holding, quote: quote, now: now) else { continue }

        // 기존 Double 잔고에서 1원도 누락되지 않는 경우에만 보유분을 정리한다.
        let exchange = holding.staticData.exchange
        guard let accounts else { throw InvestmentStateError.invalidStoredData }
        // 최초 정산으로 생성되는 계좌에도 기존 미충전 잔고 정책을 적용한다.
        let originalBalance = accounts[exchange.rawValue]?.userAvailableBalance ?? TradingRules.Funding.unfundedAccountBalance
        // 같은 계좌에서 먼저 승인한 금액에 이번 지급액을 더한다.
        let priorCredit = restoredKRWByExchange[exchange, default: 0]
        guard let totalCredit = addingLegacyBTCAmount(record.executedAmount, to: priorCredit),
              let balance = addingLegacyBTCAmount(totalCredit, to: originalBalance) else { continue }
        restoredKRWByExchange[exchange] = totalCredit
        updatedBalances[exchange] = balance
        settlementTransactions.append(record)
        settledPairs.insert(pair)
      }

      // 중복 요청이나 모든 종목이 보류된 경우 저장 원본을 다시 쓰지 않는다.
      let result = LegacyBTCSettlementResult(
        restoredKRWByExchange: restoredKRWByExchange,
        remainingHoldingCount: legacyHoldings.count - settledPairs.count
      )
      guard !settledPairs.isEmpty else { return result }
      return try performAtomicInvestmentUpdate {
        try applyLegacyBTCRefunds(records: settlementTransactions, balances: updatedBalances)
        return result
      }
    }
  }

  // 호출자의 원자적 갱신 안에서만 지급한다. 구형 수량 오류 보상은 실현손익을 생성하지 않는다.
  static func applyLegacyBTCRefunds(records: [TransactionInfo], balances: [Exchange: Double]) throws {
    guard stagedInvestmentState != nil, let holdings = userCryptoList,
          let transactions = userTransactionList, let validTransactions = userValidTransactionList else {
      throw InvestmentStateError.invalidStoredData
    }
    // 보유분과 유효 매수 내역만 정리하고 과거 체결 이력은 보존한다.
    let settledPairs = Set(records.map(\.exchangePairID))
    userCryptoList = holdings.filter { !settledPairs.contains($0.staticData.exchangePairID) }
    userValidTransactionList = validTransactions.filter { !settledPairs.contains($0.exchangePairID) }
    userTransactionList = transactions + records
    for (exchange, balance) in balances {
      updateUserInformation(MobitUserInformation(userAvailableBalance: balance), for: exchange)
    }
  }

  static func addingLegacyBTCAmount(_ amount: Double, to balance: Double) -> Double? {
    // 지급 전 잔고를 저장된 십진 표현으로 복원한다.
    var previous = PortfolioCalculator.decimal(balance)
    // 실제 지급액이 합산 과정에서 누락되지 않아야 한다.
    var credit = PortfolioCalculator.decimal(amount)
    // 기존 잔고와 지급액을 정밀도 손실 없이 합산한다.
    var sum = Decimal()
    guard !previous.isNaN, !credit.isNaN, NSDecimalAdd(&sum, &previous, &credit, .plain) == .noError else { return nil }
    // 저장 타입으로 왕복해 실제 잔고에 반영되는 금액을 검증한다.
    let stored = PortfolioCalculator.double(sum)
    guard stored.isFinite, PortfolioCalculator.decimal(stored) == sum, sum - previous == credit else { return nil }
    return stored
  }

  private static func legacyBTCSettlementRecord(
    for holding: CryptoTransactionDataModel,
    quote: LegacyBTCSettlementQuote,
    now: Date
  ) -> TransactionInfo? {
    // 평가 시세와 수량은 같은 거래소·마켓의 구형 데이터여야 한다.
    let data = holding.staticData
    guard data.exchange == holding.dynamicData.exchange, data.marketName == holding.dynamicData.marketName,
          data.holdingQuantity.isFinite, data.holdingQuantity > 0,
          data.averageBuyPrice.isFinite, data.averageBuyPrice >= 0, data.buyAmount.isFinite, data.buyAmount >= 0,
          quote.price.isFinite, quote.price > 0, quote.tradeTimestamp > 0 else { return nil }
    // 오래된 체결이나 허용 범위를 벗어난 미래 시세는 원장을 변경하지 않는다.
    let age = now.timeIntervalSince1970 - Double(quote.tradeTimestamp) / 1000
    guard age >= -legacyBTCQuoteFutureTolerance, age <= legacyBTCQuoteMaxAge else { return nil }

    // 구버전처럼 BTC 단가 숫자와 잘못 기록된 수량의 곱을 원 단위로 절삭한다.
    var quantity = PortfolioCalculator.decimal(data.holdingQuantity)
    // 체결가와 수량을 십진수로 곱해 정수 원 경계에서의 오차를 방지한다.
    var price = PortfolioCalculator.decimal(quote.price)
    // 원 단위 절삭 전의 전체 평가액이다.
    var evaluation = Decimal()
    guard !quantity.isNaN, !price.isNaN, (-128...127).contains(quantity.exponent + price.exponent),
          NSDecimalMultiply(&evaluation, &price, &quantity, .down) == .noError else { return nil }
    // 단가 자체는 보존하고 실제 지급액만 기존 원화 저장 단위에 맞춘다.
    var credit = Decimal()
    NSDecimalRound(&credit, &evaluation, 0, .down)
    // 현금 원장이 저장할 수 있는 지급액인지 확인한다.
    let amount = PortfolioCalculator.double(credit)
    guard credit > 0, amount.isFinite, PortfolioCalculator.decimal(amount) == credit else { return nil }
    return TransactionInfo(
      exchange: data.exchange,
      marketName: data.marketName,
      orderType: .ask,
      executedTimestamp: TradeTimestampFormatter.timestamp(from: now),
      executedPrice: quote.price,
      executedQuantity: data.holdingQuantity,
      executedAmount: amount,
      recordType: .legacyBTCSettlement
    )
  }

  /// 이전 실행이 개별 키 저장 도중 종료됐으면 단일 pending snapshot으로 마지막 주문을 복구한다.
  private static func recoverPendingInvestmentStateIfNeeded() -> Bool {
    let defaults = UserDefaults.standard
    guard let pending = defaults.object(forKey: Keys.pendingInvestmentState) else { return true }
    guard let data = pending as? Data,
          let state = try? JSONDecoder().decode(InvestmentState.self, from: data) else { return false }
    do {
      try persistInvestmentState(state)
      return true
    } catch {
      return false
    }
  }

  private static func persistInvestmentState(_ state: InvestmentState) throws {
    guard state.informationByExchange.values.allSatisfy({
      $0.userAvailableBalance.isFinite && $0.userAvailableBalance >= 0
    }) else { throw InvestmentStateError.invalidStoredData }
    if state.adRewardClaims == nil, let current = storedSpotCashState(), !current.adRewardClaims.isEmpty {
      throw InvestmentStateError.invalidStoredData
    }
    let claims = state.adRewardClaims ?? []
    try AdRewardClaim.validateCollection(claims)
    guard claims.allSatisfy({ $0.account.product == .spot }) else { throw AdRewardError.invalidClaim }
    let encoder = JSONEncoder()
    let pendingData = try encoder.encode(state)
    let cryptoData = try encoder.encode(state.cryptoList)
    let transactionData = try encoder.encode(state.transactionList)
    let validTransactionData = try encoder.encode(state.validTransactionList)
    let pnlData = try encoder.encode(state.pnlHistory)
    let informationData = try encoder.encode(SpotCashState(
      schemaVersion: 1, informationByExchange: state.informationByExchange, adRewardClaims: claims
    ))
    let defaults = UserDefaults.standard

    defaults.set(pendingData, forKey: Keys.pendingInvestmentState)
    defaults.set(cryptoData, forKey: Keys.userCryptoList)
    defaults.set(transactionData, forKey: Keys.userTransactionList)
    defaults.set(validTransactionData, forKey: Keys.userValidTransactionList)
    defaults.set(pnlData, forKey: Keys.userPNLHistory)
    defaults.set(informationData, forKey: Keys.userInformationByExchange)
    if state.initialGrantCompleted == true { defaults.set(false, forKey: Keys.isFirstLaunch) }
    defaults.removeObject(forKey: Keys.pendingInvestmentState)
  }

  private static func storedAdRewardClaims() -> [AdRewardClaim]? {
    if let stagedInvestmentState { return stagedInvestmentState.adRewardClaims ?? [] }
    return storedSpotCashState()?.adRewardClaims
  }

  private static func storedSpotCashState() -> SpotCashState? {
    let defaults = UserDefaults.standard
    let balances: [String: MobitUserInformation]
    let claims: [AdRewardClaim]
    if defaults.object(forKey: Keys.userInformationByExchange) != nil {
      guard let data = defaults.data(forKey: Keys.userInformationByExchange),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
      if object["schemaVersion"] != nil {
        guard let state = try? JSONDecoder().decode(SpotCashState.self, from: data),
              state.schemaVersion == 1 else { return nil }
        balances = state.informationByExchange
        claims = state.adRewardClaims
      } else {
        guard let legacy = try? JSONDecoder().decode([String: MobitUserInformation].self, from: data) else { return nil }
        balances = legacy
        claims = []
      }
    } else if defaults.object(forKey: Keys.userInformation) != nil {
      guard let data = defaults.data(forKey: Keys.userInformation),
            let legacy = try? JSONDecoder().decode(MobitUserInformation.self, from: data) else { return nil }
      balances = UserDataMigration.migrateUserInformationStore(from: legacy)
      claims = []
    } else {
      balances = [:]
      claims = []
    }
    guard balances.values.allSatisfy({ $0.userAvailableBalance.isFinite && $0.userAvailableBalance >= 0 }),
          claims.allSatisfy({ $0.account.product == .spot }),
          (try? AdRewardClaim.validateCollection(claims)) != nil else { return nil }
    return SpotCashState(schemaVersion: 1, informationByExchange: balances, adRewardClaims: claims)
  }

  static func applyAdvertisementReward(_ claim: AdRewardClaim) throws {
    try claim.validate()
    guard claim.account.product == .spot, claim.account.currency == .krw else { throw AdRewardError.invalidClaim }
    try performAtomicInvestmentUpdate {
      let claims = stagedInvestmentState?.adRewardClaims ?? []
      if let existing = claims.first(where: { $0.id == claim.id }) {
        guard existing == claim else { throw AdRewardError.conflictingClaim }
        return
      }
      guard var information = userInformation(for: claim.account.exchange) else {
        throw InvestmentStateError.invalidStoredData
      }
      let amount = NSDecimalNumber(decimal: claim.amount).doubleValue
      let balance = information.userAvailableBalance + amount
      guard balance.isFinite, balance > information.userAvailableBalance else {
        throw InvestmentStateError.invalidStoredData
      }
      information.userAvailableBalance = balance
      updateUserInformation(information, for: claim.account.exchange)
      stagedInvestmentState?.adRewardClaims = claims + [claim]
    }
  }

  static func holdingAlertSnapshots() throws -> [HoldingAlertSnapshot] {
    try synchronized {
      guard let holdings = userCryptoList, let trades = userTransactionList else { throw InvestmentStateError.invalidStoredData }
      return HoldingAlertSnapshot.spot(holdings, trades: trades)
    }
  }

  static func publishCurrentHoldings() {
    DispatchQueue.main.async {
      userCryptoListSubject.onNext(userCryptoList)
    }
  }

  private static func publishInvestmentState() {
    DispatchQueue.main.async {
      // 큐 대기 중 주문이나 거래소 선택이 바뀌면 최신 확정 상태를 발행한다.
      userCryptoListSubject.onNext(userCryptoList)
      NotificationCenter.default.post(name: .holdingLedgerChanged, object: nil)
      publishCurrentExchangeBalance()
    }
  }

  static let userAvailableBalanceSubject = BehaviorSubject<Double?>(value: nil)
  static var userAvailableBalanceObservable: Observable<Double?> {
	  return userAvailableBalanceSubject.asObservable()
  }
  
  private static let userCryptoListSubject = BehaviorSubject<[CryptoTransactionDataModel]?>(value: [])
  static var userCryptoListObservable: Observable<[CryptoTransactionDataModel]?> {
	return userCryptoListSubject.asObservable()
  }

  /// 앱 설치 후, 첫 실행 여부
  static var isFirstLaunch: Bool {
    get {
	  let defaults = UserDefaults.standard
	  if defaults.object(forKey: Keys.isFirstLaunch) == nil {
		return true
	  }
	  return defaults.bool(forKey: Keys.isFirstLaunch)
    }
    set {
      UserDefaults.standard.set(newValue, forKey: Keys.isFirstLaunch)
    }
  }
  
  /// 사용자 즐겨찾기 레거시 호환용 표시 마켓 목록
  static var userFavoriteList: [String] {
    get {
      userFavoritePairs.map(\.displayMarket)
    }
    set {
      userFavoritePairs = UserDataMigration.migrateFavoritePairs(from: newValue)
    }
  }

  static var userFavoritePairs: [FavoritePair] {
    get {
      let defaults = UserDefaults.standard

      if let data = defaults.data(forKey: Keys.userFavoriteList),
         let decoded = try? JSONDecoder().decode([FavoritePair].self, from: data) {
        return decoded
      }

      if let legacy = defaults.stringArray(forKey: Keys.userFavoriteList) {
        let migrated = UserDataMigration.migrateFavoritePairs(from: legacy)
        if let encoded = try? JSONEncoder().encode(migrated) {
          defaults.set(encoded, forKey: Keys.userFavoriteList)
        }
        return migrated
      }

      return []
    }
    set {
      let defaults = UserDefaults.standard
      guard let encoded = try? JSONEncoder().encode(newValue) else { return }
      defaults.set(encoded, forKey: Keys.userFavoriteList)
    }
  }
  
  /// 거래내역만 저장
  static var userTransactionList: [TransactionInfo]? {
	get {
	  synchronized {
        if let stagedInvestmentState { return stagedInvestmentState.transactionList }
        guard recoverPendingInvestmentStateIfNeeded() else { return nil }
        return storedArray(
          forKey: Keys.userTransactionList,
          as: [TransactionInfo].self
        )
      }
	}
	set {
	  synchronized {
        if stagedInvestmentState != nil {
          guard let newValue else { return }
          stagedInvestmentState?.transactionList = newValue
          return
        }
        storeArray(newValue, forKey: Keys.userTransactionList)
      }
	}
  }
  
  /// 유효한 거래내역만 저장 (보유하고 있는 매수 & 매도 내역에 대해서만)
  static var userValidTransactionList: [ValidTransactionInfo]? {
	get {
	  synchronized {
        if let stagedInvestmentState { return stagedInvestmentState.validTransactionList }
        guard recoverPendingInvestmentStateIfNeeded() else { return nil }
        return storedArray(
          forKey: Keys.userValidTransactionList,
          as: [ValidTransactionInfo].self
        )
      }
	}
	set {
	  synchronized {
        if stagedInvestmentState != nil {
          guard let newValue else { return }
          stagedInvestmentState?.validTransactionList = newValue
          return
        }
        storeArray(newValue, forKey: Keys.userValidTransactionList)
      }
	}
  }
  
  /// 사용자가 매수한 코인 정보 (현재)
  static var userCryptoList: [CryptoTransactionDataModel]? {
	get {
	  synchronized {
        if let stagedInvestmentState { return stagedInvestmentState.cryptoList }
        guard recoverPendingInvestmentStateIfNeeded() else { return nil }
        // 보유 목록의 저장 키가 없으면 빈 목록을 반환한다.
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Keys.userCryptoList) != nil else { return [] }
        // 보유 건 하나라도 읽지 못하면 저장된 거래소와 원가를 보존하기 위해 원본을 그대로 둔다.
        guard let data = defaults.data(forKey: Keys.userCryptoList) else { return nil }
        guard let records = try? JSONDecoder().decode([StoredHolding].self, from: data) else { return nil }
        // 전체 목록을 읽었고 새로 발급한 보유 건 UUID가 있으면 목록을 다시 저장한다.
        let holdings = records.map(\.holding)
        if records.contains(where: \.needsIdentifier) {
          guard let encoded = try? JSONEncoder().encode(holdings) else { return nil }
          defaults.set(encoded, forKey: Keys.userCryptoList)
        }
        return holdings
      }
	}
	set {
	  synchronized {
        guard let newValue else { return }
        if stagedInvestmentState != nil {
          stagedInvestmentState?.cryptoList = newValue
          return
        }
	    let defaults = UserDefaults.standard
        guard let encodedData = try? JSONEncoder().encode(newValue) else { return }
        defaults.set(encodedData, forKey: Keys.userCryptoList)
        publishCurrentHoldings()
      }
	}
  }
  
  /// 사용자 거래 내역 (실현손익 P&L 확인 가능한 목록)
  /// 매수 금액, 매도 금액, 매도 시간, 실현 손익
  static var userPNLHistory: [UserPNLHistoryModel]? {
	get {
	  synchronized {
        if let stagedInvestmentState { return stagedInvestmentState.pnlHistory }
        guard recoverPendingInvestmentStateIfNeeded() else { return nil }
        return storedArray(
          forKey: Keys.userPNLHistory,
          as: [UserPNLHistoryModel].self
        )
      }
	}
	set {
	  synchronized {
        if stagedInvestmentState != nil {
          guard let newValue else { return }
          stagedInvestmentState?.pnlHistory = newValue
          return
        }
        storeArray(newValue, forKey: Keys.userPNLHistory)
      }
	  // userCryptoListSubject.onNext(newValue)
	}
  }
  
  /// 거래소별 보유 현금 저장소. 레거시 단일 잔고는 최초 접근 시 Upbit 잔고로 승격한다.
  private static var userInformationStore: [String: MobitUserInformation]? {
    get {
      synchronized {
        if let stagedInvestmentState { return stagedInvestmentState.informationByExchange }
        guard recoverPendingInvestmentStateIfNeeded() else { return nil }
        return storedSpotCashState()?.informationByExchange
      }
    }
    set {
      synchronized {
        guard let newValue else { return }
        if stagedInvestmentState != nil {
          stagedInvestmentState?.informationByExchange = newValue
          return
        }
        guard newValue.values.allSatisfy({ $0.userAvailableBalance.isFinite && $0.userAvailableBalance >= 0 }),
              let current = storedSpotCashState(),
              let encoded = try? JSONEncoder().encode(SpotCashState(
                schemaVersion: 1, informationByExchange: newValue, adRewardClaims: current.adRewardClaims
              )) else { return }
        UserDefaults.standard.set(encoded, forKey: Keys.userInformationByExchange)
      }
    }
  }

  static var userInformation: MobitUserInformation? {
    get { userInformation(for: ExchangeSelectionStore.currentExchange) }
    set {
      guard let newValue else { return }
      updateUserInformation(newValue, for: ExchangeSelectionStore.currentExchange)
    }
  }

  static func userInformation(for exchange: Exchange) -> MobitUserInformation? {
    synchronized {
      guard let store = userInformationStore, !store.isEmpty else { return nil }
      return store[exchange.rawValue] ?? MobitUserInformation(userAvailableBalance: TradingRules.Funding.unfundedAccountBalance)
    }
  }

  // 미충전 계좌의 0원과 저장 실패를 구분해 계좌 목록에 잘못된 잔고를 표시하지 않는다.
  static func getAvailableBalance(for exchange: Exchange) throws -> Double {
    try synchronized {
      guard let store = userInformationStore else { throw InvestmentStateError.invalidStoredData }
      return store[exchange.rawValue]?.userAvailableBalance ?? TradingRules.Funding.unfundedAccountBalance
    }
  }

  static func updateUserInformation(_ information: MobitUserInformation, for exchange: Exchange) {
    synchronized {
      guard var store = userInformationStore else { return }
      store[exchange.rawValue] = information
      userInformationStore = store
      guard stagedInvestmentState == nil else { return }
      DispatchQueue.main.async { publishCurrentExchangeBalance() }
    }
  }

  /// 잔고를 읽고 변경하는 전체 구간을 주문과 같은 잠금에 포함한다.
  static func updateUserInformation(
    for exchange: Exchange,
    transform: (inout MobitUserInformation) throws -> Void
  ) throws {
    try performAtomicInvestmentUpdate {
      guard var information = userInformation(for: exchange) else {
        throw InvestmentStateError.invalidStoredData
      }
      try transform(&information)
      guard information.userAvailableBalance.isFinite, information.userAvailableBalance >= 0 else {
        throw InvestmentStateError.invalidStoredData
      }
      updateUserInformation(information, for: exchange)
    }
  }

  static func publishCurrentExchangeBalance() {
    if Thread.isMainThread {
      userAvailableBalanceSubject.onNext(userInformation?.userAvailableBalance)
    } else {
      DispatchQueue.main.async { publishCurrentExchangeBalance() }
    }
  }

  // 이전 KLineChart 버전에서 저장한 선택만 복원한다.
  private struct LegacyChartSelection: Decodable {
    // 이전 설정의 키는 provider였다.
    let provider: TradingViewChartSettings.Provider?
  }

  static var tradingViewChartSettings: TradingViewChartSettings {
	get {
	  let defaults = UserDefaults.standard
	  guard let data = defaults.data(forKey: Keys.tradingViewChartSettings),
			var decodedData = try? JSONDecoder().decode(TradingViewChartSettings.self, from: data)
	  else {
		return .default
	  }
      if decodedData.chartProvider == nil {
        decodedData.chartProvider = try? JSONDecoder().decode(LegacyChartSelection.self, from: data).provider
      }
	  return decodedData
	}
	set {
	  let defaults = UserDefaults.standard
	  guard let encodedData = try? JSONEncoder().encode(newValue) else { return }
	  defaults.set(encodedData, forKey: Keys.tradingViewChartSettings)
	}
  }
  
  static var marketColorTheme: MarketColorTheme {
	get {
	  let defaults = UserDefaults.standard
	  guard let rawValue = defaults.string(forKey: Keys.marketColorTheme),
			let theme = MarketColorTheme(rawValue: rawValue)
	  else {
		return .riseRedFallBlue
	  }
	  return theme
	}
	set {
	  let defaults = UserDefaults.standard
	  defaults.set(newValue.rawValue, forKey: Keys.marketColorTheme)
	}
  }

  // 시세 리스트 셀 배경 색상 틴트 표시 여부 (기본 OFF)
  static var marketCellTintEnabled: Bool {
	get {
	  let defaults = UserDefaults.standard
	  if defaults.object(forKey: Keys.marketCellTintEnabled) == nil {
		return false
	  }
	  return defaults.bool(forKey: Keys.marketCellTintEnabled)
	}
	set {
	  UserDefaults.standard.set(newValue, forKey: Keys.marketCellTintEnabled)
	}
  }

  static var appTheme: AppTheme {
	get {
	  let defaults = UserDefaults.standard
	  guard let rawValue = defaults.string(forKey: Keys.appTheme),
			let theme = AppTheme(rawValue: rawValue)
	  else {
		return .system
	  }
	  return theme
	}
	set {
	  UserDefaults.standard.set(newValue.rawValue, forKey: Keys.appTheme)
	}
  }

  @discardableResult
  static func seedInitialUserInformationIfNeeded(initialBalance: Double = TradingFundingPolicy.initialKRWBalance) -> Bool {
    synchronized {
      guard isFirstLaunch, initialBalance.isFinite, initialBalance > 0 else { return false }
      let defaults = UserDefaults.standard
      let hasExistingInvestment = [
        Keys.userInformation, Keys.userInformationByExchange, Keys.userCryptoList,
        Keys.userTransactionList, Keys.userValidTransactionList, Keys.userPNLHistory,
        Keys.pendingInvestmentState
      ].contains { defaults.object(forKey: $0) != nil }
      do {
        return try performAtomicInvestmentUpdate {
          if !hasExistingInvestment {
            updateUserInformation(
              MobitUserInformation(userAvailableBalance: initialBalance),
              for: TradingRules.Funding.initialGrantAccount.exchange
            )
          }
          stagedInvestmentState?.initialGrantCompleted = true
          return !hasExistingInvestment
        }
      } catch {
        // 손상 기록을 신규 설치로 간주해 초기 자금으로 덮어쓰지 않는다.
        return false
      }
    }
  }

  @discardableResult
  static func resetInvestmentData(availableBalance: Double = TradingRules.Funding.unfundedAccountBalance) -> Bool {
	synchronized {
      guard availableBalance.isFinite, availableBalance >= 0, stagedInvestmentState == nil,
            recoverPendingInvestmentStateIfNeeded(), let claims = storedAdRewardClaims() else { return false }
	  // 초기화도 주문과 같은 잠금·스냅샷 경로를 사용해 동시 체결과 섞이지 않게 한다.
	  var store: [String: MobitUserInformation] = [:]
	  for exchange in Exchange.allCases {
		store[exchange.rawValue] = MobitUserInformation(userAvailableBalance: TradingRules.Funding.unfundedAccountBalance)
	  }
	  store[ExchangeSelectionStore.currentExchange.rawValue] = MobitUserInformation(
		userAvailableBalance: availableBalance
	  )
	  let state = InvestmentState(
		cryptoList: [],
		transactionList: [],
		validTransactionList: [],
		pnlHistory: [],
		informationByExchange: store,
        initialGrantCompleted: true,
        adRewardClaims: claims
	  )
	  guard (try? persistInvestmentState(state)) != nil else { return false }
	  stagedInvestmentState = nil
	  publishInvestmentState()
      return true
	}
  }

  static func resetInvestmentData(for exchange: Exchange) throws {
    guard TradingRules.isDomesticExchange(exchange) else { throw InvestmentStateError.invalidStoredData }
    try performAtomicInvestmentUpdate {
      // 다른 거래소와 광고 지급 기록을 보존한 채 선택한 현물 계좌만 비운다.
      guard var state = stagedInvestmentState else { throw InvestmentStateError.invalidStoredData }
      state.cryptoList.removeAll { $0.staticData.exchange == exchange }
      state.transactionList.removeAll { $0.exchange == exchange }
      state.validTransactionList.removeAll { $0.exchange == exchange }
      state.pnlHistory.removeAll { $0.exchange == exchange }
      state.informationByExchange[exchange.rawValue] = MobitUserInformation(
        userAvailableBalance: TradingRules.Funding.unfundedAccountBalance
      )
      state.initialGrantCompleted = true
      stagedInvestmentState = state
    }
  }

  static func isFavorite(pairID: ExchangePairID) -> Bool {
    userFavoritePairs.contains { $0.pairID == pairID }
  }

  static func addFavorite(displayMarket: String, exchange: Exchange) {
    let favorite = FavoritePair(displayMarket: displayMarket, exchange: exchange)
    guard !isFavorite(pairID: favorite.pairID) else { return }
    userFavoritePairs.append(favorite)
  }

  static func removeFavorite(displayMarket: String, exchange: Exchange) {
    let pairID = ExchangeMarketCodeConverter.pairID(
      fromDisplayMarket: displayMarket,
      exchange: exchange
    )
    userFavoritePairs.removeAll { $0.pairID == pairID }
  }
}
