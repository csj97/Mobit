import Foundation
import RxSwift

/// 거래 화면에서 선택한 한 종목의 표시 데이터만 로컬 차트로 보낸다.
struct TradeChartPortfolio {
  struct Execution: Encodable, Equatable {
    // 봉 시작 시각과 비교할 UTC 밀리초다.
    let time: Int64
    // 매수와 매도를 한 봉에서도 별도로 묶는다.
    let buy: Bool
    // 차트가 같은 봉의 체결을 수량 가중 평균할 때 원본을 사용한다.
    let fillPrice: Double
    // 표시용으로 반올림하기 전의 체결 수량이다.
    let fillQuantity: Double
    // 체결 상세에서 앱과 동일한 자릿수를 사용한다.
    let price: String
    // 분할 체결 건마다 수량을 보존한다.
    let quantity: String
  }

  struct Level: Encodable, Equatable {
    // 좌표 계산에는 절삭 전 가격을 사용한다.
    let value: Decimal
    // 축에 표시할 가격은 앱 공통 규칙을 적용한다.
    let text: String

    init(_ price: Decimal) {
      value = price
      text = TradingNumberFormat.string(price)
    }
  }

  struct Position: Encodable, Equatable {
    // 현물 평단 또는 선물 평균 진입가다.
    let entry: Level
    // 청산 기준가가 있는 선물에만 표시한다.
    var liquidation: Level?
    // 선물 방향과 레버리지를 진입가에 붙인다.
    var side: String?
    // 번역된 표시 문구와 무관하게 주문 방향으로 진입가 색을 정한다.
    var direction: FuturesSide?
    // 전량 종료 전 남은 수량이다.
    let quantity: String
    // 시세 검증 중에는 손익을 비워 둔다.
    var pnl: String?
    // 현물은 수익률, 선물은 증거금 기준 ROE다.
    var rate: String?
  }

  // 체결 목록은 원장이 바뀔 때만 갱신하고 시세 갱신과 분리한다.
  let executions: Observable<[Execution]>?
  // 전량 매도 및 포지션 종료는 nil로 전달한다.
  let position: Observable<Position?>
  // 현물 계좌는 거래 이력이 없어도 빈 목록을 발행한다.
  var isFutures: Bool { executions == nil }

  // 웹 차트도 앱의 표시 언어와 주문 화면 용어를 사용한다.
  static var labels: [String: String] {
    [
      "display": "chart_trade_display", "buy": "chart_buy", "sell": "chart_sell",
      "average": "chart_average", "entry": "futures_entry", "liquidation": "chart_liquidation",
      "pnl": "chart_pnl", "rate": "investment_return_rate", "roe": "investment_roe",
      "quantity": "chart_quantity", "close": "settings_close", "price": "futures_history_price",
      "filled": "futures_history_quantity"
    ].mapValues(FuturesText.text)
  }
}

extension TradeChartPortfolio {
  init(reactor: TradeReactor, futures: FuturesAccountReactor?) {
    if let futures {
      // 주문 화면과 동일한 계좌의 활성 포지션과 검증된 평가 시세만 사용한다.
      let instrument = reactor.analyticsInstrument(for: .perpetual)
      executions = nil
      position = futures.state
        .observe(on: MainScheduler.instance)
        .map { [weak futures] state in
          guard let futures, !state.loadFailed, state.dataFailure?.hold != .storageFailed,
                let current = futures.position(for: instrument) else { return nil }
          return Self.futuresPosition(current, quotes: futures.valuationQuotes)
        }
      return
    }

    // 거래소와 결제 통화가 다른 동일 심볼을 구분한다.
    let pair = ExchangeMarketCodeConverter.pairID(
      fromDisplayMarket: reactor.selectCrypto.market,
      exchange: reactor.exchange
    )
    // 숨겨진 동안의 주문까지 반영하도록 차트가 열릴 때 원장을 다시 읽는다.
    let holdings = Observable.deferred {
      UserDataManager.userCryptoListObservable.skip(1).startWith(UserDataManager.userCryptoList)
    }.share(replay: 1, scope: .whileConnected)
    executions = holdings
      .observe(on: SerialDispatchQueueScheduler(qos: .userInitiated))
      .map { _ in Self.executions(UserDataManager.userTransactionList ?? [], pair: pair) }
    // 실시간 시세마다 전체 보유 목록을 디코딩하지 않는다.
    let holding = holdings.map { list in
      list?.first { $0.staticData.exchangePairID == pair }?.staticData
    }
    // 시세는 상세 화면에서 이미 구독 중인 소켓을 공유한다.
    let prices = reactor.state.map { [initial = reactor.selectCrypto.tradePrice] state in
      state.cryptoCellInfo?.tradePrice ?? state.initialTickerInfo?.tradePrice ?? initial
    }.distinctUntilChanged()
    position = Observable.combineLatest(holding, prices, resultSelector: Self.spotPosition)
  }

