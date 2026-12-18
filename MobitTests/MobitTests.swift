//
//  MobitTests.swift
//  MobitTests
//
//  Created by 조성재 on 7/10/24.
//

import XCTest
import UIKit
import WebKit
import RxSwift
@testable import Mobit

final class MobitTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // Any test you write for XCTest can be annotated as throws and async.
        // Mark your test throws to produce an unexpected failure when your test encounters an uncaught error.
        // Mark your test async to allow awaiting for asynchronous code to complete. Check the results with assertions afterwards.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

    func testChartFiltersExecutionsAndUsesRemainingSpotCost() throws {
        // 동명 종목에서도 지정 거래소의 사용자 주문만 전달한다.
        let pair = ExchangeMarketCodeConverter.pairID(fromDisplayMarket: "BTC/KRW", exchange: .bithumb)
        // 동일 체결에서 거래소만 변경해 분리 여부를 검사한다.
        var record = TransactionInfo(
            exchange: .bithumb,
            marketName: "BTC/KRW",
            orderType: .ask,
            executedTimestamp: 123,
            executedPrice: 1100,
            executedQuantity: 1,
            executedAmount: 1100
        )
        // 사용자 체결가가 공통 금액 표기로 전달되는지 확인한다.
        let trades = TradeChartPortfolio.executions([record], pair: pair)
        XCTAssertEqual(trades.first?.buy, false)
        XCTAssertEqual(trades.first?.price, "1,100")
        record.exchange = .upbit
        XCTAssertTrue(TradeChartPortfolio.executions([record], pair: pair).isEmpty)
        // 부분 매도 이후 잔여 수량에 대한 평가손익을 확인한다.
        let holding = CryptoTransactionDataModel.CryptoTransactionStaticData(
            exchange: .bithumb,
            marketName: "BTC/KRW",
            cryptoName: nil,
            holdingQuantity: 2,
            averageBuyPrice: 1000,
            buyAmount: 2000
        )
        // 남은 보유 수량으로 평단과 손익을 계산한다.
        let position = try XCTUnwrap(TradeChartPortfolio.spotPosition(holding, price: 1100))
        XCTAssertEqual(position.quantity, "2")
        XCTAssertEqual(position.entry.text, "1,000")
        XCTAssertEqual(position.pnl, "200")
        XCTAssertNil(TradeChartPortfolio.spotPosition(nil, price: 1100))
    }

    @MainActor
    func testFuturesChartUpdatesAndClearsOnCloseInWebKit() async throws {
        // 선물 차트로 처음 진입하는 경우를 다른 테스트와 분리한다.
        let tipKey = UserDataManager.Keys.hasSeenMobitChartTip
        // 차트 사용 이력은 검증 후 원래 값으로 복구한다.
        let previousTip = UserDefaults.standard.object(forKey: tipKey)
        UserDefaults.standard.removeObject(forKey: tipKey)
        defer { UserDefaults.standard.set(previousTip, forKey: tipKey) }
        // 다른 차트에서 저장한 거래량 설정을 건드리지 않는다.
        let indicatorKey = "klineChart.indicators.v1"
        // 기본 거래량 지표로 검증한 뒤 테스트 전 지표를 복원한다.
        let previousIndicators = UserDefaults.standard.object(forKey: indicatorKey)
        UserDefaults.standard.removeObject(forKey: indicatorKey)
        defer { UserDefaults.standard.set(previousIndicators, forKey: indicatorKey) }
        // 선물 표시 설정만 격리해 현물 설정과 독립적으로 검증한다.
        let key = "klineChart.visibility.futures.v1"
        // 시세 색상 설정이 없었던 경우도 원래 상태로 돌린다.
        let savedColors = UserDefaults.standard.object(forKey: UserDataManager.Keys.marketColorTheme)
        // 검증 뒤 기존 표시 옵션을 복원한다.
        let saved = UserDefaults.standard.object(forKey: key)
        // 테스트 중에만 KLineChart로 고정한다.
        let previous = UserDataManager.tradingViewChartSettings
        defer {
            UserDataManager.tradingViewChartSettings = previous
            UserDefaults.standard.set(saved, forKey: key)
            UserDefaults.standard.set(savedColors, forKey: UserDataManager.Keys.marketColorTheme)
        }
        UserDataManager.marketColorTheme = .riseRedFallBlue
        UserDataManager.tradingViewChartSettings.provider = .klineChart
        UserDefaults.standard.set(["pnl": true, "rate": true, "quantity": true], forKey: key)
        // 낮은 가격에서 이익이 나는 숏 포지션으로 방향과 청산선 위치를 확인한다.
        let order = domesticFuturesOrder(side: .short, margin: 100, price: 100)
        // 모의 거래 계산을 거친 실제 포지션 모델을 사용한다.
        let position = try FuturesCalculator.open(order)
        // 진입가보다 5% 내린 시세에서 수익률을 확인한다.
        let quote = FuturesMarkQuote(instrument: order.instrument, price: 95, timestamp: 65_000)
        // 차트가 가려진 동안 포지션 종료를 재현한다.
        let state = BehaviorSubject(value: TradeChartPortfolio.futuresPosition(position, quotes: [order.instrument: quote]))
        // 외부 시세 서버 없이 동일한 캔들을 제공한다.
        let view = TradeChartView.instanceFromNib(
            symbol: "BTC/KRW",
            exchange: .upbit,
            portfolio: .init(executions: nil, position: state)
        ) { _, before, _ in
            guard before == nil else { return [] }
            return (0..<80).map { index in
                TradeChartCandle(
                    timestamp: 1_760_000_000_000 + Int64(index) * 3_600_000,
                    open: 100,
                    high: 120,
                    low: 80,
                    close: 95,
                    volume: 1
                )
            }
        }
        // WebKit이 실제로 그려지는 장면에 연결해 좁은 화면의 지표 편집기를 확인한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 현물과 동일하게 화면에 연결하고 차트 너비만 제한한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 540)
        view.isHidden = true
        window.rootViewController?.view.addSubview(view)
        view.screenActive = true
        XCTAssertFalse(UserDefaults.standard.bool(forKey: tipKey))
        view.isHidden = false
        // 안내가 떠 있는 상태에서 닫기 동작을 검사한다.
        let tip = try checkChartTip(in: view, messageKey: "chart_tip_futures")
        // 안내를 닫을 때 간격 행과 웹뷰의 위치 및 크기가 그대로여야 한다.
        let interval = try XCTUnwrap(view.intervalButtons.first)
        // 설정 영역의 높이가 바뀌는 경우까지 확인한다.
        let intervalFrame = interval.convert(interval.bounds, to: view)
        // 웹뷰의 부모가 이동할 수 있어 전체 차트 좌표로 비교한다.
        let chartFrame = view.webView.convert(view.webView.bounds, to: view)
        // 설정 영역 밖으로 내려오는 닫기 버튼도 터치를 받아야 한다.
        let close = try XCTUnwrap(tip.subviews.compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(close.bounds.size, CGSize(width: 44, height: 44))
        XCTAssertTrue(view.hitTest(tip.convert(close.center, to: view), with: nil) === close)
        close.sendActions(for: .touchUpInside)
        view.layoutIfNeeded()
        XCTAssertTrue(tip.isHidden)
        XCTAssertEqual(intervalFrame, interval.convert(interval.bounds, to: view))
        XCTAssertEqual(chartFrame, view.webView.convert(view.webView.bounds, to: view))
        // 안내가 사라지면 같은 위치에서 기간을 바로 선택할 수 있다.
        let target = view.hitTest(CGPoint(x: intervalFrame.midX, y: intervalFrame.midY), with: nil)
        XCTAssertTrue(target === interval)
        // 같은 탭에서 화면이 갱신될 때는 닫은 안내를 다시 띄우지 않는다.
        view.screenActive = true
        XCTAssertTrue(tip.isHidden)
        view.isHidden = true
        view.isHidden = false
        XCTAssertTrue(UserDefaults.standard.bool(forKey: tipKey))
        XCTAssertTrue(tip.isHidden)
        try await waitForChart(in: view, expression: """
            document.querySelector('.trade-level.entry strong')?.textContent === '100' &&
            document.querySelector('.trade-level.liquidation strong')?.textContent === '110' &&
            document.querySelector('#trade-metrics').textContent.includes('50%') &&
            document.querySelector('#trade-metrics').textContent.includes('10 BTC') &&
            !document.querySelector('.trade-pin')
        """)
        try await checkEntryColor(in: view, hex: MarketColorPalette.fallColorHex)
        // 좁은 차트에서도 거래량 이동평균선을 모두 끄고 막대만 남길 수 있다.
        _ = try await view.webView.evaluateJavaScript("document.querySelector('.klinecharts-pro-period-bar .tools').click()")
        try await waitForChart(in: view, expression: "!!document.querySelector('[data-indicator=VOL]')")
        _ = try await view.webView.evaluateJavaScript("document.querySelector('[data-indicator=VOL]').click()")
        try await waitForChart(in: view, expression: """
            document.querySelector('#indicator-editor').open &&
            document.querySelector('#indicator-editor section').scrollWidth <= document.querySelector('#indicator-editor section').clientWidth
        """)
        try await attachIndicatorScreen(view, name: "indicator_vol")
        _ = try await view.webView.evaluateJavaScript("""
            document.querySelectorAll('#indicator-editor .line input[type=checkbox]:checked').forEach(input => input.click());
            document.querySelector('#indicator-editor [type=submit]').click();
            document.querySelector('.klinecharts-pro-modal .close-icon').dispatchEvent(new MouseEvent('click', {bubbles:true}));
            true
        """)
        try await waitForChart(in: view, expression: """
            [...chartEngine().getIndicatorByPaneId().values()].some(items =>
              items.get('VOL')?.figures.length === 1 && items.get('VOL').figures[0].type === 'bar')
        """)
        _ = try await view.webView.evaluateJavaScript("""
            document.querySelector('#trade-bar button').click();
            document.querySelector('[name=liquidation]').click();
            document.querySelector('[name=rate]').click();
            document.querySelector('#trade-dialog').close()
        """)
        try await waitForChart(in: view, expression: """
            !document.querySelector('.trade-level.liquidation') && !!document.querySelector('.trade-level.entry') &&
            !document.querySelector('#trade-metrics').textContent.includes('50%') &&
            document.querySelector('#trade-metrics').textContent.includes('50 KRW')
        """)
        // 같은 진입가에서 방향만 바뀌어도 손익과 무관하게 주문 방향을 따른다.
        for theme in [UserDataManager.MarketColorTheme.riseRedFallBlue, .riseGreenFallRed] {
            view.screenActive = false
            try await waitForChart(in: view, expression: "!settings.active")
            UserDataManager.marketColorTheme = theme
            view.screenActive = true
            for side in [FuturesSide.long, .short] {
                // 실제 7배 포지션의 표시 문구와 색을 함께 확인한다.
                let newPosition = try FuturesCalculator.open(
                    domesticFuturesOrder(side: side, leverage: 7, margin: 100, price: 100)
                )
                state.onNext(TradeChartPortfolio.futuresPosition(newPosition, quotes: [order.instrument: quote]))
                try await checkEntryColor(
                    in: view,
                    hex: side == .long ? MarketColorPalette.riseColorHex : MarketColorPalette.fallColorHex
                )
                try await waitForChart(in: view, expression: "document.querySelector('.trade-level.entry span')?.textContent.includes('7×')")
            }
        }
        view.isHidden = true
        state.onNext(nil)
        view.isHidden = false
        try await waitForChart(in: view, expression: """
            !document.querySelector('.trade-level') && !document.querySelector('#trade-metrics').textContent
        """)
    }

    @MainActor
    private func checkChartTip(in view: TradeChartView, messageKey: String) throws -> UIView {
        view.layoutIfNeeded()
        // 첫 안내는 선택 행 아래에서 차트 위에만 겹친다.
        let tip = try XCTUnwrap(view.subviews.first { $0.subviews.contains { $0 is UILabel } })
        // 모빗 버튼의 가운데를 가리키는지 확인한다.
        let arrow = try XCTUnwrap(tip.subviews.compactMap { $0 as? UIImageView }.first)
        XCTAssertEqual(
            arrow.convert(arrow.bounds, to: view).midX,
            view.mobitButton.convert(view.mobitButton.bounds, to: view).midX,
            accuracy: 1
        )
        // 작은 화면에서 현물·선물별 문구가 모두 표시되는지 확인한다.
        let label = try XCTUnwrap(tip.subviews.compactMap { $0 as? UILabel }.first)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: UserDataManager.Keys.hasSeenMobitChartTip))
        XCTAssertFalse(tip.isHidden)
        XCTAssertEqual(label.text, FuturesText.text(messageKey))
        XCTAssertGreaterThan(label.bounds.height, 0)
        XCTAssertFalse(tip.hasAmbiguousLayout)
        XCTAssertGreaterThanOrEqual(
            tip.convert(tip.bounds, to: view).minY,
            view.settingsContainerView.convert(view.settingsContainerView.bounds, to: view).maxY
        )
        // 설정 영역 아래로 겹쳐진 안내까지 테스트 결과에 남긴다.
        let bounds = view.settingsContainerView.convert(view.settingsContainerView.bounds, to: view).union(tip.frame)
        // 현재 화면에 보이는 순서대로 그린다.
        let snapshot = UIGraphicsImageRenderer(bounds: bounds).image { context in
            view.layer.render(in: context.cgContext)
        }
        // 현물과 선물 안내를 결과 번들에서 구분한다.
        let attachment = XCTAttachment(image: snapshot)
        attachment.name = messageKey
        attachment.lifetime = .keepAlways
        add(attachment)
        return tip
    }

    @MainActor
    private func checkEntryColor(in view: TradeChartView, hex: String) async throws {
        try await waitForChart(in: view, expression: """
            (() => {
                const line = document.querySelector('.trade-level.entry');
                const legend = document.querySelector('#trade-summary .entry');
                if (!line || !legend) return false;
                const expected = document.createElement('span').style;
                expected.color = '\(hex)';
                const label = getComputedStyle(line.querySelector('span'));
                return label.color === expected.color && label.borderTopColor === expected.color &&
                    getComputedStyle(line).borderTopColor === expected.color &&
                    getComputedStyle(line.querySelector('strong')).backgroundColor === expected.color &&
                    getComputedStyle(legend, '::before').borderTopColor === expected.color;
            })()
        """)
    }

    @MainActor
    func testChartSharesLegacyDrawingsAcrossPeriodsInWebKit() async throws {
        // 기존 앱 설정과 겹치지 않는 마켓에서 같은 ID를 가진 두 작도를 이전한다.
        let symbol = "TEST-\(UUID().uuidString)/KRW"
        // 거래소와 종목이 다른 이전 기록도 함께 준비한다.
        let legacy = "klineChart.drawings.v1.bithumb.\(symbol)"
        // 삭제 후에도 공통 목록이 빈 상태로 남아야 한다.
        let shared = "klineChart.drawings.v2.bithumb.\(symbol)"
        // 사용자 지표와 안내 표시 상태를 검증 후 복원한다.
        let keys = [
            shared, "\(legacy).1D", "\(legacy).60", "\(legacy).15", "klineChart.drawings.v1.upbit.\(symbol).1D",
            "\(legacy)-other.1D", "klineChart.indicators.v1", UserDataManager.Keys.hasSeenMobitChartTip
        ]
        // 검증 중에만 모빗 차트의 일봉으로 시작한다.
        let previous = UserDataManager.tradingViewChartSettings
        // 테스트 전 지표와 안내 설정까지 원상 복구한다.
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            UserDataManager.tradingViewChartSettings = previous
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        }
        UserDataManager.tradingViewChartSettings = .default
        UserDataManager.tradingViewChartSettings.provider = .klineChart
        UserDataManager.tradingViewChartSettings.interval = .day1
        UserDefaults.standard.removeObject(forKey: "klineChart.indicators.v1")
        // 1D에서 한 칸 앞에 찍은 점은 4h에서 6칸, 1h에서 24칸 앞이어야 한다.
        let daily = """
            [{"id":"line","name":"segment","lock":true,"points":[
              {"timestamp":1772150400000,"value":101},{"anchor":1772323200000,"offset":1,"value":108}
            ]}]
            """
        UserDefaults.standard.set(daily, forKey: "\(legacy).1D")
        UserDefaults.standard.set(
            #"[{"id":"line","name":"horizontalStraightLine","points":[{"timestamp":1772319600000,"value":104}]}]"#,
            forKey: "\(legacy).60"
        )
        UserDefaults.standard.set(
            #"[{"id":"volume","indicator":"VOL","name":"horizontalStraightLine","points":[{"timestamp":1772323200000,"value":1}]}]"#,
            forKey: "\(legacy).15"
        )
        UserDefaults.standard.set(daily, forKey: "klineChart.drawings.v1.upbit.\(symbol).1D")
        UserDefaults.standard.set(daily, forKey: "\(legacy)-other.1D")
        // 동일한 시각에 끝나는 일봉·4시간봉·시간봉을 실제 엔진에 공급한다.
        let view = TradeChartView.instanceFromNib(symbol: symbol, exchange: .bithumb) { interval, before, _ in
            guard before == nil else { return [] }
            // 2026년 3월 1일 UTC 자정을 마지막 봉으로 맞춘다.
            let step: Int64 = interval == .day1 ? 86_400_000 : interval == .hour4 ? 14_400_000 : 3_600_000
            return (0..<100).map { index in
                TradeChartCandle(
                    timestamp: 1_772_323_200_000 - Int64(99 - index) * step,
                    open: 100,
                    high: 110,
                    low: 95,
                    close: 105,
                    volume: 1
                )
            }
        }
        // 창에 연결된 웹뷰에서만 차트 문서가 로드된다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 실제 기간 선택 이벤트를 전달하는 테스트 창이다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
        window.rootViewController?.view.addSubview(view)
        view.screenActive = true
        for (index, label, offset) in [(3, "1D", 1), (2, "4h", 6), (1, "1h", 24)] {
            if index != 3 {
                view.intervalButtons[index].sendActions(for: .touchUpInside)
            }
            try await waitForChart(in: view, expression: """
                chart?.getPeriod().text === '\(label)' && typeof updateBar === 'function' && (() => {
                  const store = chartEngine().getChartStore();
                  const lines = store.getOverlayStore().getInstances('candle_pane');
                  const line = lines.find(item => item.name === 'segment');
                  return lines.length === 2 && lines.some(item => item.points[0].value === 104) &&
                    line?.lock === \(index != 1) && line.points[0].timestamp === latest - 2 * 86400000 &&
                    line.points[1].timestamp === latest + 86400000 &&
                    store.getTimeScaleStore().timestampToDataIndex(line.points[1].timestamp) === 99 + \(offset);
                })()
                """)
            if index == 3 {
                _ = try await view.webView.evaluateJavaScript("""
                    chartEngine().removeIndicator(chartEngine().getOverlayById('volume').paneId, 'VOL'); true
                    """)
            } else if index == 2 {
                _ = try await view.webView.evaluateJavaScript("""
                    chartEngine().overrideOverlay({name:'segment',lock:false});
                    chartEngine().createIndicator('VOL'); true
                    """)
            }
            try await waitForChart(in: view, expression: "!!chartEngine().getOverlayById('volume') === \(index != 3)")
        }
        _ = try await view.webView.evaluateJavaScript("chartEngine().removeOverlay({groupId:'drawing_tools'}); true")
        view.intervalButtons[3].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: """
            chart?.getPeriod().text === '1D' && typeof updateBar === 'function' &&
            chartEngine().getChartStore().getOverlayStore().getInstances().length === 0
            """)
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: shared)?.count, 0)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "\(legacy).1D"), daily)
    }

    @MainActor
    func testTradeChartRendersCandlesAndSwitchesPeriodInWebKit() async throws {
        // 다른 테스트와 기존 설치의 설정을 복원한다.
        let previous = UserDataManager.tradingViewChartSettings
        defer { UserDataManager.tradingViewChartSettings = previous }
        UserDataManager.tradingViewChartSettings = .default
        // 차트가 편집할 지표·작도·거래 표시 설정을 격리한다.
        let layoutKeys = [
            "klineChart.indicators.v1", "klineChart.drawings.v2.bithumb.BTC/KRW",
            "klineChart.visibility.spot.v1", UserDataManager.Keys.hasSeenMobitChartTip
        ]
        // 시뮬레이터에 있던 실제 사용자 설정을 테스트 후 복원한다.
        let previousLayouts = layoutKeys.map { UserDefaults.standard.object(forKey: $0) }
        for key in layoutKeys { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set([String: String](), forKey: "klineChart.drawings.v2.bithumb.BTC/KRW")
        defer {
            for (key, saved) in zip(layoutKeys, previousLayouts) { UserDefaults.standard.set(saved, forKey: key) }
        }
        // 동일 봉의 분할 체결과 전량 매도를 실제 WebKit 브리지에서 검증한다.
        let execution = TradeChartPortfolio.Execution(
            time: 1_760_000_000_000 + 88 * 3_600_000,
            buy: true,
            price: "1,200",
            quantity: "2"
        )
        // 거래 이력은 남긴 채 현물 잔고만 제거한다.
        let position = BehaviorSubject<TradeChartPortfolio.Position?>(
            value: .init(entry: .init(1200), quantity: "4", pnl: "40", rate: "0.83%")
        )
        // 봉 주기가 바뀌면 서로 다른 가격을 전달해 이전 페이지의 데이터 혼입을 검출한다.
        let view = TradeChartView.instanceFromNib(
            symbol: "BTC/KRW",
            exchange: .bithumb,
            portfolio: .init(executions: .just([execution, execution]), position: position)
        ) { interval, before, _ in
            guard before == nil else { return [] }
            // 응답 순서가 뒤바뀔 수 있는 첫 주기와 다음 주기를 구분한다.
            let price = interval == .hour1 ? 1200.0 : 2400.0
            return (0..<100).map { index in
                TradeChartCandle(
                    timestamp: 1_760_000_000_000 + Int64(index) * 3_600_000,
                    open: price, high: price + 20, low: price - 10, close: price + 10, volume: 0.45
                )
            }
        }
        // 실제 탭처럼 화면에 부착해야 웹뷰가 시세를 요청한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 실제 앱처럼 화면 전환과 테마 상속에 참여하는 창에서 확인한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
        // 원격 CDN 상태와 독립적으로 첫 화면과 전환 후 위젯 설정을 확인한다.
        view.webView.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.TradingView = { widget: function(options) { window.testWidget = options; } };",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        window.rootViewController?.view.addSubview(view)
        view.screenActive = true

        XCTAssertEqual(view.tradingViewButton.currentTitle, "TradingView")
        XCTAssertEqual(view.mobitButton.accessibilityLabel, FuturesText.text("chart_mobit"))
        XCTAssertTrue(view.tradingViewButton.isSelected)
        // 모빗 차트를 직접 선택하면 닫기 버튼을 누르지 않아도 안내가 사라진다.
        let tip = try checkChartTip(in: view, messageKey: "chart_tip_spot")
        try await waitForChart(in: view, expression: "testWidget.symbol === 'BITHUMB:BTCKRW' && testWidget.interval === '60'")
        view.mobitButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(tip.isHidden)
        // 두 번째 차트를 직접 선택한 경우 다음 화면에서도 해당 선택을 복원한다.
        let savedKLineView = TradeChartView.instanceFromNib(symbol: "ETH/KRW", exchange: .upbit) { _, _, _ in [] }
        XCTAssertTrue(savedKLineView.mobitButton.isSelected)
        try await waitForChart(in: view, expression: "latest > 0 && chart?.getPeriod().text === '1h'")
        try await waitForChart(in: view, expression: "typeof updateBar === 'function'")
        try await waitForChart(in: view, expression: """
            document.querySelector('.trade-pin')?.textContent === 'B2' &&
            document.querySelector('.trade-level strong')?.textContent === '1,200'
        """)
        _ = try await view.webView.evaluateJavaScript("document.querySelector('.trade-pin').click()")
        try await waitForChart(in: view, expression: """
            document.querySelector('#trade-dialog').open &&
            document.querySelectorAll('#trade-options > div').length === 2 &&
            document.querySelector('#trade-options').textContent.includes('1,200 KRW')
        """)
        _ = try await view.webView.evaluateJavaScript("""
            document.querySelector('#trade-dialog').close();
            document.querySelector('#trade-bar button').click();
            document.querySelector('[name=pnl]').click();
            document.querySelector('#trade-dialog button').click();
            true
        """)
        try await waitForChart(in: view, expression: "document.querySelector('#trade-metrics').textContent.includes('40 KRW')")
        position.onNext(nil)
        try await waitForChart(in: view, expression: """
            !document.querySelector('.trade-level') && !!document.querySelector('.trade-pin') &&
            !document.querySelector('#trade-metrics').textContent.includes('40 KRW')
        """)
        try await checkIndicatorEditor(in: view)
        _ = try await view.webView.evaluateJavaScript(
            """
            const engine = chartEngine();
            engine.createOverlay({id: 'test-line', name: 'segment', points: [
              {timestamp: oldest, value: 1205}, {timestamp: latest, value: 1215}
            ]});
            engine.overrideOverlay({id: 'test-line', lock: true});
            true;
            """
        )
        try await checkFullScreenChart(view, window: window)
        view.intervalButtons[2].sendActions(for: .touchUpInside)
        try await checkIntervalSheet(view, window: window)
        try await waitForChart(in: view, expression: "chart?.getPeriod().text === '1M' && document.querySelectorAll('canvas').length > 0")
        // 실제 차트 엔진이 받은 OHLCV를 확인한다.
        let close = try await view.webView.evaluateJavaScript(
            """
            const pane = document.querySelector('.klinecharts-pro-widget');
            pane.id = pane.getAttribute('k-line-chart-id');
            klinecharts.init(pane).getDataList().at(-1).close;
            """
        )
        XCTAssertEqual(close as? Double, 2410)
        view.tradingViewButton.sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: "testWidget.symbol === 'BITHUMB:BTCKRW' && testWidget.interval === '1M'")
        try await waitForChart(in: view, expression: "typeof window.updatePortfolio === 'undefined' && !settings.labels")
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.provider, .tradingView)
        // 새 거래 상세도 저장된 차트와 봉 주기를 함께 복원한다.
        let reopened = TradeChartView.instanceFromNib(symbol: "ETH/KRW", exchange: .upbit) { _, _, _ in [] }
        XCTAssertTrue(reopened.tradingViewButton.isSelected)
        XCTAssertFalse(reopened.intervalButtons.contains(where: \.isSelected))
        XCTAssertTrue(reopened.intervalMoreButton.isSelected)
        XCTAssertEqual(reopened.intervalMoreButton.accessibilityValue, "1M")
        XCTAssertEqual(reopened.intervalButtons[2].currentTitle, "5m")
        view.intervalButtons[2].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: "testWidget.interval === '5'")
        view.mobitButton.sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: "chart?.getPeriod().text === '5m' && latest > 0")
        view.intervalButtons[0].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: "chart?.getPeriod().text === '15m' && latest > 0")
        try await waitForChart(in: view, expression: "document.querySelector('#trade-bar')?.hidden === false")
        _ = try await view.webView.evaluateJavaScript("document.querySelector('#trade-bar button').click()")
        try await waitForChart(in: view, expression: "document.querySelector('[name=pnl]').checked")
        _ = try await view.webView.evaluateJavaScript("document.querySelector('#trade-dialog').close()")
        try await waitForChart(in: view, expression: """
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA')?.calcParams.join() === '9,21' &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').visible === false &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').styles.lines[1].color === '#1976de' &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').styles.lines[1].size === 3 &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').styles.lines[1].style === 'dashed' &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').styles.lines[1].dashedValue.length === 2 &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL').styles.lines.every(line => line.dashedValue.length === 2) &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'EMA').extendData.lines[1].enabled === false &&
            chartEngine().getOverlayById('test-line')?.lock === true
            """)
        view.intervalButtons[1].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: """
            chartEngine().getOverlayById('test-line')?.lock === true &&
            chartEngine().getOverlayById('test-line').points[1].value === 1215 &&
            chartEngine().getOverlayById('test-line').points[0].timestamp === oldest
            """)
        _ = try await view.webView.evaluateJavaScript(
            """
            chartEngine().removeOverlay('test-line');
            for (const [pane] of chartEngine().getIndicatorByPaneId()) chartEngine().removeIndicator(pane);
            true;
            """
        )
        view.webView.reload()
        try await waitForChart(in: view, expression: """
            typeof updateBar === 'function' && !chartEngine().getOverlayById('test-line') &&
            chartEngine().getIndicatorByPaneId().size === 0
            """)
        view.isHidden = true
        try await waitForChart(in: view, expression: "settings.active === false")
        view.isHidden = false
        try await waitForChart(in: view, expression: "settings.active === true")
    }

    @MainActor
    private func checkIntervalSheet(_ chart: TradeChartView, window: UIWindow) async throws {
        func attach(_ view: UIView, name: String) {
            // 바로가기·전체 목록·편집 상태의 실제 너비와 색상을 확인한다.
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { context in
                view.layer.render(in: context.cgContext)
            }
            // 설정 화면의 레이아웃을 테스트 결과에 보관한다.
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func waitForTransition(_ controller: UIViewController) async {
            guard let transition = controller.transitionCoordinator else { return }
            await withCheckedContinuation { continuation in
                if !transition.animate(alongsideTransition: nil, completion: { _ in continuation.resume() }) {
                    continuation.resume()
                }
            }
        }
        func button(_ identifier: String, in sheet: UIViewController) throws -> UIButton {
            // 시트 안에서 실제 사용자가 탭하는 버튼을 찾는다.
            var views = sheet.view.subviews
            while let view = views.popLast() {
                if let button = view as? UIButton, button.accessibilityIdentifier == identifier { return button }
                views.append(contentsOf: view.subviews)
            }
            return try XCTUnwrap(nil, "Missing interval button \(identifier)")
        }
        func openSheet() async throws -> UIViewController {
            chart.intervalMoreButton.sendActions(for: .touchUpInside)
            // 기존 상세 화면에서 시트가 한 번만 표시되는지 확인한다.
            let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController as? TradeChartIntervalViewController)
            await waitForTransition(sheet)
            sheet.view.layoutIfNeeded()
            return sheet
        }
        try await waitForChart(in: chart, expression: "chart?.getPeriod().text === '4h' && typeof updateBar === 'function'")
        _ = try await chart.webView.evaluateJavaScript("window.intervalEngine = chartEngine(); true")
        // 현재 간격을 바로가기에서 제거해도 차트 자체는 다시 만들지 않는다.
        let sheet = try await openSheet()
        attach(chart.settingsContainerView, name: "interval_bar")
        attach(sheet.view, name: "interval_sheet")
        for interval in TradeChartInterval.allCases {
            XCTAssertEqual(try button("chart.interval.\(interval.rawValue)", in: sheet).currentTitle, interval.title)
        }
        try button("chart.intervals.edit", in: sheet).sendActions(for: .touchUpInside)
        try button("chart.interval.5", in: sheet).sendActions(for: .touchUpInside)
        try button("chart.favorite.1", in: sheet).sendActions(for: .touchUpInside)
        try button("chart.interval.1D", in: sheet).sendActions(for: .touchUpInside)
        XCTAssertEqual(try button("chart.favorite.3", in: sheet).currentTitle, "1h")
        try button("chart.favorite.3", in: sheet).sendActions(for: .touchUpInside)
        try button("chart.interval.1D", in: sheet).sendActions(for: .touchUpInside)
        sheet.view.layoutIfNeeded()
        attach(sheet.view, name: "interval_edit")
        try button("chart.intervals.edit", in: sheet).sendActions(for: .touchUpInside)
        await waitForTransition(sheet)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.quickIntervals, [.minute15, .hour1, .minute5, .day1])
        XCTAssertFalse(chart.intervalButtons.contains(where: \.isSelected))
        XCTAssertTrue(chart.intervalMoreButton.isSelected)
        attach(chart.settingsContainerView, name: "interval_custom")
        XCTAssertEqual(chart.intervalMoreButton.accessibilityValue, "4h")
        try await waitForChart(in: chart, expression: "window.intervalEngine === chartEngine() && chart.getPeriod().text === '4h'")
        // 편집을 취소하면 확인 전의 간격이 저장되지 않는다.
        let canceled = try await openSheet()
        canceled.overrideUserInterfaceStyle = .dark
        canceled.view.layoutIfNeeded()
        attach(canceled.view, name: "interval_dark")
        try button("chart.intervals.edit", in: canceled).sendActions(for: .touchUpInside)
        try button("chart.interval.30", in: canceled).sendActions(for: .touchUpInside)
        try button("chart.intervals.cancel", in: canceled).sendActions(for: .touchUpInside)
        await waitForTransition(canceled)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.quickIntervals.first, .minute15)
        // 1M은 바로가기 편집 없이도 바로 선택할 수 있다.
        let monthly = try await openSheet()
        try button("chart.interval.1M", in: monthly).sendActions(for: .touchUpInside)
        await waitForTransition(monthly)
        try await waitForChart(in: chart, expression: "chart?.getPeriod().text === '1M' && typeof updateBar === 'function'")
        _ = try await chart.webView.evaluateJavaScript("document.querySelector('#chart-fullscreen').click()")
        try await waitForChart(in: chart, expression: "settings.fullScreen === true")
        // 전체화면의 더보기 버튼으로도 같은 시트를 열 수 있어야 한다.
        let fullScreen = try XCTUnwrap(window.rootViewController?.presentedViewController)
        await waitForTransition(fullScreen)
        // 차트 웹뷰를 원래 화면에 돌려놓지 않고 기간을 바꾼다.
        let more = try XCTUnwrap(fullScreen.navigationItem.leftBarButtonItem)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(more.action), to: more.target, from: more, for: nil))
        // 일반 화면과 동일한 기간 선택 화면을 사용한다.
        let expandedSheet = try XCTUnwrap(fullScreen.presentedViewController as? TradeChartIntervalViewController)
        await waitForTransition(expandedSheet)
        try button("chart.interval.10", in: expandedSheet).sendActions(for: .touchUpInside)
        await waitForTransition(expandedSheet)
        try await waitForChart(in: chart, expression: """
            settings.fullScreen && chart?.getPeriod().text === '10m' && chartEngine().getOverlayById('test-line')?.lock === true
            """)
        XCTAssertEqual(fullScreen.title, "BTC/KRW · 10m")
        fullScreen.dismiss(animated: false)
        try await waitForChart(in: chart, expression: "!settings.fullScreen")
        XCTAssertEqual(chart.intervalMoreButton.accessibilityValue, "10m")
        // 월봉을 선택한 채로 공급자 변경과 화면 재진입을 확인한다.
        let restored = try await openSheet()
        try button("chart.interval.1M", in: restored).sendActions(for: .touchUpInside)
        await waitForTransition(restored)
    }

    @MainActor
    private func checkIndicatorEditor(in view: TradeChartView) async throws {
        _ = try await view.webView.evaluateJavaScript("document.querySelector('.klinecharts-pro-period-bar .tools').click()")
        try await waitForChart(in: view, expression: "document.querySelectorAll('.indicator-gear').length === 32")
        try await attachIndicatorScreen(view, name: "indicator_list")
        _ = try await view.webView.evaluateJavaScript("""
            const editor = document.querySelector('#indicator-editor');
            const gear = (name, group = 'main') => document.querySelector(
              '.indicator-gear[data-group="' + group + '"][data-indicator="' + name + '"]'
            ).click();
            const submitEdit = () => editor.querySelector('[type=submit]').click();
            window.addEventListener('error', event => { window.indicatorDrawError = event.message; }, { once: true });
            gear('EMA');
            true
        """)
        try await waitForChart(in: view, expression: "editor.open && editor.querySelectorAll('.line').length === 5")
        try await attachIndicatorScreen(view, name: "indicator_ema")
        // 새 지표의 편집을 취소하면 캔들 패널에는 추가되지 않는다.
        _ = try await view.webView.evaluateJavaScript("editor.querySelector('.close').click()")
        try await waitForChart(in: view, expression: "!editor.open && !chartEngine().getIndicatorByPaneId('candle_pane', 'EMA')")
        _ = try await view.webView.evaluateJavaScript("""
            gear('EMA');
            const editLines = editor.querySelectorAll('.line');
            editLines[0].querySelector('[type=number]').value = '0';
            submitEdit();
            true
        """)
        try await waitForChart(in: view, expression: "editor.open && !!editor.querySelector('[role=alert]').textContent")
        // 중간 선을 끈 상태에서도 마지막 선의 기간과 스타일이 함께 저장되어야 한다.
        _ = try await view.webView.evaluateJavaScript("""
            editLines[0].querySelector('[type=number]').value = '9';
            editLines[1].querySelector('[type=checkbox]').click();
            editLines[2].querySelector('[type=number]').value = '21';
            editLines[2].querySelector('[type=color]').value = '#1976de';
            editLines[2].querySelectorAll('select')[0].value = '3';
            editLines[2].querySelectorAll('select')[1].value = 'dashed';
            submitEdit();
            true
        """)
        try await waitForChart(in: view, expression: """
            !editor.open && chartEngine().getIndicatorByPaneId('candle_pane','EMA')?.calcParams.join() === '9,21' &&
            document.querySelectorAll('.indicator-gear').length === 32
        """)
        try await checkIndicatorDrawing(in: view)
        _ = try await view.webView.evaluateJavaScript("""
            gear('EMA');
            editor.querySelector('[name=visible]').click();
            submitEdit();
            gear('EMA');
            editor.querySelector('.restore').click();
            true
        """)
        try await waitForChart(in: view, expression: """
            editor.querySelector('.line [type=number]').value === '6' &&
            editor.querySelectorAll('.line :checked[type=checkbox]').length === 3
        """)
        _ = try await view.webView.evaluateJavaScript("""
            editor.querySelector('.close').click();
            gear('BOLL');
            true
        """)
        // 목록에서 편집하는 BOLL은 입력값 두 개로 선 세 개를 그린다.
        try await waitForChart(in: view, expression: """
            editor.open && editor.querySelectorAll('.line').length === 3 &&
            editor.querySelectorAll('.parameters input').length === 2
        """)
        try await attachIndicatorScreen(view, name: "indicator_boll")
        _ = try await view.webView.evaluateJavaScript("""
            editor.querySelectorAll('.parameters input')[1].value = '2.5';
            submitEdit();
            true
        """)
        try await waitForChart(in: view, expression: """
            chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL')?.calcParams.join() === '20,2.5' &&
            document.querySelectorAll('.indicator-gear').length === 32
        """)
        // 체크를 해제한 뒤 다시 추가해도 지표별 설정을 복원한다.
        _ = try await view.webView.evaluateJavaScript("""
            const toggleBoll = () => document.querySelector('[data-indicator=BOLL][data-group=main]').closest('.row').click();
            toggleBoll();
            true
        """)
        try await waitForChart(in: view, expression: "!chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL')")
        _ = try await view.webView.evaluateJavaScript("toggleBoll()")
        try await waitForChart(in: view, expression: """
            chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL')?.calcParams.join() === '20,2.5' &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL').styles.lines.every(line => line.dashedValue.length === 2)
        """)
        _ = try await view.webView.evaluateJavaScript("""
            gear('BOLL');
            editor.querySelector('.restore').click();
            submitEdit();
            gear('MA', 'sub');
            editor.querySelector('.line [type=number]').value = '8';
            submitEdit();
            true
        """)
        try await waitForChart(in: view, expression: """
            chartEngine().getIndicatorByPaneId('candle_pane', 'BOLL')?.calcParams.join() === '20,2' &&
            chartEngine().getIndicatorByPaneId('candle_pane', 'MA')?.calcParams[0] === 5 &&
            [...chartEngine().getIndicatorByPaneId()].some(([id, items]) => id !== 'candle_pane' && items.get('MA')?.calcParams[0] === 8)
        """)
        _ = try await view.webView.evaluateJavaScript("""
            document.querySelector('.klinecharts-pro-modal .close-icon').dispatchEvent(new MouseEvent('click', {bubbles:true}));
            true
        """)
    }

    @MainActor
    private func checkIndicatorDrawing(in view: TradeChartView) async throws {
        // 설정값만 바뀌고 실제 그리기 단계가 실패하는 경우도 검출한다.
        let result = try await view.webView.callAsyncJavaScript(
            """
            const engine = chartEngine();
            const painted = () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            const rightEdge = () => {
              const canvas = engine.getDom('candle_pane', 'main').querySelector('canvas');
              const {width, height} = canvas;
              const pixels = canvas.getContext('2d').getImageData(0, 0, width, height).data;
              let right = -1;
              for (let i = 0; i < pixels.length; i += 4) {
                if (pixels[i] === 25 && pixels[i+1] === 118 && pixels[i+2] === 222) {
                  right = Math.max(right, (i / 4) % width);
                }
              }
              return right / window.devicePixelRatio;
            };
            await painted();
            const before = rightEdge();
            engine.scrollByDistance(-24);
            await painted();
            const after = rightEdge();
            engine.scrollToRealTime();
            return { before, after, error: window.indicatorDrawError ?? '' };
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        // 파란 EMA 선의 마지막 픽셀이 캔들과 함께 왼쪽으로 이동해야 한다.
        let report = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(report["error"] as? String, "")
        // 점선의 끝이 끊어지는 위치에 따라 수 픽셀 차이가 날 수 있다.
        let before = try XCTUnwrap(report["before"] as? Double)
        // 이동 후에도 선이 사라지지 않아야 한다.
        let after = try XCTUnwrap(report["after"] as? Double)
        XCTAssertGreaterThan(after, 0)
        XCTAssertEqual(before - after, 24, accuracy: 4)
    }

    @MainActor
    private func attachIndicatorScreen(_ view: TradeChartView, name: String) async throws {
        // DOM 변경 직전의 프레임이 캡처되지 않도록 WebKit의 다음 그리기를 기다린다.
        _ = try await view.webView.callAsyncJavaScript(
            "return new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        // 렌더링된 지표 목록과 설정 화면의 배치도 테스트 결과로 남긴다.
        let screenshot = try await view.webView.takeSnapshot(configuration: nil)
        // WebKit 화면을 기기 크기별로 확인하기 위한 첨부 파일이다.
        let attachment = XCTAttachment(image: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func checkFullScreenChart(_ view: TradeChartView, window: UIWindow) async throws {
        // 비활성일 때의 테마 변경도 실제 캔버스와 거래 정보에 반영되어야 한다.
        window.overrideUserInterfaceStyle = .light
        try await waitForChart(in: view, expression: "chart.getTheme() === 'light'")
        view.screenActive = false
        try await waitForChart(in: view, expression: "!settings.active")
        window.overrideUserInterfaceStyle = .dark
        window.layoutIfNeeded()
        XCTAssertEqual(view.traitCollection.userInterfaceStyle, .dark)
        view.screenActive = true
        try await waitForChart(in: view, expression: """
            settings.active && chart.getTheme() === 'dark' &&
            chartEngine().getStyles().grid.horizontal.color === '#292929' &&
            document.documentElement.dataset.theme === 'dark' &&
            document.querySelector('#chart-fullscreen').offsetWidth > 0
        """)
        // 원래 웹뷰의 인스턴스와 레이아웃을 비교한다.
        let webView = try XCTUnwrap(view.webView)
        // 복귀 위치와 높이를 전환 전 값과 대조한다.
        let container = try XCTUnwrap(webView.superview)
        // 일반 탭과 비교할 차트 높이다.
        let originalHeight = webView.bounds.height
        _ = try await webView.evaluateJavaScript("""
            window.savedEngine = chartEngine();
            savedEngine.setBarSpace(12);
            document.querySelector('#chart-fullscreen').click();
            document.querySelector('#chart-fullscreen').click();
            true
        """)
        try await waitForChart(in: view, expression: """
            settings.fullScreen && settings.active && window.savedEngine === chartEngine() &&
            savedEngine.getIndicatorByPaneId('candle_pane', 'EMA')?.calcParams.join() === '9,21' &&
            savedEngine.getOverlayById('test-line')?.lock === true && savedEngine.getBarSpace() === 12 &&
            document.querySelector('#chart-fullscreen').offsetWidth === 0
        """)
        // 테마 전환과 전체화면 진입 후에도 차트 위 톱니바퀴는 Pro 기본 설정창을 연다.
        _ = try await webView.evaluateJavaScript("""
            const setting = savedEngine.getStyles().indicator.tooltip.icons.find(icon => icon.id === 'setting');
            savedEngine.getChartStore().getActionStore().execute(klinecharts.ActionType.OnTooltipIconClick,
              {indicatorName: 'BOLL', paneId: 'candle_pane', iconId: setting.id});
            true
        """)
        try await waitForChart(in: view, expression: """
            !editor.open && !!document.querySelector('.klinecharts-pro-indicator-setting-modal-content')
        """)
        _ = try await webView.evaluateJavaScript("""
            document.querySelector('.klinecharts-pro-modal .close-icon').dispatchEvent(new MouseEvent('click', {bubbles:true}));
            true
        """)
        // 연속 탭으로 컨트롤러가 중복 표시되거나 차트가 재생성되지 않는다.
        let controller = try XCTUnwrap(window.rootViewController?.presentedViewController)
        XCTAssertEqual(controller.modalPresentationStyle, .overFullScreen)
        XCTAssertNil(controller.presentedViewController)
        XCTAssertTrue(webView.isDescendant(of: controller.view))
        XCTAssertGreaterThan(webView.bounds.height, originalHeight)
        window.overrideUserInterfaceStyle = .light
        try await waitForChart(in: view, expression: """
            chart.getTheme() === 'light' && savedEngine.getStyles().grid.horizontal.color === '#EDEDED' &&
            document.documentElement.dataset.theme === 'light'
        """)
        _ = try await webView.evaluateJavaScript("savedEngine.overrideOverlay({id:'test-line', lock:false}); true")
        // 표시 애니메이션이 끝난 뒤 실제 닫기 액션을 호출한다.
        if let transition = controller.transitionCoordinator {
            await withCheckedContinuation { continuation in
                if !transition.animate(alongsideTransition: nil, completion: { _ in continuation.resume() }) {
                    continuation.resume()
                }
            }
        }
        // 웹 문서와 별개로 닫기 버튼을 사용할 수 있어야 한다.
        let close = try XCTUnwrap(controller.navigationItem.rightBarButtonItem)
        // 앱에서 사용하는 UIKit 액션 전달 경로를 따른다.
        let action = try XCTUnwrap(close.action)
        XCTAssertTrue(UIApplication.shared.sendAction(action, to: close.target, from: close, for: nil))
        try await waitForChart(in: view, expression: """
            !settings.fullScreen && settings.active && window.savedEngine === chartEngine() &&
            savedEngine.getOverlayById('test-line')?.lock === false && savedEngine.getBarSpace() === 12 &&
            document.querySelector('#chart-fullscreen').offsetWidth > 0
        """)
        XCTAssertTrue(webView.superview === container)
        // 웹 문서의 복귀 응답이 UIKit의 제약 반영보다 먼저 도착할 수 있다.
        container.layoutIfNeeded()
        XCTAssertEqual(webView.bounds.height, originalHeight, accuracy: 1)
        _ = try await webView.evaluateJavaScript("savedEngine.overrideOverlay({id:'test-line', lock:true}); true")
    }

    @MainActor
    private func waitForChart(in view: TradeChartView, expression: String) async throws {
        // 비동기 웹 콘텐츠 프로세스와 DOM 초기화가 끝날 때까지 상태를 확인한다.
        let deadline = Date().addingTimeInterval(12)
        repeat {
            if let ready = try? await view.webView.evaluateJavaScript(expression) as? Bool, ready { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        } while Date() < deadline
        // 실패 시 화면에 표시된 오류 문구와 스크립트 로딩 상태를 남긴다.
        let info = try? await view.webView.evaluateJavaScript(
            "[settings?.active, settings?.theme, settings?.fullScreen, typeof klinechartspro, typeof window.updateChart].join(' / ')"
        )
        XCTFail("Chart did not become ready: \(expression), \(String(describing: info))")
        throw URLError(.timedOut)
    }

    func testChartIntervalShortcutsKeepPreviousSettings() throws {
        // 바로가기 설정이 없던 앱의 월봉 선택과 차트 종류를 보존한다.
        let legacy = #"{"interval":"1M","provider":"klineChart","theme":"dark","showsToolbar":true}"#
        // 이전 버전의 설정은 기본 바로가기와 함께 복구한다.
        var settings = try JSONDecoder().decode(UserDataManager.TradingViewChartSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(settings.interval, .month1)
        XCTAssertEqual(settings.provider, .klineChart)
        XCTAssertEqual(settings.quickIntervals, [.minute15, .hour1, .hour4, .day1])
        settings.preferredIntervals = [.minute1, .minute1, .minute10, .hour1]
        XCTAssertEqual(settings.quickIntervals, [.minute15, .hour1, .hour4, .day1])
        settings.preferredIntervals = [.minute1, .minute3, .minute10, .minute30]
        XCTAssertEqual(settings.quickIntervals, [.minute1, .minute3, .minute10, .minute30])
    }

    @MainActor
    func testTradeChartToolbarKeepsModesAndIntervalsOnOneRow() throws {
        // 화면 폭에 따른 기본 바로가기 배치를 저장된 사용자 설정과 분리한다.
        let previous = UserDataManager.tradingViewChartSettings
        defer { UserDataManager.tradingViewChartSettings = previous }
        UserDataManager.tradingViewChartSettings = .default
        // 창에 연결하지 않아 시세 요청 없이 실제 차트 설정을 표시한다.
        let chart = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .upbit) { _, _, _ in [] }
        // 좁은 폭에서도 전체 이름과 더보기 버튼을 고정한다.
        let tradingView = try XCTUnwrap(chart.tradingViewButton)
        // 짧은 시각적 이름과 접근성 이름을 모두 검사한다.
        let mobit = try XCTUnwrap(chart.mobitButton)
        // 시트에서 바로가기를 바꿔도 전체 목록은 항상 열 수 있어야 한다.
        let more = try XCTUnwrap(chart.intervalMoreButton)
        XCTAssertEqual(tradingView.currentTitle, "TradingView")
        XCTAssertEqual(mobit.currentTitle, FuturesText.text("chart_mobit_short"))
        XCTAssertEqual(mobit.accessibilityLabel, FuturesText.text("chart_mobit"))
        XCTAssertNotEqual(tradingView.isSelected, mobit.isSelected)
        XCTAssertEqual(chart.intervalButtons.count, 4)
        XCTAssertEqual((chart.intervalButtons + [more]).filter(\.isSelected).count, 1)

        for width: CGFloat in [320, 375, 393, 768] {
            chart.frame = CGRect(x: 0, y: 0, width: width, height: 600)
            chart.layoutIfNeeded()
            XCTAssertLessThanOrEqual(tradingView.frame.maxX, mobit.frame.minX)
            XCTAssertGreaterThanOrEqual(mobit.bounds.width, 44)
            if width >= 375 {
                XCTAssertEqual(mobit.bounds.width, 64, accuracy: 1)
            }
            XCTAssertLessThanOrEqual(more.frame.maxX, width)
            for button in [tradingView, mobit, more] + chart.intervalButtons {
                XCTAssertFalse(button.hasAmbiguousLayout)
                XCTAssertEqual(button.convert(button.bounds, to: chart).midY, tradingView.frame.midY, accuracy: 1)
                XCTAssertGreaterThanOrEqual(button.bounds.width + 1, button.intrinsicContentSize.width)
            }
            // 작은 화면에서도 기본 네 간격이 스크롤 없이 모두 보여야 한다.
            let scroll = try XCTUnwrap(chart.intervalButtons.first?.superview?.superview as? UIScrollView)
            XCTAssertGreaterThanOrEqual(scroll.frame.minX, mobit.frame.maxX)
            XCTAssertLessThanOrEqual(scroll.frame.maxX, more.frame.minX)
            XCTAssertGreaterThan(scroll.bounds.width, 0)
            XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
            XCTAssertGreaterThanOrEqual(scroll.contentSize.width + 1, chart.intervalButtons.last?.frame.maxX ?? 0)
        }
    }

}

// 실제 nib을 로드하되 네트워크·광고를 시작하는 화면 생명주기는 분리한다.
@MainActor
final class XIBLayoutTests: XCTestCase {
    // 앱 리소스에 포함된 전체 XIB를 빠짐없이 검사한다.
    private let nibNames = [
        "MobitAlertViewController", "MobitBottomSheetViewController",
        "InvestmentTableViewCell", "InvestmentViewController", "PNLShareView",
        "PNLTableViewCell", "PNLViewController", "MainCryptoTableViewCell",
        "NoticeForceUpdateViewController", "TradeAskView", "TradeAverageCalcView",
        "TradeBidView", "TradeChartView", "TradeHistoryTableViewCell",
        "TradeHistoryView", "TradeInfoCollectionViewCell", "TradeInformationView",
        "TradeOrderView", "TradeViewController", "LeaderBoardViewController",
        "MobitCommunityViewController", "MoreViewController", "NewsViewController",
        "MobitLaunchScreen"
    ]

    func testEveryNibAtPhoneWidths() throws {
        print("XIB layout audit language: \(Locale.preferredLanguages), locale: \(Locale.current.identifier)")
        for nibName in nibNames {
            for width: CGFloat in [320, 393, 440] {
                // 셀과 재사용 뷰의 최상위 크기는 실제 사용처처럼 외부에서 제공한다.
                let owner = LayoutNibOwner()
                let root = try loadNib(nibName, owner: owner)
                root.frame.size = CGSize(width: width, height: width == 320 ? 568 : 852)
                if let cell = root as? UITableViewCell {
                    cell.contentView.frame.size.width = width
                    let fitting = cell.systemLayoutSizeFitting(
                        CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                        withHorizontalFittingPriority: .required,
                        verticalFittingPriority: .fittingSizeLevel
                    )
                    root.frame.size.height = max(fitting.height, 1)
                }
                // Safe Area와 trait가 존재하는 실제 표시 계층에서 계산한다.
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: width == 320 ? 568 : 852))
                window.rootViewController = UIViewController()
                window.rootViewController?.view.addSubview(root)
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                root.setNeedsLayout()
                window.layoutIfNeeded()
                root.layoutIfNeeded()
                assertUnambiguous(root, context: "\(nibName) width=\(width)")
                attach(root, name: "\(nibName)-\(Int(width))")
            }
        }
    }

    func testOrderPanelsCanHideAndReappear() throws {
        for nibName in ["TradeBidView", "TradeAskView", "TradeHistoryView"] {
            // 호가 열을 제외한 주문 패널을 세로 스택이 직접 숨기는 실제 구조다.
            let panel = try loadNib(nibName)
            let stack = UIStackView(arrangedSubviews: [panel])
            stack.axis = .vertical
            stack.frame = CGRect(x: 0, y: 0, width: 243, height: 600)
            // 숨김 제약도 실제 윈도우의 레이아웃 엔진에서 활성화한다.
            let window = host(stack, width: 320)
            defer { window.isHidden = true; window.rootViewController = nil }
            stack.layoutIfNeeded()
            panel.isHidden = true
            stack.frame.size.height = 0
            stack.layoutIfNeeded()
            // 숨긴 자식의 보존된 frame 대신 부모가 차지하는 콘텐츠 높이를 확인한다.
            XCTAssertEqual(
                stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height,
                0,
                accuracy: 1,
                nibName
            )
            panel.isHidden = false
            stack.frame.size.height = 600
            stack.layoutIfNeeded()
            assertUnambiguous(panel, context: nibName)
        }
        // 보유 내역과 계산 결과 카드도 각각의 부모 스택에서 접힌다.
        let order = try XCTUnwrap(loadNib("TradeOrderView") as? TradeOrderView)
        order.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        // 보유 내역 숨김도 외부 크기가 결정된 계층에서 확인한다.
        let orderWindow = host(order, width: 393)
        defer { orderWindow.isHidden = true; orderWindow.rootViewController = nil }
        for hidden in [false, true, false] {
            order.investLiveView.isHidden = hidden
            order.layoutIfNeeded()
        }
        // 콘텐츠로 높이가 결정되는 주문 폼의 스크롤 경계를 확인한다.
        let scroll = try XCTUnwrap(order.segmentedContainerStackView.superview?.superview as? UIScrollView)
        for index in [0, 1] {
            for (panelIndex, panel) in order.segmentedContainerStackView.arrangedSubviews.enumerated() {
                panel.isHidden = panelIndex != index
            }
            order.layoutIfNeeded()
            assertUnambiguous(order, context: "order tab \(index)")
            XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 1)
            // 보유 내역의 하단까지 스크롤로 도달할 수 있어야 한다.
            let bottom = order.investLiveView.convert(order.investLiveView.bounds, to: scroll).maxY
            XCTAssertGreaterThanOrEqual(scroll.contentSize.height + 1, bottom)
        }
        let calculator = try XCTUnwrap(loadNib("TradeAverageCalcView") as? TradeAverageCalcView)
        calculator.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        // 계산 결과의 접힘 전후를 실제 표시 계층에 반영한다.
        let calculatorWindow = host(calculator, width: 320)
        defer { calculatorWindow.isHidden = true; calculatorWindow.rootViewController = nil }
        for hidden in [false, true, false] {
            calculator.calcResultView.isHidden = hidden
            calculator.layoutIfNeeded()
        }
        calculator.newBuyQuantityTextField.text = "2"
        calculator.newBuyPriceTextField.text = "100"
        calculator.newBuyQuantityTextField.sendActions(for: .editingChanged)
        calculator.newBuyPriceTextField.sendActions(for: .editingChanged)
        calculator.tapOnCalcButton(calculator.calcButton)
        calculator.layoutIfNeeded()
        XCTAssertFalse(calculator.calcResultView.isHidden)
        XCTAssertFalse(calculator.newBuyQuantitySymbolLabel.isHidden)
        XCTAssertFalse(calculator.newBuyAveragePriceCurrencyLabel.isHidden)
        assertUnambiguous(calculator, context: "calculated average")
    }

    func testAlertConfigurationsAndLongSheetRows() throws {
        for width: CGFloat in [320, 393, 440] {
            for (alertType, title) in [
                (AlertType.canCancel, "모의 투자 안내"),
                (.canCancel, ""),
                (.onlyConfirm, "모의 투자 안내"),
                (.onlyConfirm, "")
            ] {
                // 제목·취소 버튼이 실제 configure 경로에서 숨겨지는 상태를 검사한다.
                let alert = MobitAlertViewController(
                    alertType: alertType,
                    title: title,
                    content: String(repeating: "긴 안내 문구가 여러 줄로 표시됩니다. ", count: 8),
                    callBack: nil
                )
                alert.loadViewIfNeeded()
                // 컨트롤러의 trait와 실제 Safe Area도 함께 전달한다.
                let window = hostAlert(alert, width: width)
                defer { window.isHidden = true; window.rootViewController = nil }
                alert.view.layoutIfNeeded()
                assertUnambiguous(alert.view, context: "alert \(alertType) \(title)")
                XCTAssertEqual(alert.titleLabel.isHidden, title.isEmpty)
                XCTAssertEqual(alert.cancelButton.isHidden, alertType == .onlyConfirm)
                XCTAssertTrue(alert.dividerView.isHidden)
                XCTAssertTrue(alert.buttonDividerView.isHidden)
                XCTAssertEqual(alert.labelStackView.spacing, 10)
                XCTAssertEqual(alert.buttonStackView.spacing, 10)
                XCTAssertGreaterThanOrEqual(alert.confirmButton.bounds.height, 50)
                XCTAssertEqual(alert.cancelButton.configuration?.title ?? alert.cancelButton.title(for: .normal), FuturesText.text("common_cancel"))
                XCTAssertEqual(alert.confirmButton.configuration?.title ?? alert.confirmButton.title(for: .normal), FuturesText.text("common_confirm"))
                if alertType == .canCancel {
                    XCTAssertEqual(alert.cancelButton.bounds.width, alert.confirmButton.bounds.width, accuracy: 1)
                    XCTAssertEqual(alert.cancelButton.bounds.height, alert.confirmButton.bounds.height, accuracy: 1)
                    XCTAssertEqual(alert.confirmButton.frame.minX - alert.cancelButton.frame.maxX, 10, accuracy: 1)
                } else {
                    XCTAssertEqual(alert.confirmButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
                }
                XCTAssertEqual(alert.titleLabel.font.pointSize, 20, accuracy: 0.5)
                XCTAssertEqual(alert.contentLabel.font.pointSize, 15, accuracy: 0.5)
                attach(alert.view, name: "alert-\(alertType)-\(title.isEmpty)-\(Int(width))")
                alert.configure(alertType: .canCancel, title: "복원된 제목", content: "내용", callBack: nil)
                alert.view.setNeedsLayout()
                alert.view.layoutIfNeeded()
                XCTAssertFalse(alert.cancelButton.isHidden)
                XCTAssertFalse(alert.titleLabel.isHidden)
                XCTAssertTrue(alert.dividerView.isHidden)
                XCTAssertTrue(alert.buttonDividerView.isHidden)
                XCTAssertEqual(alert.cancelButton.bounds.width, alert.confirmButton.bounds.width, accuracy: 1)
                // 짧은 안내의 기존 중앙 배치와 새 카드 안쪽 여백을 확인한다.
                let card = try XCTUnwrap(alert.buttonStackView.superview)
                XCTAssertTrue(alert.labelStackView.superview === card)
                XCTAssertEqual(card.layer.cornerRadius, 24, accuracy: 0.5)
                XCTAssertEqual(alert.cancelButton.configuration?.background.cornerRadius ?? alert.cancelButton.layer.cornerRadius, 14, accuracy: 0.5)
                XCTAssertEqual(alert.confirmButton.configuration?.background.cornerRadius ?? alert.confirmButton.layer.cornerRadius, 14, accuracy: 0.5)
                XCTAssertEqual(alert.labelStackView.frame.minX, 24, accuracy: 1)
                XCTAssertEqual(alert.labelStackView.frame.minY, 28, accuracy: 1)
                XCTAssertEqual(card.bounds.maxX - alert.labelStackView.frame.maxX, 24, accuracy: 1)
                XCTAssertEqual(alert.buttonStackView.frame.minX, 24, accuracy: 1)
                XCTAssertEqual(card.bounds.maxX - alert.buttonStackView.frame.maxX, 24, accuracy: 1)
                XCTAssertEqual(card.bounds.maxY - alert.buttonStackView.frame.maxY, 24, accuracy: 1)
                XCTAssertEqual(alert.buttonStackView.frame.minY - alert.labelStackView.frame.maxY, 28, accuracy: 1)
                XCTAssertEqual(card.convert(card.bounds, to: alert.view).midY, alert.view.bounds.midY, accuracy: 1)
                assertColor(card.backgroundColor, matches: .white, traits: alert.traitCollection)
                assertColor(
                    alert.confirmButton.configuration?.background.backgroundColor ?? alert.confirmButton.backgroundColor,
                    matches: .mobitColors(.accentPrimary),
                    traits: alert.traitCollection
                )
                assertColor(
                    alert.confirmButton.configuration?.baseForegroundColor ?? alert.confirmButton.titleColor(for: .normal),
                    matches: .white,
                    traits: alert.traitCollection
                )
                alert.configure(alertType: .onlyConfirm, title: "", content: "제목 없는 안내", callBack: nil)
                alert.view.setNeedsLayout()
                alert.view.layoutIfNeeded()
                XCTAssertTrue(alert.titleLabel.isHidden)
                XCTAssertTrue(alert.cancelButton.isHidden)
                XCTAssertEqual(alert.confirmButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
            }
        }
        // 정렬 선택 문구가 길어져도 라디오 아이콘과 겹치면 안 된다.
        let sheet = MobitBottomSheetViewController(
            titleString: "정렬 방법",
            contentList: [String(repeating: "긴 정렬 기준 ", count: 12), "이름순"],
            sortType: .name,
            callBack: nil
        )
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        // 문구 높이와 아이콘 위치는 표시 계층에서 확인한다.
        let sheetWindow = host(sheet.view, width: 320)
        defer { sheetWindow.isHidden = true; sheetWindow.rootViewController = nil }
        sheet.view.layoutIfNeeded()
        for row in sheet.stackView.arrangedSubviews {
            guard let label = row.subviews.compactMap({ $0 as? UILabel }).first,
                  let image = row.subviews.compactMap({ $0 as? UIImageView }).first else { continue }
            XCTAssertLessThanOrEqual(label.frame.maxX + 9, image.frame.minX)
            XCTAssertGreaterThanOrEqual(row.bounds.height, label.bounds.height + 19)
        }
        attach(sheet.view, name: "sheet-long-rows-320")
    }

    func testAlertLongContentScrollsAcrossWidthsThemesAndTextSizes() throws {
        for width: CGFloat in [320, 393, 440] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for category in [UIContentSizeCategory.small, .accessibilityExtraExtraExtraLarge] {
                    // 실제 앱 문구를 교체하지 않고 긴 동적 내용을 테스트에만 주입한다.
                    let alert = MobitAlertViewController(
                        alertType: .canCancel,
                        title: "안내 내용을 확인해 주세요",
                        content: String(repeating: "테스트용 긴 안내입니다. 여러 줄의 내용을 끝까지 읽고 버튼을 누를 수 있어야 합니다.\n", count: 35),
                        callBack: nil
                    )
                    // 작은·접근성 글자 크기를 컨트롤러 trait로 전달한다.
                    let window = hostAlert(alert, width: width, style: style, category: category)
                    defer { window.isHidden = true; window.rootViewController = nil }
                    // 기존 두 스택의 직접 부모가 완성된 카드다.
                    let card = try XCTUnwrap(alert.buttonStackView.superview)
                    // 카드 전체가 늘어나며 스크롤되는 최종 표시 계층이다.
                    let scroll = try XCTUnwrap(card.superview?.superview as? UIScrollView)
                    XCTAssertEqual(alert.traitCollection.preferredContentSizeCategory, category)
                    XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
                    XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 1)
                    XCTAssertLessThanOrEqual(card.bounds.width, 341)
                    XCTAssertEqual(card.layer.cornerRadius, 24, accuracy: 0.5)
                    XCTAssertGreaterThanOrEqual(alert.confirmButton.bounds.height, 50)
                    XCTAssertEqual(alert.cancelButton.bounds.height, alert.confirmButton.bounds.height, accuracy: 1)
                    XCTAssertEqual(alert.cancelButton.bounds.width, alert.confirmButton.bounds.width, accuracy: 1)
                    XCTAssertTrue(alert.dividerView.isHidden)
                    XCTAssertTrue(alert.buttonDividerView.isHidden)
                    if category.isAccessibilityCategory {
                        XCTAssertGreaterThan(alert.titleLabel.font.pointSize, 20)
                        XCTAssertGreaterThan(alert.contentLabel.font.pointSize, 15)
                        XCTAssertEqual(alert.buttonStackView.axis, .vertical)
                        XCTAssertEqual(alert.cancelButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
                        XCTAssertEqual(alert.confirmButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
                        XCTAssertEqual(alert.confirmButton.frame.minY - alert.cancelButton.frame.maxY, 10, accuracy: 1)
                    } else {
                        XCTAssertLessThan(alert.titleLabel.font.pointSize, 20)
                        XCTAssertLessThan(alert.contentLabel.font.pointSize, 15)
                        XCTAssertEqual(alert.buttonStackView.axis, .horizontal)
                        XCTAssertEqual(alert.confirmButton.frame.minX - alert.cancelButton.frame.maxX, 10, accuracy: 1)
                    }
                    for label in [alert.titleLabel, alert.contentLabel] {
                        // 스크롤이 길이를 수용하고 라벨 자체의 텍스트를 압축하지 않아야 한다.
                        let value = try XCTUnwrap(label)
                        XCTAssertGreaterThanOrEqual(
                            value.bounds.height + 1,
                            value.sizeThatFits(CGSize(width: value.bounds.width, height: .greatestFiniteMagnitude)).height
                        )
                    }
                    assertColor(
                        alert.confirmButton.configuration?.background.backgroundColor ?? alert.confirmButton.backgroundColor,
                        matches: .mobitColors(.accentPrimary),
                        traits: alert.traitCollection
                    )
                    // 밝은 primary를 사용하는 다크 테마에서는 기존 배경색 글자로 대비를 유지한다.
                    let foreground = style == .dark ? UIColor.mobitColors(.backgroundPrimary) : .white
                    assertColor(
                        alert.confirmButton.configuration?.baseForegroundColor ?? alert.confirmButton.titleColor(for: .normal),
                        matches: foreground,
                        traits: alert.traitCollection
                    )
                    assertUnambiguous(alert.view, context: "alert long \(width) \(style.rawValue) \(category.rawValue)")
                    scroll.setContentOffset(.zero, animated: false)
                    alert.view.layoutIfNeeded()
                    // 긴 안내에서도 첫 제목은 스크롤의 시작 영역에서 읽을 수 있어야 한다.
                    let titleFrame = alert.titleLabel.convert(alert.titleLabel.bounds, to: alert.view)
                    // Safe Area 안에서 실제로 보이는 스크롤 표시 영역이다.
                    let viewport = scroll.convert(scroll.bounds, to: alert.view)
                    XCTAssertGreaterThanOrEqual(viewport.minY, alert.view.safeAreaLayoutGuide.layoutFrame.minY + 23)
                    XCTAssertLessThanOrEqual(viewport.maxY, alert.view.safeAreaLayoutGuide.layoutFrame.maxY - 23)
                    XCTAssertGreaterThanOrEqual(titleFrame.minY, viewport.minY - 1)
                    attach(alert.view, name: "alert-long-top-\(Int(width))-\(style.rawValue)-\(category.rawValue)")
                    scroll.setContentOffset(
                        CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height),
                        animated: false
                    )
                    alert.view.layoutIfNeeded()
                    // 마지막 버튼과 카드 하단 여백까지 스크롤로 접근할 수 있어야 한다.
                    let buttonsFrame = alert.buttonStackView.convert(alert.buttonStackView.bounds, to: alert.view)
                    XCTAssertGreaterThanOrEqual(buttonsFrame.minY, viewport.minY - 1)
                    XCTAssertLessThanOrEqual(buttonsFrame.maxY, viewport.maxY - 23)
                    attach(alert.view, name: "alert-long-bottom-\(Int(width))-\(style.rawValue)-\(category.rawValue)")
                    if category.isAccessibilityCategory {
                        alert.configure(alertType: .onlyConfirm, title: "", content: alert.contentLabel.text ?? "", callBack: nil)
                        alert.view.setNeedsLayout()
                        alert.view.layoutIfNeeded()
                        XCTAssertTrue(alert.cancelButton.isHidden)
                        XCTAssertTrue(alert.titleLabel.isHidden)
                        XCTAssertEqual(alert.confirmButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
                        alert.configure(alertType: .canCancel, title: "복원된 제목", content: "복원된 안내", callBack: nil)
                        alert.view.setNeedsLayout()
                        alert.view.layoutIfNeeded()
                        XCTAssertFalse(alert.cancelButton.isHidden)
                        XCTAssertFalse(alert.titleLabel.isHidden)
                        XCTAssertEqual(alert.buttonStackView.axis, .vertical)
                        XCTAssertEqual(alert.cancelButton.bounds.width, alert.buttonStackView.bounds.width, accuracy: 1)
                        // 긴 카드의 이전 스크롤 위치가 짧아진 콘텐츠 밖에 남지 않아야 한다.
                        let maximumOffset = max(0, scroll.contentSize.height - scroll.bounds.height)
                        XCTAssertGreaterThanOrEqual(scroll.contentOffset.y, -1)
                        XCTAssertLessThanOrEqual(scroll.contentOffset.y, maximumOffset + 1)
                        if card.bounds.height <= scroll.bounds.height + 1 {
                            // 카드 전체가 들어오는 경우에는 다시 표시 영역 중앙에 놓인다.
                            let restoredFrame = card.convert(card.bounds, to: alert.view)
                            // 콘텐츠 크기 변경 후 실제 스크롤 표시 영역을 다시 측정한다.
                            let restoredViewport = scroll.convert(scroll.bounds, to: alert.view)
                            XCTAssertGreaterThanOrEqual(restoredFrame.minY, restoredViewport.minY - 1)
                            XCTAssertLessThanOrEqual(restoredFrame.maxY, restoredViewport.maxY + 1)
                            XCTAssertEqual(restoredFrame.midX, restoredViewport.midX, accuracy: 1)
                            XCTAssertEqual(restoredFrame.midY, restoredViewport.midY, accuracy: 1)
                        }
                    }
                }
            }
        }
    }

    func testAlertButtonsDismissBeforeCallingBackExactlyOnce() throws {
        for (alertType, confirmed) in [
            (AlertType.canCancel, false),
            (.canCancel, true),
            (.onlyConfirm, true)
        ] {
            // 실제 모달 표시와 해제 완료 순서까지 확인할 호스트다.
            let presenter = UIViewController()
            // UIKit 표시 계층을 갖는 독립 테스트 창이다.
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.rootViewController = presenter
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            // 버튼 입력 한 번이 중복 결과를 전달하지 않는지 기록한다.
            var results: [Bool] = []
            // dismiss 완료 뒤 기존 Bool 콜백이 호출되어야 한다.
            let completed = expectation(description: "Alert dismissed before callback")
            completed.assertForOverFulfill = true
            // 버튼을 누르기 전에 표시 전환이 끝났음을 확인한다.
            let presented = expectation(description: "Alert presentation completed")
            // 일반 UIViewController에서도 동일한 공통 표시 경로를 사용한다.
            let alert = try XCTUnwrap(presenter.show(
                alertType: alertType,
                title: "알림 검증",
                content: "테스트용 안내입니다.",
                confirmTitle: FuturesText.text("data_retry"),
                cancelTitle: FuturesText.text("common_confirm"),
                completion: { presented.fulfill() },
                callBack: { value in
                    XCTAssertNil(presenter.presentedViewController)
                    results.append(value)
                    completed.fulfill()
                }
            ))
            wait(for: [presented], timeout: 3)
            XCTAssertTrue(presenter.presentedViewController === alert)
            XCTAssertEqual(alert.modalPresentationStyle, .overFullScreen)
            XCTAssertEqual(alert.confirmButton.configuration?.title, FuturesText.text("data_retry"))
            XCTAssertEqual(alert.cancelButton.configuration?.title, FuturesText.text("common_confirm"))
            XCTAssertNil(presenter.show(alertType: .onlyConfirm, content: "중복 안내", callBack: nil))
            // IBAction 연결을 포함하는 실제 사용자 입력 경로다.
            let button = try XCTUnwrap(confirmed ? alert.confirmButton : alert.cancelButton)
            XCTAssertFalse(button.isHidden)
            button.sendActions(for: .touchUpInside)
            button.sendActions(for: .touchUpInside)
            alert.tapOnConfirmButton(alert.confirmButton)
            alert.tapOnCancelButton(alert.cancelButton)
            wait(for: [completed], timeout: 3)
            XCTAssertEqual(results, [confirmed])
            XCTAssertNil(presenter.presentedViewController)
        }
    }

    func testTradeHeaderPreservesRateBeforeCompressingAmount() throws {
        // 등락률보다 긴 절대금액이 먼저 줄어들어야 하는 실제 시세 조합이다.
        let samples: [(price: Double, rate: Double, change: Double)] = [
            (100_000_000, 0.05, 5_000_000),
            (100_000_000, -0.9999, 99_990_000),
            (0.00001234, 0.1234, 0.00000123)
        ]
        for sample in samples {
            // 화면 구독 없이 실제 헤더의 IBOutlet과 포맷을 사용한다.
            let owner = LayoutNibOwner()
            let root = try loadNib("TradeViewController", owner: owner)
            // 짧은 비율은 보존하고 긴 금액의 표시 영역만 압축한다.
            let rate = try XCTUnwrap(owner.outlets["cryptoChangedRate"] as? UILabel)
            // 등락금액의 컨테이너 경계도 함께 검사한다.
            let amount = try XCTUnwrap(owner.outlets["cryptoChangedPrice"] as? UILabel)
            (owner.outlets["cryptoPrice"] as? UILabel)?.text = sample.price.formatTradingValue()
            rate.text = String(format: "%.2f%%", sample.rate * 100)
            amount.text = sample.change.formatTradingValue()
            root.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
            // 헤더도 실제 Safe Area가 있는 표시 계층에서 검사한다.
            let window = host(root, width: 320)
            defer { window.isHidden = true; window.rootViewController = nil }
            root.layoutIfNeeded()
            assertUnambiguous(root, context: "trade header \(sample)")
            XCTAssertGreaterThanOrEqual(rate.bounds.width + 1, rate.intrinsicContentSize.width)
            XCTAssertLessThanOrEqual(rate.frame.maxX + 14, try XCTUnwrap(amount.superview).frame.minX)
        }
    }

    func testHistoryCellFitsMultilineSettlementAndAccessibilityText() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Trait overrides require iOS 17") }
        // BTC 교환손익이 포함된 체결금액과 긴 마켓명을 재현한다.
        let cell = try XCTUnwrap(loadNib("TradeHistoryTableViewCell") as? TradeHistoryTableViewCell)
        cell.marketName.text = "LONG_MARKET_SYMBOL/BTC"
        cell.tradeDate.text = "2026.10.20 12:34:56"
        cell.tradeCryptoPrice.text = "123,456,789.12345678"
        cell.tradeAmount.text = "123,456,789.12345678"
        cell.tradeTotalPrice.text = "123,456,789 원\nBTC 교환손익 +123,456,789 원"
        cell.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        // 셀의 trait 변경과 실제 자동 높이 계산을 같은 표시 계층에서 수행한다.
        let window = host(cell, width: 320)
        defer { window.isHidden = true; window.rootViewController = nil }
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge, .large] {
            window.rootViewController?.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController?.updateTraitsIfNeeded()
            // 줄바꿈과 접근성 축 전환이 끝난 뒤 필요한 높이를 계산한다.
            let size = cell.systemLayoutSizeFitting(
                CGSize(width: 320, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            cell.frame.size.height = size.height
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            assertUnambiguous(cell, context: "history \(category.rawValue)")
            for label in [cell.marketName, cell.tradeDate, cell.tradeCryptoPrice, cell.tradeAmount, cell.tradeTotalPrice] {
                // 긴 숫자와 명시적 두 줄 내용이 잘리지 않아야 한다.
                let value = try XCTUnwrap(label)
                XCTAssertGreaterThanOrEqual(
                    value.bounds.height + 1,
                    value.sizeThatFits(CGSize(width: value.bounds.width, height: .greatestFiniteMagnitude)).height
                )
                XCTAssertLessThanOrEqual(value.convert(value.bounds, to: cell.contentView).maxY, size.height + 1)
            }
            attach(cell, name: "history-long-values-\(category.rawValue)")
        }
    }

    private func assertColor(
        _ actual: UIColor?,
        matches expected: UIColor,
        traits: UITraitCollection,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let actual else {
            XCTFail("Expected a visible color", file: file, line: line)
            return
        }
        // 회색·RGB 색 공간 차이 대신 실제 표시되는 성분을 비교한다.
        var actualComponents = (red: CGFloat(0), green: CGFloat(0), blue: CGFloat(0), alpha: CGFloat(0))
        // 의미 색상은 현재 테마에서 해석한 뒤 비교한다.
        var expectedComponents = (red: CGFloat(0), green: CGFloat(0), blue: CGFloat(0), alpha: CGFloat(0))
        XCTAssertTrue(actual.resolvedColor(with: traits).getRed(&actualComponents.red, green: &actualComponents.green, blue: &actualComponents.blue, alpha: &actualComponents.alpha), file: file, line: line)
        XCTAssertTrue(expected.resolvedColor(with: traits).getRed(&expectedComponents.red, green: &expectedComponents.green, blue: &expectedComponents.blue, alpha: &expectedComponents.alpha), file: file, line: line)
        for (component, expectedComponent) in zip(
            [actualComponents.red, actualComponents.green, actualComponents.blue, actualComponents.alpha],
            [expectedComponents.red, expectedComponents.green, expectedComponents.blue, expectedComponents.alpha]
        ) {
            XCTAssertEqual(component, expectedComponent, accuracy: 0.001, file: file, line: line)
        }
    }

    private func hostAlert(
        _ alert: MobitAlertViewController,
        width: CGFloat,
        style: UIUserInterfaceStyle = .light,
        category: UIContentSizeCategory = .large
    ) -> UIWindow {
        // 실제 컨트롤러에 글자 크기·테마를 전달하는 부모다.
        let container = UIViewController()
        // 작은 화면과 일반 화면의 실제 표시 영역을 제공한다.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: width == 320 ? 568 : 852))
        window.rootViewController = container
        window.overrideUserInterfaceStyle = style
        container.view.frame = window.bounds
        container.addChild(alert)
        container.view.addSubview(alert.view)
        alert.view.frame = container.view.bounds
        alert.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: alert)
        alert.didMove(toParent: container)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        alert.view.layoutIfNeeded()
        return window
    }

    private func host(_ view: UIView, width: CGFloat) -> UIWindow {
        // 외부 크기를 가진 뷰를 화면 생명주기와 분리해 표시한다.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: width == 320 ? 568 : 852))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(view)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func loadNib(_ name: String, owner: LayoutNibOwner? = nil) throws -> UIView {
        // 기본 인스턴스도 메인 액터 안에서 생성한다.
        let nibOwner = owner ?? LayoutNibOwner()
        if name == "MobitBottomSheetViewController" {
            // 빈 스택에는 호출자가 항상 제공하는 정렬 옵션을 실제 경로로 채운다.
            let sheet = MobitBottomSheetViewController(
                titleString: "정렬 방법",
                contentList: ["이름순", "수익률순", "평가금액순"],
                sortType: .name,
                callBack: nil
            )
            nibOwner.outlets["controller"] = sheet
            return sheet.view
        }
        if name == "MoreViewController" {
            // 계좌 카드·광고·메뉴의 콘텐츠 크기를 공급하는 실제 구성 코드를 실행한다.
            let controller = MoreViewController(
                accountsUseCase: MoreAccountsUseCase(
                    spotBalance: { _ in 0 },
                    futuresSnapshot: { FuturesAccountSnapshot(revision: 0, accounts: []) }
                ),
                presentRewardedAd: { _, _ in },
                loadBannerAd: { _ in }
            )
            nibOwner.outlets["controller"] = controller
            return controller.view
        }
        if name == "TradeAverageCalcView" {
            // 초기 숨김과 입력 대상 연결을 포함하는 실제 생성 경로다.
            return TradeAverageCalcView.instanceFromNib(holdingQuantity: 1, holdingAverage: 100, cryptoSymbol: "BTC")
        }
        // File's Owner의 연결을 보존하면서 실제 custom view와 셀을 생성한다.
        let objects = UINib(nibName: name, bundle: Bundle(for: TradeChartView.self))
            .instantiate(withOwner: nibOwner, options: nil)
        // 런타임에 삽입되는 주문 패널이 스크롤 콘텐츠의 높이를 결정한다.
        let root = try XCTUnwrap(objects.compactMap { $0 as? UIView }.first, name)
        if let chart = root as? TradeChartView {
            // symbol이 없으므로 외부 차트를 요청하지 않고 설정 UI만 구성한다.
            chart.configure()
        }
        if let order = root as? TradeOrderView {
            for (index, panelName) in ["TradeBidView", "TradeAskView", "TradeHistoryView"].enumerated() {
                // 실제 주문 탭과 같이 하나의 패널만 표시한다.
                let panel = try loadNib(panelName)
                order.segmentedContainerStackView.addArrangedSubview(panel)
                panel.isHidden = index != 0
            }
        }
        return root
    }

    private func assertUnambiguous(_ view: UIView, context: String) {
        guard !view.isHidden else { return }
        // UIKit 내부 구현 뷰와 외부에서 크기를 제공하는 최상위 뷰는 제외한다.
        if !view.translatesAutoresizingMaskIntoConstraints, view.superview != nil {
            XCTAssertFalse(view.hasAmbiguousLayout, "\(context): \(type(of: view)) \(view.accessibilityIdentifier ?? "") \(view.frame)")
        }
        if view is WKWebView || view is UITableView || view is UICollectionView { return }
        view.subviews.forEach { assertUnambiguous($0, context: context) }
    }

    private func attach(_ view: UIView, name: String) {
        // 잘림·겹침은 제약 모호성 검사만으로 알 수 없으므로 렌더링도 남긴다.
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            view.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
private final class LayoutNibOwner: NSObject {
    // 화면 생명주기 없이 XIB의 연결 대상들을 로드하는 동안 유지한다.
    var outlets: [String: Any] = [:]

    override func setValue(_ value: Any?, forUndefinedKey key: String) {
        outlets[key] = value
    }
}
