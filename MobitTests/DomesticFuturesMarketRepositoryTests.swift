import XCTest
import Moya
import RxSwift
@testable import Mobit

final class DomesticFuturesMarketRepositoryTests: XCTestCase {
  private let base: Int64 = 1_780_272_000_000
  private func instrument(_ exchange: Exchange = .upbit) -> TradingInstrumentID {
    .init(exchange: exchange, product: .perpetual, rawSymbol: "KRW-BTC", settlementCurrency: .krw)
  }
  private func text(_ time: Int64, format: String = "yyyy-MM-dd'T'HH:mm:ss") -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = format
    return formatter.string(from: Date(timeIntervalSince1970: Double(time) / 1000))
  }
  private func candle(_ time: Int64, close: Int = 100, seconds: Bool = false) -> String {
    "{\"market\":\"KRW-BTC\",\"candle_date_time_utc\":\"\(text(time))\",\"opening_price\":100,\"high_price\":120,\"low_price\":80,\"trade_price\":\(close)\(seconds ? "" : ",\"unit\":1")}"
  }
  private func repository(status: Int = 200, serverTime: Int64? = nil,
                          stub: @escaping (DomesticFuturesNetworkService) -> StubBehavior = MoyaProvider.immediatelyStub,
                          body: @escaping (DomesticFuturesNetworkService) -> String) -> DomesticFuturesMarketRepository {
    let time = serverTime ?? base + 40_000_000
    let header = text(time, format: "EEE, dd MMM yyyy HH:mm:ss 'GMT'")
    let provider = MoyaProvider<DomesticFuturesNetworkService>(endpointClosure: { target in
      let url = target.baseURL.appendingPathComponent(target.path)
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Date": header])!
      return Endpoint(url: url.absoluteString, sampleResponseClosure: { .response(response, Data(body(target).utf8)) },
        method: target.method, task: target.task, httpHeaderFields: target.headers)
    }, stubClosure: stub)
    // 모의 응답도 운영과 같은 동시 요청 수를 사용한다.
    let requestQueue = DomesticFuturesRequestQueue(interval: .milliseconds(0))
    return DomesticFuturesMarketRepository(
      provider: provider,
      now: { Date(timeIntervalSince1970: Double(time) / 1000) },
      requestQueue: { _ in requestQueue }
    )
  }
  private func value<T>(_ single: Single<T>) throws -> T {
    let finished = expectation(description: "domestic request")
    var result: Result<T, Error>?
    let disposable = single.observe(on: MainScheduler.instance).subscribe(onSuccess: { result = .success($0); finished.fulfill() },
      onFailure: { result = .failure($0); finished.fulfill() })
    defer { disposable.dispose() }
    wait(for: [finished], timeout: 20)
    return try XCTUnwrap(result).get()
  }

  func testQueueSpacesStartsAndSkipsCancelledPendingRequest() {
    // 두 요청을 열어 둔 상태에서 남은 요청의 대기·취소·재개를 검증한다.
    let queue = DomesticFuturesRequestQueue(interval: .milliseconds(30))
    // 첫 두 요청의 시작 시각은 같은 직렬 큐에서 기록한다.
    var starts: [DispatchTime] = []
    // 응답 없이도 두 번째 요청까지 시작되어야 한다.
    let firstTwo = expectation(description: "two concurrent requests")
    firstTwo.expectedFulfillmentCount = 2
    // 취소로 슬롯이 비었을 때 다음 작업이 시작되는지 확인한다.
    let resumed = expectation(description: "next non-cancelled request")
    // 대기 중 세 번째 요청이 취소될 때 실제 통신을 시작하면 실패한다.
    let jobs = (0..<4).map { index in
      queue.perform { () -> Single<Void> in
        starts.append(.now())
        if index < 2 { firstTwo.fulfill() }
        if index == 2 { XCTFail("Cancelled request started") }
        if index == 3 { resumed.fulfill() }
        return .never()
      }.subscribe()
    }
    defer { jobs.forEach { $0.dispose() } }
    wait(for: [firstTwo], timeout: 2)
    jobs[2].dispose()
    jobs[0].dispose()
    wait(for: [resumed], timeout: 2)
    XCTAssertEqual(starts.count, 3)
    for (first, next) in zip(starts, starts.dropFirst()) {
      XCTAssertGreaterThanOrEqual(next.uptimeNanoseconds - first.uptimeNanoseconds, 30_000_000)
    }
  }

  func testExchangeTimeAndParameterNamesAreSeparated() throws {
    for exchange in [Exchange.upbit, .bithumb] {
      let target = DomesticFuturesNetworkService(exchange: exchange, market: "KRW-BTC", query: .candles(seconds: false, to: base, count: 200))
      guard case .requestParameters(let params, _) = target.task else { return XCTFail("Missing parameters") }
      let to = try XCTUnwrap(params["to"] as? String)
      XCTAssertEqual(to, exchange == .upbit ? text(base) + "Z" : text(base + 9 * 3_600_000))
      let trades = DomesticFuturesNetworkService(exchange: exchange, market: "KRW-BTC", query: .trades(to: "123456", daysAgo: 3, cursor: "999"))
      guard case .requestParameters(let tradeParams, _) = trades.task else { return XCTFail("Missing parameters") }
      XCTAssertEqual(tradeParams[exchange == .upbit ? "days_ago" : "daysAgo"] as? Int, 3)
      XCTAssertEqual(tradeParams["cursor"] as? String, "999")
    }
  }

  func testTickerDecimalAndFailures() throws {
    for exchange in [Exchange.upbit, .bithumb] {
      let repo = repository { _ in "[{\"market\":\"KRW-BTC\",\"trade_price\":123.123456789123,\"timestamp\":\(self.base)}]" }
      XCTAssertEqual(try value(repo.markQuote(instrument(exchange))).price, Decimal(string: "123.123456789123"))
    }
    for body in ["[]", "null", "{}", "[{\"market\":\"KRW-BTC\",\"trade_price\":null,\"timestamp\":1}]",
      "[{\"market\":\"KRW-ETH\",\"trade_price\":100,\"timestamp\":1}]",
      "[{\"market\":\"KRW-BTC\",\"trade_price\":0,\"timestamp\":1}]"] {
      XCTAssertThrowsError(try value(repository { _ in body }.markQuote(instrument())))
    }
    for status in [429, 500] {
      XCTAssertThrowsError(try value(repository(status: status) { _ in "[]" }.markQuote(instrument()))) {
        XCTAssertEqual($0 as? FuturesMarketDataError, .httpStatus(status))
      }
    }
  }

  func testSparseMinutesUseAnchorAndCarryPreviousClose() throws {
    for exchange in [Exchange.upbit, .bithumb] {
      let repo = repository { _ in "[\(self.candle(self.base + 60_000, close: 110)),\(self.candle(self.base - 60_000, close: 90))]" }
      let values = try value(repo.markCandles(instrument(exchange), start: base, endExclusive: base + 180_000)).values
      XCTAssertEqual(values.map(\.close), [90, 110, 110])
      XCTAssertEqual(values.map(\.low), [90, 80, 110])
      XCTAssertEqual(values.map(\.openTime), [base, base + 60_000, base + 120_000])
    }
  }

  func testBithumbTickerNormalizesOnlyProvenKSTOffset() throws {
    // API 응답의 UTC 체결 시각과 비교할 밀리초 원본이다.
    let timestamp = base + 39_123
    // 빗썸이 UTC 체결 일시에 더해 반환하는 KST 오프셋이다.
    let offset: Int64 = 9 * 60 * 60 * 1000
    for exchange in [Exchange.upbit, .bithumb] {
      for shift in [Int64(0), offset, Int64(1000)] {
        // 실제 시계 오류는 보정하지 않고 시각 검증에 그대로 전달한다.
        let repo = repository { _ in
          "[{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(timestamp + shift),"
            + "\"trade_timestamp\":\(timestamp + shift),\"trade_date\":\"\(self.text(timestamp, format: "yyyyMMdd"))\","
            + "\"trade_time\":\"\(self.text(timestamp, format: "HHmmss"))\"}]"
        }
        XCTAssertEqual(
          try value(repo.markQuote(instrument(exchange))).timestamp,
          exchange == .bithumb && shift == offset ? timestamp : timestamp + shift
        )
      }
    }
    // UTC 일시가 깨진 응답은 신뢰할 수 없어 원본 시각을 유지한다.
    let invalid = repository { _ in
      "[{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(timestamp + offset),"
        + "\"trade_timestamp\":\(timestamp + offset),\"trade_date\":\"20261399\",\"trade_time\":\"256199\"}]"
    }
    XCTAssertEqual(try value(invalid.markQuote(instrument(.bithumb))).timestamp, timestamp + offset)
  }

  private func legacyHolding(_ market: String, exchange: Exchange) -> CryptoTransactionDataModel {
    return CryptoTransactionDataModel(
      staticData: .init(
        exchange: exchange,
        marketName: market,
        cryptoName: nil,
        holdingQuantity: 1,
        averageBuyPrice: 1,
        buyAmount: 1
      ),
      dynamicData: .init(
        exchange: exchange,
        marketName: market,
        profitRate: 0,
        evaluationProfitLoss: 0,
        evaluationPrice: 1
      )
    )
  }

  private func settlementUseCase(
    response: @escaping (Exchange, String) -> (Int, String)
  ) -> MainUseCase {
    // 요청에 실린 거래소와 마켓으로 응답을 선택해 실제 어댑터와 디코더를 거친다.
    let provider = MoyaProvider<MultiTarget>(
      endpointClosure: { target in
        return Endpoint(
          url: target.baseURL.absoluteString,
          sampleResponseClosure: {
            guard case let .requestParameters(parameters, _) = target.task,
                  let market = parameters["markets"] as? String else { return .networkResponse(400, Data()) }
            // 같은 마켓이라도 거래소마다 독립된 응답을 돌려준다.
            let exchange: Exchange = target.target is BithumbMainNetworkService ? .bithumb : .upbit
            // 성공·실패·비정상 본문 모두 HTTP 경로로 전달한다.
            let (status, body) = response(exchange, market)
            return .networkResponse(status, Data(body.utf8))
          },
          method: target.method,
          task: target.task,
          httpHeaderFields: target.headers
        )
      },
      stubClosure: MoyaProvider.immediatelyStub
    )
    return MainUseCase(mainRepository: MainRepository(provider: provider))
  }

  func testLegacyBTCQuotesUseProvenBithumbTradeTimeAndKeepExchangesSeparate() throws {
    // 자정 경계를 넘어가는 9시간 차이와 원래 밀리초를 함께 검증한다.
    let tradeTime = base + 22 * 60 * 60 * 1000 + 123
    // 체결 시각과 현재가 응답 생성 시각을 서로 다르게 내려준다.
    let offset: Int64 = 9 * 60 * 60 * 1000
    // 검증 가능한 UTC 체결 일시가 있는 두 거래소의 실제 형식이다.
    let useCase = settlementUseCase { exchange, _ in
      // 두 거래소 모두 9시간 차이 나는 원본을 보내도 빗썸만 보정해야 한다.
      let row = """
        {"market":"BTC-ETH","trade_price":\(exchange == .upbit ? 3 : 7),"change":"EVEN",
        "trade_date":"\(self.text(tradeTime, format: "yyyyMMdd"))","trade_time":"\(self.text(tradeTime, format: "HHmmss"))",
        "trade_timestamp":\(tradeTime + offset),"timestamp":\(tradeTime + offset + 60_000)}
        """
      return (200, "[\(row)]")
    }
    // 화면 선택과 관계없이 같은 종목의 업비트·빗썸 시세를 따로 가져온다.
    let holdings = [legacyHolding("ETH/BTC", exchange: .upbit), legacyHolding("ETH/BTC", exchange: .bithumb)]
    // 확인 버튼에서 호출하는 UseCase의 최종 결과를 확인한다.
    let quotes = try value(useCase.fetchLegacyBTCSettlementQuotes(holdings: holdings).asSingle())
    XCTAssertEqual(quotes.count, 2)
    XCTAssertEqual(quotes[holdings[0].staticData.exchangePairID]?.price, 3)
    XCTAssertEqual(quotes[holdings[0].staticData.exchangePairID]?.tradeTimestamp, tradeTime + offset)
    XCTAssertEqual(quotes[holdings[1].staticData.exchangePairID]?.price, 7)
    XCTAssertEqual(quotes[holdings[1].staticData.exchangePairID]?.tradeTimestamp, tradeTime)
  }

  func testLegacyBTCBithumbRequiresMatchingUTCOrProvenOffset() throws {
    // 같은 밀리초 값을 반환해도 UTC 날짜가 유효한 종목만 정산 시세가 된다.
    let timestamp = base + 123
    // 한 종목의 UTC 데이터 오류가 같은 거래소의 정상 UTC 체결을 막지 않아야 한다.
    let useCase = settlementUseCase { _, market in
      // 잘못된 날짜와 일치하지 않는 시각을 각각 거부해야 한다.
      let date = market == "BTC-XRP" ? "20260231" : self.text(timestamp, format: "yyyyMMdd")
      // UTC와 정확히 맞지도 9시간 차이도 아닌 응답을 만든다.
      let raw = market == "BTC-SOL" ? timestamp + 1_000 : timestamp
      return (200, """
        [{"market":"\(market)","trade_price":2,"trade_timestamp":\(raw),"trade_date":"\(date)",
          "trade_time":"\(self.text(timestamp, format: "HHmmss"))","timestamp":\(timestamp)}]
        """)
    }
    // 세 종목의 단일 요청이 서로 독립적으로 검증되는지 비교한다.
    let holdings = ["ETH/BTC", "XRP/BTC", "SOL/BTC"].map { legacyHolding($0, exchange: .bithumb) }
    // 정상 UTC는 원래의 밀리초 그대로 남아야 한다.
    let quotes = try value(useCase.fetchLegacyBTCSettlementQuotes(holdings: holdings).asSingle())
    XCTAssertEqual(quotes.count, 1)
    XCTAssertEqual(quotes[holdings[0].staticData.exchangePairID]?.tradeTimestamp, timestamp)
  }

  func testLegacyBTCQuotesIsolateMissingMalformedAndDuplicateMarkets() throws {
    // 종목이 중복 저장되어도 정상 종목 API는 한 번만 호출해야 한다.
    var successfulRequests = 0
    // 정상 시세와 같은 거래소의 오류, 다른 거래소의 장애를 함께 재현한다.
    let useCase = settlementUseCase { exchange, market in
      guard exchange == .upbit else { return (503, "{}") }
      // 반환 종목·중복 여부가 모호한 응답을 가격으로 채택하지 않아야 한다.
      let row = #"{"market":"\#(market)","trade_price":3,"change":"EVEN","trade_timestamp":123,"timestamp":124}"#
      switch market {
      case "BTC-ETH":
        successfulRequests += 1
        return (200, "[\(row)]")
      case "BTC-SOL": return (404, "{}")
      case "BTC-XRP": return (200, "[\(row),\(row)]")
      case "BTC-ADA": return (200, "[\(row.replacingOccurrences(of: "BTC-ADA", with: "BTC-ETH"))]")
      default: return (200, "{}")
      }
    }
    // 거래소·마켓별로 실패한 항목을 제외해도 ETH 보유분의 시세는 남는다.
    var holdings = ["ETH/BTC", "SOL/BTC", "XRP/BTC", "ADA/BTC", "NEO/BTC"].map { legacyHolding($0, exchange: .upbit) }
    holdings.append(holdings[0])
    holdings.append(legacyHolding("ETH/BTC", exchange: .bithumb))
    // 유효 종목만 반환되어 이후 정산에서 실패분을 보존할 수 있다.
    let quotes = try value(useCase.fetchLegacyBTCSettlementQuotes(holdings: holdings).asSingle())
    XCTAssertEqual(successfulRequests, 1)
    XCTAssertEqual(quotes.count, 1)
    XCTAssertEqual(quotes[holdings[0].staticData.exchangePairID]?.price, 3)
    XCTAssertEqual(quotes[holdings[0].staticData.exchangePairID]?.tradeTimestamp, 123)
    XCTAssertTrue(try value(useCase.fetchLegacyBTCSettlementQuotes(holdings: []).asSingle()).isEmpty)
  }

  func testBithumbIdleTickerCompletesHistoryThroughResponseTimeAndClosesPosition() throws {
    // 과거 검증과 종료 저장을 분리된 임시 계좌에서 확인한다.
    let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("accounts.json")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
    // 검증 전후의 포지션·잔액·정산 내역을 확인할 저장소다.
    let store = LocalFuturesAccountRepository(fileURL: fileURL)
    // UTC 체결 이력과 비교할 현재 시점이다.
    let now = Date(timeIntervalSince1970: Double(base + 40_000) / 1000)
    // 최초 진입한 초의 내부 경계까지 체결 이력으로 검증한다.
    let order = domesticFuturesOrder(exchange: .bithumb, margin: 100, price: 100, date: now.addingTimeInterval(-5.877))
    try store.applyAdvertisementReward(AdRewardClaim(account: order.account))
    try store.openTestPosition(order, expectedRevision: store.snapshot().revision)
    // 공개 API에서 확인한 9시간 차이의 ticker와 정상 UTC 체결 응답이다.
    let repo = repository(serverTime: base + 40_000) { target in
      switch target.query {
      case .ticker:
        return "[{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(self.base + 5_123 + 32_400_000),"
          + "\"trade_timestamp\":\(self.base + 5_123 + 32_400_000),\"trade_date\":\"\(self.text(self.base, format: "yyyyMMdd"))\","
          + "\"trade_time\":\"\(self.text(self.base + 5_000, format: "HHmmss"))\"}]"
      case .trades:
        return "[{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(self.base + 5_123),\"sequential_id\":1}]"
      case .candles:
        return "[\(self.candle(self.base - 60_000))]"
      }
    }
    // 마지막 체결이 오래됐어도 새 응답 시각까지 검증하며 체결 원본은 보존한다.
    let quote = try value(repo.markQuote(order.instrument))
    XCTAssertEqual(quote.timestamp, base + 5_123)
    XCTAssertEqual(quote.responseTimestamp, base + 40_000)
    // 실제 Repository 응답을 주문 준비 상태로 연결한다.
    let service = FuturesHistoryCheckService(store: { store }, provider: { _ in repo }, now: { now })
    // 비동기 과거 검증 완료를 기다린다.
    let finished = expectation(description: "Bithumb ticker allows historical verification")
    // 종료를 허용하기 전 과거 검증이 보류 없이 완료되는지 확인한다.
    let subscription = service.status.subscribe(onNext: { status in
      if case .finished(let results) = status, !results.isEmpty {
        XCTAssertNil(results[0].hold)
        XCTAssertEqual(results[0].verifiedThrough, self.base + 40_000)
        finished.fulfill()
      }
    })
    defer { subscription.dispose(); service.suspend() }
    service.refresh()
    wait(for: [finished], timeout: 3)
    // 검증을 마친 포지션을 기존 소켓 가격 고정 정책으로 종료한다.
    let useCase = FuturesTradingUseCase(store: { store }, historyCheck: service, now: { now })
    // 종료 버튼을 누른 순간의 UTC 체결 시각이다.
    let price = FuturesOrderPrice(quote: .init(instrument: order.instrument, price: 100, timestamp: base + 39_123), requestedAt: base + 40_000)
    // 종료 결과를 다시 읽어 중복 정산 없이 원금이 반환됐는지 확인한다.
    let saved = try value(useCase.close(requestID: UUID(), positionID: order.requestID, price: price))
    XCTAssertFalse(saved.isActive(saved.positions[0]))
    XCTAssertEqual(saved.closedPositions.count, 1)
    XCTAssertEqual(saved.accounts[0].availableBalance, 10_000_000)
  }

  func testEmptyMissingAnchorDuplicateAndInvalidCandleNeverBecomeSafeHistory() {
    for body in ["[]", "[\(candle(base))]", "[\(candle(base - 60_000)),\(candle(base - 60_000))]",
      "[\(candle(base - 60_000, close: 999))]", "[\(candle(base - 60_000).replacingOccurrences(of: "KRW-BTC", with: "KRW-ETH"))]"] {
      XCTAssertThrowsError(try value(repository { _ in body }.markCandles(instrument(), start: base, endExclusive: base + 60_000)))
    }
    XCTAssertThrowsError(try value(repository(serverTime: base + 59_000) { _ in "[\(self.candle(self.base - 60_000))]" }
      .markCandles(instrument(), start: base, endExclusive: base + 60_000)))
  }

  func testMinuteChunksCover499MinutesWithoutDroppingBoundaries() throws {
    let repo = repository { target in
      guard case .candles(_, let end, let count) = target.query else { return "[]" }
      XCTAssertEqual(count, 200)
      return "[" + (1...200).map { self.candle(end - Int64($0) * 60_000) }.joined(separator: ",") + "]"
    }
    let page = try value(repo.markCandles(instrument(), start: base, endExclusive: base + 499 * 60_000))
    XCTAssertEqual(page.values.count, 499)
    XCTAssertEqual(page.values.first?.openTime, base)
    XCTAssertEqual(page.values.last?.closeTime, base + 499 * 60_000 - 1)
    XCTAssertNil(page.nextStartTime)
  }

  func testSecondsAreUpbitOnlyAndRetentionIsNotAnEmptySuccess() throws {
    let repo = repository { _ in "[\(self.candle(self.base - 1000, seconds: true))]" }
    XCTAssertEqual(try value(repo.secondCandles(instrument(), start: base, endExclusive: base + 3000)).values.count, 3)
    XCTAssertThrowsError(try value(repo.secondCandles(instrument(.bithumb), start: base, endExclusive: base + 3000)))
    XCTAssertThrowsError(try value(repo.secondCandles(instrument(), start: base - 120 * 86_400_000, endExclusive: base - 120 * 86_400_000 + 1000)))
    XCTAssertThrowsError(try value(repo.secondCandles(instrument(), start: base + 1, endExclusive: base + 3000)))
  }

  func testDomesticAdapterFeedsLiquidationAndPersistsHistory() throws {
    let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("accounts.json")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
    let store = LocalFuturesAccountRepository(fileURL: fileURL)
    let order = domesticFuturesOrder(price: 100, date: Date(timeIntervalSince1970: Double(base) / 1000))
    try store.ensureAccount(order.account)
    try store.applyAdvertisementReward(AdRewardClaim(account: order.account))
    try store.openTestPosition(order, expectedRevision: store.snapshot().revision)
    let repo = repository(serverTime: base + 125_000) { target in
      switch target.query {
      case .ticker: return "[{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(self.base + 125_000)}]"
      case .candles: return "[\(self.candle(self.base)),\(self.candle(self.base - 60_000))]"
      case .trades: return "[]"
      }
    }
    let service = FuturesHistoryCheckService(store: { store }, provider: { _ in repo },
      now: { Date(timeIntervalSince1970: Double(self.base + 125_000) / 1000) })
    let finished = expectation(description: "domestic liquidation persisted")
    let subscription = service.status.subscribe(onNext: { status in
      if case .finished(let results) = status, !results.isEmpty {
        XCTAssertTrue(results[0].liquidated)
        XCTAssertNil(results[0].hold)
        finished.fulfill()
      }
    })
    defer { subscription.dispose(); service.suspend() }
    service.refresh()
    wait(for: [finished], timeout: 20)
    let snapshot = try store.snapshot()
    XCTAssertEqual(try snapshot.transactionHistory(for: order.account).count, 2)
    XCTAssertEqual(try snapshot.valuation(for: order.account, quotes: [:], now: order.executedAt).realizedPnL, -order.margin)
  }

  func testFullTradePageReturnsCursorWithoutClaimingCompleteCoverage() throws {
    let rows = (1...500).reversed().map { index in
      "{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(base + Int64(index)),\"sequential_id\":\(index)}"
    }.joined(separator: ",")
    let page = try value(repository { _ in "[\(rows)]" }.tradePage(instrument()))
    XCTAssertEqual(page.trades.count, 500)
    XCTAssertEqual(page.nextCursor, "1")
  }

  func testTradeCursorAndTimestampValidation() throws {
    let row = "{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(base),\"sequential_id\":123}"
    let repo = repository { _ in "[\(row)]" }
    let page = try value(repo.tradePage(instrument(), to: "123456", daysAgo: 1))
    XCTAssertEqual(page.trades.first?.id, "123")
    XCTAssertNil(page.nextCursor)
    XCTAssertThrowsError(try value(repo.tradePage(instrument(), cursor: "123")))
    XCTAssertThrowsError(try value(repo.tradePage(instrument(), daysAgo: 8)))
    XCTAssertThrowsError(try value(repo.tradePage(instrument(), to: "250000")))
    XCTAssertThrowsError(try value(repository { _ in "[\(row),\(row)]" }.tradePage(instrument())))
  }
  func testBoundaryTicksExcludePreEntryExtremesAndCoverEveryMillisecond() throws {
    let start = base + 34_123
    let row: (Int64, Int, Int) -> String = { time, price, id in
      "{\"market\":\"KRW-BTC\",\"trade_price\":\(price),\"timestamp\":\(time),\"sequential_id\":\(id)}"
    }
    let repo = repository { _ in
      "[\(row(self.base + 35_000, 95, 3)),\(row(self.base + 34_100, 100, 2)),\(row(self.base + 34_000, 1, 1))]"
    }
    let batch = try value(repo.boundaryHistory(instrument(), start: start, endExclusive: base + 36_000, initialEntry: true))
    XCTAssertTrue(batch.detailed)
    XCTAssertFalse(batch.entryCloseFallback)
    XCTAssertEqual(batch.candles.first?.openTime, start)
    XCTAssertEqual(batch.candles.last?.closeTime, base + 35_999)
    XCTAssertEqual(batch.candles.map(\.low).min(), 95)
    let position = try FuturesCalculator.open(domesticFuturesOrder(margin: 100, price: 100,
      date: Date(timeIntervalSince1970: Double(start) / 1000)))
    let result = try FuturesReplayCalculator.replay(batch, position: position, state: .initial(for: position),
      settledAt: Date(timeIntervalSince1970: Double(base + 36_000) / 1000))
    XCTAssertNil(result.state.liquidation)
  }

  func testEightDayMillisecondEntryUsesRemainingSecondsForBothLiquidationDirections() throws {
    let old = base - 8 * 86_400_000
    let start = old + 34_123
    for side in [FuturesSide.long, .short] {
      let repo = repository { target in
        guard case .candles(let seconds, _, _) = target.query else {
          XCTFail("Expired ticks must not be requested")
          return "[]"
        }
        XCTAssertTrue(seconds)
        return "[" + (33..<60).map { self.candle(old + Int64($0) * 1000, seconds: true) }.joined(separator: ",") + "]"
      }
      let batch = try value(repo.boundaryHistory(
        instrument(),
        start: start,
        endExclusive: old + 60_000,
        initialEntry: true
      ))
      XCTAssertEqual(batch.candles.count, 26)
      XCTAssertEqual(batch.candles[0].openTime, start)
      XCTAssertEqual(batch.candles[0].low, 100)
      XCTAssertEqual(batch.candles[0].high, 100)
      let position = try FuturesCalculator.open(domesticFuturesOrder(
        side: side,
        margin: 100,
        price: 100,
        date: Date(timeIntervalSince1970: Double(start) / 1000)
      ))
      let result = try FuturesReplayCalculator.replay(
        batch,
        position: position,
        state: .initial(for: position),
        settledAt: Date(timeIntervalSince1970: Double(base) / 1000)
      )
      XCTAssertEqual(result.state.liquidation?.intervalStart, old + 35_000)
      XCTAssertEqual(result.state.verifiedThrough, old + 36_000)
      XCTAssertEqual(result.state.entryCloseFallbacks, [.init(start: start, endExclusive: old + 35_000)])
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("accounts.json")
      defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
      let store = LocalFuturesAccountRepository(fileURL: url)
      try store.applyAdvertisementReward(AdRewardClaim(account: position.order.account))
      try store.openTestPosition(position.order, expectedRevision: store.snapshot().revision)
      let saved = try store.checkHistoryAndSettle(
        positionID: position.id,
        expectedRevision: store.snapshot().revision,
        batch: batch,
        settledAt: Date(timeIntervalSince1970: Double(base) / 1000)
      )
      XCTAssertEqual(saved.state, result.state)
      let reopened = try LocalFuturesAccountRepository(fileURL: url).snapshot()
      XCTAssertEqual(reopened.historyCheckStates.first, result.state)
      XCTAssertFalse(reopened.isActive(position))
      XCTAssertEqual(reopened.positions.first?.order.executedAt, position.order.executedAt)
      let record = try XCTUnwrap(reopened.transactionHistory(for: position.order.account).last)
      XCTAssertEqual(record.kind, .liquidation)
      XCTAssertEqual(record.intervalStart, old + 35_000)
      let assets = try reopened.valuation(for: position.order.account, quotes: [:], now: Date())
      XCTAssertEqual(assets.realizedPnL, -100)
      XCTAssertEqual(assets.availableBalance, 9_999_900)
      XCTAssertEqual(assets.totalEquity, 9_999_900)
    }
  }

  func testEightDayEntryFallbackExcludesPreEntryExtremeAndPersistsOnlyPartialSecond() throws {
    let old = base - 8 * 86_400_000
    let start = old + 34_123
    let repo = repository { _ in
      "[" + (33..<60).map { second in
        let row = self.candle(old + Int64(second) * 1000, seconds: true)
        return second == 34 ? row : row.replacingOccurrences(of: "\"high_price\":120", with: "\"high_price\":100").replacingOccurrences(of: "\"low_price\":80", with: "\"low_price\":100")
      }.joined(separator: ",") + "]"
    }
    let batch = try value(repo.boundaryHistory(
      instrument(),
      start: start,
      endExclusive: old + 60_000,
      initialEntry: true
    ))
    let position = try FuturesCalculator.open(domesticFuturesOrder(
      margin: 100,
      price: 100,
      date: Date(timeIntervalSince1970: Double(start) / 1000)
    ))
    let result = try FuturesReplayCalculator.replay(
      batch,
      position: position,
      state: .initial(for: position),
      settledAt: Date(timeIntervalSince1970: Double(base) / 1000)
    )
    XCTAssertNil(result.state.liquidation)
    XCTAssertEqual(result.state.verifiedThrough, old + 60_000)
    XCTAssertEqual(result.state.entryCloseFallbacks, [.init(start: start, endExclusive: old + 35_000)])
    try FuturesReplayCalculator.validate(result.state, position: position)
    XCTAssertThrowsError(try value(repo.boundaryHistory(
      instrument(),
      start: start,
      endExclusive: old + 60_000,
      initialEntry: false
    )))
    for status in [429, 500] {
      XCTAssertThrowsError(try value(repository(status: status) { _ in "[]" }.boundaryHistory(
        instrument(),
        start: start,
        endExclusive: old + 60_000,
        initialEntry: true
      ))) {
        XCTAssertEqual($0 as? FuturesMarketDataError, .httpStatus(status))
      }
    }
  }

  func testExpiredEntryBoundaryUsesAuditableCloseOnlyAndErrorsNeverFallback() throws {
    let old = base - 120 * 86_400_000
    let repo = repository { target in
      guard case .candles(let seconds, _, _) = target.query else { return "[]" }
      XCTAssertFalse(seconds)
      return "[\(self.candle(old)),\(self.candle(old - 60_000))]"
    }
    let batch = try value(repo.boundaryHistory(instrument(), start: old + 34_123, endExclusive: old + 60_000, initialEntry: true))
    XCTAssertTrue(batch.entryCloseFallback)
    XCTAssertEqual(batch.candles[0].low, 100)
    XCTAssertThrowsError(try value(repo.boundaryHistory(instrument(), start: old + 34_123, endExclusive: old + 60_000, initialEntry: false)))
    let position = try FuturesCalculator.open(domesticFuturesOrder(margin: 100, price: 100,
      date: Date(timeIntervalSince1970: Double(old + 34_123) / 1000)))
    let result = try FuturesReplayCalculator.replay(batch, position: position, state: .initial(for: position),
      settledAt: Date(timeIntervalSince1970: Double(base) / 1000))
    XCTAssertEqual(result.state.entryCloseFallbacks, [.init(start: old + 34_123, endExclusive: old + 60_000)])
    for status in [429, 500] {
      XCTAssertThrowsError(try value(repository(status: status) { _ in "[]" }.boundaryHistory(instrument(),
        start: base + 34_123, endExclusive: base + 60_000, initialEntry: true))) {
        XCTAssertEqual($0 as? FuturesMarketDataError, .httpStatus(status))
      }
    }
  }

  func testBithumbChunksCompleteOutOfOrderAndReplayInTimeOrder() throws {
    // 첫 요청을 늦춰 뒤의 고정 구간이 먼저 완료되도록 한다.
    let firstEnd = text(base + 9 * 3_600_000 + 5_000, format: "HHmmss")
    // 양쪽 응답에 있는 이전 체결은 각 구간의 시작 가격으로만 사용한다.
    let repo = repository(stub: { target in
      guard case .trades(let to, _, _) = target.query, to == firstEnd else { return .immediate }
      return .delayed(seconds: 0.15)
    }) { target in
      guard case .trades(let to, _, _) = target.query else { return "[]" }
      // 경계 앞 체결을 서로 다른 가격으로 구분한다.
      let row = to == firstEnd ? (self.base, 90) : (self.base + 4_999, 110)
      return "[{\"market\":\"KRW-BTC\",\"trade_price\":\(row.1),\"timestamp\":\(row.0),\"sequential_id\":1}]"
    }
    // 진입한 밀리초부터 마지막 밀리초까지 빠짐없이 이어져야 한다.
    let batch = try value(repo.boundaryHistory(
      instrument(.bithumb),
      start: base + 123,
      endExclusive: base + 9_000,
      initialEntry: true
    ))
    XCTAssertEqual(batch.candles.map(\.openTime), [base + 123, base + 5_000])
    XCTAssertEqual(batch.candles.map(\.closeTime), [base + 4_999, base + 8_999])
    XCTAssertEqual(batch.candles.map(\.close), [90, 110])
  }

  func testBithumbRepeatedCursorIDsRetainAllPriceExtremes() throws {
    let time = base + 34_500
    let rows = [100, 80, 95].map {
      "{\"market\":\"KRW-BTC\",\"trade_price\":\($0),\"timestamp\":\(time),\"sequential_id\":123}"
    }.joined(separator: ",")
    let anchor = "{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(base + 33_999),\"sequential_id\":122}"
    let repo = repository { _ in "[\(rows),\(anchor)]" }
    let batch = try value(repo.boundaryHistory(instrument(.bithumb), start: base + 34_000,
      endExclusive: base + 35_000, initialEntry: true))
    XCTAssertEqual(batch.candles.map(\.low).min(), 80)
    XCTAssertThrowsError(try value(repo.tradePage(instrument(.upbit))))
  }

  func testBithumbTruncatedSameMillisecondNeverClaimsCompleteHistory() throws {
    let row = "{\"market\":\"KRW-BTC\",\"trade_price\":100,\"timestamp\":\(base + 34_500),\"sequential_id\":123}"
    let repo = repository { _ in "[" + Array(repeating: row, count: 500).joined(separator: ",") + "]" }
    XCTAssertThrowsError(try value(repo.boundaryHistory(instrument(.bithumb), start: base + 34_000,
      endExclusive: base + 35_000, initialEntry: true)))
  }

  func testDetailReplayRejectsGapsAndArbitraryFallbackAndCatchesDipRecovery() throws {
    let position = try FuturesCalculator.open(domesticFuturesOrder(margin: 100, price: 100,
      date: Date(timeIntervalSince1970: Double(base + 34_123) / 1000)))
    let start = try FuturesHistoryCheckState.milliseconds(position.order.executedAt)
    let initial = try FuturesHistoryCheckState.initial(for: position)
    let candle = FuturesMarkCandle(openTime: start, closeTime: start + 999, open: 100, high: 100, low: 80, close: 100)
    let batch = FuturesReplayBatch(instrument: position.order.instrument, start: start, endExclusive: start + 1000,
      candles: [candle], funding: [], detailed: true)
    let date = Date(timeIntervalSince1970: Double(start + 1000) / 1000)
    XCTAssertNotNil(try FuturesReplayCalculator.replay(batch, position: position, state: initial, settledAt: date).state.liquidation)
    var gap = batch
    gap = .init(instrument: batch.instrument, start: start, endExclusive: start + 1001,
      candles: [candle], funding: [], detailed: true)
    XCTAssertThrowsError(try FuturesReplayCalculator.replay(gap, position: position, state: initial, settledAt: date.addingTimeInterval(1)))
    var invalidFallback = batch
    invalidFallback.entryCloseFallback = true
    XCTAssertThrowsError(try FuturesReplayCalculator.replay(invalidFallback, position: position, state: initial, settledAt: date))
  }

}