  static func executions(_ records: [TransactionInfo], pair: ExchangePairID) -> [Execution] {
    // 구버전에서 문자열만 저장한 체결은 기존 표시 시간대에 맞춰 복원한다.
    let legacy = DateFormatter()
    legacy.locale = Locale(identifier: "en_US_POSIX")
    legacy.timeZone = TimeZone(identifier: "Asia/Seoul")
    legacy.dateFormat = "yyyy.MM.dd HH:mm"
    return records.compactMap { record -> Execution? in
      guard record.recordType == .userOrder, record.exchangePairID == pair,
            record.executedPrice.isFinite, record.executedPrice > 0,
            record.executedQuantity.isFinite, record.executedQuantity > 0,
            let time = record.executedTimestamp ?? legacy.date(from: record.executedDate).map(TradeTimestampFormatter.timestamp),
            time > 0 else { return nil }
      return Execution(
        time: time,
        buy: record.orderType == .bid,
        fillPrice: record.executedPrice,
        fillQuantity: record.executedQuantity,
        price: record.executedPrice.formatTradingValue(),
        quantity: record.executedQuantity.formatTradingValue()
      )
    }.sorted { $0.time < $1.time }
  }

  static func spotPosition(
    _ holding: CryptoTransactionDataModel.CryptoTransactionStaticData?,
    price: Double?
  ) -> Position? {
    guard let holding, holding.averageBuyPrice.isFinite, holding.averageBuyPrice > 0,
          holding.holdingQuantity.isFinite, holding.holdingQuantity > 0 else { return nil }
    // 현재가가 아직 없어도 평단과 수량은 남긴다.
    var result = Position(
      entry: Level(PortfolioCalculator.decimal(holding.averageBuyPrice)),
      quantity: holding.holdingQuantity.formatTradingValue()
    )
    guard let price, price.isFinite, price > 0 else { return result }
    result.pnl = PortfolioCalculator.evaluationProfitLoss(
      currentPrice: price,
      holdingQuantity: holding.holdingQuantity,
      averageBuyPrice: holding.averageBuyPrice
    ).formatTradingValue()
    // 현물 수익률은 투자 화면의 내림 정책을 사용한다.
    let rate = PortfolioCalculator.profitRate(currentPrice: price, averageBuyPrice: holding.averageBuyPrice)
    result.rate = "\(rate)%"
    return result
  }

  static func futuresPosition(
    _ position: FuturesPosition,
    quotes: [TradingInstrumentID: FuturesMarkQuote]
  ) -> Position? {
    do {
      // 시세가 없는 경우에도 주문 화면과 같은 진입가와 청산 기준을 유지한다.
      let valuation = try FuturesText.valuation(position, quotes: quotes)
      return Position(
        entry: Level(try position.averageEntryPrice),
        liquidation: try FuturesCalculator.estimatedLiquidationPrice(position).map(Level.init),
        side: "\(FuturesText.side(position.order.side)) \(position.order.leverage)×",
        direction: position.order.side,
        quantity: FuturesText.number(position.quantity),
        pnl: try valuation.map { FuturesText.number(try $0.displayedPnL) },
        rate: valuation.map { "\(FuturesText.number($0.displayedROEPercent, digits: 2))%" }
      )
    } catch {
      Log.error("Chart position unavailable")
      return nil
    }
  }
}
