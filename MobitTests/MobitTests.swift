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
    func testLocalChartPortfoliosInWebKit() async throws {
        // 실제 사용자 데이터와 분리해 표시 기본값과 재진입을 확인한다.
        let keys = [
            UserDataManager.Keys.tradingViewChartSettings, "funnest.layout.v1.upbit.BTC/KRW", "funnest.indicators.v1",
            "funnest.preferences.v1", "klineChart.preferences.v1",
            "funnest.visibility.spot.v1", "funnest.visibility.futures.v1",
            "klineChart.visibility.spot.v1", "klineChart.visibility.futures.v1",
            "klineChart.indicators.v1", "klineChart.drawings.v2.upbit.BTC/KRW"
        ]
        // 테스트를 마친 뒤 원래 선택을 복원한다.
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        }
        UserDefaults.standard.set([String: String](), forKey: "klineChart.drawings.v2.upbit.BTC/KRW")
        UserDataManager.tradingViewChartSettings.chartProvider = .funnest
        #if DEBUG
        // 전환 검증 중에는 차트 선택 이벤트를 외부로 보내지 않는다.
        let previousEvent = MobitAnalyticsUtil.eventCallBack
        MobitAnalyticsUtil.eventCallBack = { _, _ in }
        defer { MobitAnalyticsUtil.eventCallBack = previousEvent }
        #endif
        // 선택한 한 시간 봉 안의 여러 체결과 마지막 봉 이후의 체결을 구분한다.
        let start: Int64 = 1_760_000_400_000
        // 가격과 수량은 캔들 계산용 원본과 상세 표시용 문자열을 함께 보낸다.
        func fill(_ index: Int, buy: Bool) -> TradeChartPortfolio.Execution {
            .init(
                time: start + Int64(index) * 3_600_000 + 3_000, buy: buy,
                fillPrice: 100_000, fillQuantity: 1, price: "100,000", quantity: "1"
            )
        }
        // 실제 장면에 연결해 WebKit의 차트 그리기와 리사이즈를 실행한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 창을 분리하면 다음 상품에 이전 원장 구독이 남지 않아야 한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        for futures in [false, true] {
            window.overrideUserInterfaceStyle = futures ? .dark : .light
            // 평가값은 차트 시세와 무관하게 계좌의 검증된 시세를 사용한다.
            let order = domesticFuturesOrder(side: .short, margin: 100_000, price: 100_000)
            // 전량 종료를 구독 중인 화면에 전달한다.
            let position = BehaviorSubject<TradeChartPortfolio.Position?>(value: futures
                ? TradeChartPortfolio.futuresPosition(
                    try FuturesCalculator.open(order),
                    quotes: [order.instrument: .init(instrument: order.instrument, price: 95_000, timestamp: 65_000)]
                )
                : .init(entry: .init(100_000), quantity: "2", pnl: "-10,000", rate: "-5%"))
            // 동일한 봉의 매수와 매도, 아직 열리지 않은 봉의 체결을 함께 전달한다.
            let fills = [fill(83, buy: true), fill(83, buy: false), fill(94, buy: false), fill(100, buy: true)]
            // 체결과 포지션의 생명주기가 다른 두 상품에 같은 차트 화면을 사용한다.
            let view = TradeChartView.instanceFromNib(
                symbol: "BTC/KRW",
                exchange: .upbit,
                portfolio: .init(executions: futures ? nil : .just(fills), position: position)
            ) { _, before, _ in
                if before != nil { return [] }
                return (0..<100).map { index in
                    // 화면에서 진입가와 청산가가 모두 보이는 범위로 고정한다.
                    let price = 102_000 + sin(Double(index) / 3 + 3) * 8_000
                    return TradeChartCandle(
                        timestamp: start + Int64(index) * 3_600_000,
                        open: price, high: price + 2_500, low: price - 2_500,
                        close: index == 99 ? 95_000 : price + cos(Double(index) / 3 + 3) * 2_000,
                        volume: Double(index % 17 + 1)
                    )
                }
            }
            view.frame = CGRect(x: 0, y: 0, width: 375, height: 540)
            window.rootViewController?.view.addSubview(view)
            view.screenActive = true
            defer {
                view.screenActive = false
                view.removeFromSuperview()
            }
            try await waitForChart(in: view, expression: """
                typeof widget !== 'undefined' && widget?.chart.bars.length === 100 &&
                portfolio.position?.entry.value === 100000 && document.querySelector('#trade-bar').offsetHeight > 0
            """)
            try await waitForChart(in: view, expression: "document.querySelector('#trade-metrics').childElementCount === 0")
            if futures {
                try await waitForChart(in: view, expression: """
                    portfolio.position.liquidation.value === 110000 && portfolio.position.direction === 'short' &&
                    document.querySelector('#trade-bar').style.getPropertyValue('--entry') === settings.fall
                """)
            } else {
                try await waitForChart(in: view, expression: """
                    executionMarkers(widget.chart.bars, '60', {buy:true,sell:true}).length === 3 &&
                    executionMarkers(widget.chart.bars, '60', {buy:false,sell:true}).length === 2
                """)
                _ = try await view.webView.evaluateJavaScript("document.querySelector('#trade-summary .buy').click()")
                try await waitForChart(in: view, expression: "document.querySelector('#trade-options').innerText.includes('100,000 KRW')")
                _ = try await view.webView.evaluateJavaScript("document.querySelector('#trade-dialog').close()")
            }
            _ = try await view.webView.evaluateJavaScript("""
                document.querySelector('#trade-bar > button').click();
                for (const key of ['pnl', 'rate', 'quantity']) document.querySelector('input[name=' + key + ']').click();
                true
            """)
            try await waitForChart(in: view, expression: """
                document.querySelector('#trade-metrics').childElementCount === 3 &&
                document.querySelector('#trade-metrics .rate').textContent.includes(settings.futures ? '50%' : '-5%')
            """)
            try await attachPortfolio(view, name: futures ? "FuturesOptions" : "SpotOptions")
            _ = try await view.webView.evaluateJavaScript("""
                document.querySelectorAll('#trade-options input').forEach(toggle => toggle.click());
                true
            """)
            try await waitForChart(in: view, expression: """
                !document.querySelector('#trade-metrics').childElementCount &&
                !document.querySelector('#trade-summary').childElementCount && portfolio.position !== null
            """)
            _ = try await view.webView.evaluateJavaScript("""
                document.querySelectorAll('#trade-options input').forEach(toggle => toggle.click());
                true
            """)
            _ = try await view.webView.evaluateJavaScript("document.querySelector('#trade-dialog').close()")
            try await attachPortfolio(view, name: futures ? "FuturesChart" : "SpotChart")
            // 표시는 상품별로 저장하되 기존 지표와 작도에는 원장 내용을 넣지 않는다.
            let key = futures ? "funnest.visibility.futures.v1" : "funnest.visibility.spot.v1"
            XCTAssertEqual(UserDefaults.standard.dictionary(forKey: key)?["quantity"] as? Bool, true)
            view.webView.reload()
            try await waitForChart(in: view, expression: """
                typeof widget !== 'undefined' && widget?.chart.bars.length === 100 &&
                settings.visibility.quantity === true && document.querySelector('#trade-metrics').childElementCount === 3
            """)
            try await chooseChart(.klineChart, in: view)
            try await waitForChart(in: view, expression: """
                typeof chartEngine === 'function' && !!updateBar && chartEngine().getDataList().length === 100 &&
                portfolio.position?.entry.value === 100000 && !document.querySelector('#trade-metrics').childElementCount &&
                (settings.futures ? document.querySelector('.trade-level.liquidation strong')?.textContent.includes('110,000')
                : document.querySelector('.trade-level.average') && !!document.querySelector('.trade-pin'))
            """)
            try await chooseChart(.funnest, in: view)
            try await waitForChart(in: view, expression: """
                typeof widget !== 'undefined' && widget?.chart.bars.length === 100 &&
                document.querySelector('#trade-metrics').childElementCount === 3
            """)
            position.onNext(nil)
            try await waitForChart(in: view, expression: """
                portfolio.position === null && document.querySelector('#trade-metrics').childElementCount === 0 &&
                portfolio.trades.length === (settings.futures ? 0 : 4)
            """)
            view.isHidden = true
            try await waitForChart(in: view, expression: "!settings.active && portfolio.trades.length === 0")
            XCTAssertFalse(position.hasObservers)
        }
    }

    @MainActor
    private func attachPortfolio(_ chart: TradeChartView, name: String) async throws {
        // 시트 표시와 차트 높이 변경이 합성된 프레임을 기다린다.
        _ = try await chart.webView.callAsyncJavaScript(
            "await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))); return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        // WKWebView의 별도 렌더링 프로세스에서 실제 캔버스와 가격선까지 캡처한다.
        let image = try await chart.webView.takeSnapshot(configuration: nil)
        // 축과 라벨의 겹침을 빌드 결과에서 확인한다.
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFunnestSharesIndicatorsAndKeepsMarketDrawings() async throws {
        // 기존 종목별 저장값과 새 공통 지표를 테스트 후 복원한다.
        let keys = [
            UserDataManager.Keys.tradingViewChartSettings, "funnest.indicators.v1", "funnest.preferences.v1",
            "funnest.layout.v1.upbit.BTC/KRW", "funnest.layout.v1.upbit.ETH/BTC", "funnest.layout.v1.bithumb.BTC/KRW"
        ]
        // 테스트 전 설정이 없던 키도 그대로 되돌린다.
        let defaults = UserDefaults.standard
        // nil을 포함한 저장값을 키 순서대로 보관한다.
        let original = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
        }
        UserDataManager.tradingViewChartSettings = .default
        UserDataManager.tradingViewChartSettings.chartProvider = .funnest
        // 서로 다른 지표와 수평선을 가진 이전 버전의 저장값을 재현한다.
        func legacyLayout(period: Int, price: Int) -> String {
            """
            {"version":1,"symbol":"BTC/KRW","chartType":"hollow","settings":{"volume":false,"gridHorizontal":false},
            "view":{"barSpacing":37,"rightOffset":88},"paneWeights":{"volume":7},"indicators":[
              {"id":"ema1","type":"ema","params":{"lines":[{"period":\(period),"source":"close"}]}}
            ],"drawings":{"BTC/KRW":[{"id":"level","type":"horizontal","points":[{"time":1760000000000,"price":\(price)}]}]}}
            """
        }
        defaults.set(legacyLayout(period: 42, price: 101), forKey: "funnest.layout.v1.upbit.BTC/KRW")
        defaults.set(legacyLayout(period: 12, price: 102), forKey: "funnest.layout.v1.bithumb.BTC/KRW")
        // 실제 웹뷰를 서로 다른 거래 상세 화면처럼 전환한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 숨겨 둔 차트의 복귀까지 확인할 테스트 창이다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        func open(_ exchange: Exchange, _ symbol: String) -> TradeChartView {
            // 두 거래소 모두 고정된 캔들로 실제 Funnest 엔진을 실행한다.
            let view = TradeChartView.instanceFromNib(symbol: symbol, exchange: exchange) { _, before, _ in
                guard before == nil else { return [] }
                return [TradeChartCandle(timestamp: 1_760_000_000_000, open: 100, high: 103, low: 99, close: 101, volume: 1)]
            }
            view.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
            window.rootViewController?.view.addSubview(view)
            view.screenActive = true
            return view
        }
        // 먼저 연 종목의 기존 EMA가 다른 종목에서도 복원된다.
        let bitcoin = open(.upbit, "BTC/KRW")
        try await waitForChart(
            in: bitcoin,
            expression: """
                widget?.chart.currentResolution && widget.chart.getIndicators()[0]?.params.lines[0].period === 42 &&
                widget.save().view.barSpacing !== 37 && widget.save().view.rightOffset !== 88 &&
                widget.save().paneWeights.volume !== 7 && widget.save().chartType === "hollow" &&
                widget.chart.getDrawings()[0]?.points[0].price === 101
            """
        )
        bitcoin.screenActive = false
        // 새 종목에는 공통 지표만 표시되고 기존 종목의 선은 보이지 않는다.
        let ether = open(.upbit, "ETH/BTC")
        try await waitForChart(
            in: ether,
            expression: """
                widget?.chart.currentResolution && widget.chart.getIndicators()[0]?.params.lines[0].period === 42 &&
                widget.save().chartType === "hollow" && !widget.chart.settings.volume && !widget.chart.settings.gridHorizontal &&
                widget.chart.getDrawings().length === 0
            """
        )
        _ = try await ether.webView.evaluateJavaScript(
            """
            widget.chart.updateIndicator("ema1", {params:{lines:[{period:55,source:"close"}]}});
            widget.chart.setChartType("line");
            widget.chart.setSettings({volume:true, gridHorizontal:true, invertScale:true});
            true
            """
        )
        ether.screenActive = false
        bitcoin.screenActive = true
        try await waitForChart(
            in: bitcoin,
            expression: """
                widget.chart.getIndicators()[0]?.params.lines[0].period === 55 &&
                widget.save().chartType === "line" && widget.chart.settings.volume && widget.chart.settings.invertScale &&
                widget.chart.getDrawings()[0]?.points[0].price === 101
            """
        )
        _ = try await bitcoin.webView.evaluateJavaScript("widget.chart.setIndicators([]); true")
        bitcoin.screenActive = false
        // 전체 삭제 후 다른 거래소의 이전 지표가 되살아나지 않고 그 거래소의 선만 남는다.
        let bithumb = open(.bithumb, "BTC/KRW")
        try await waitForChart(
            in: bithumb,
            expression: """
                widget?.chart.currentResolution && widget.chart.getIndicators().length === 0 &&
                widget.save().chartType === "line" && widget.chart.settings.gridHorizontal &&
                widget.chart.getDrawings()[0]?.points[0].price === 102
            """
        )
        _ = try await bithumb.webView.evaluateJavaScript("widget.chart.addIndicator('ema'); true")
        bithumb.screenActive = false
        bitcoin.screenActive = true
        try await waitForChart(
            in: bitcoin,
            expression: """
                widget.chart.getIndicators()[0]?.type === 'ema' && widget.chart.getDrawings()[0]?.points[0].price === 101
            """
        )
        bitcoin.screenActive = false
        // 화면 조작값과 공통 설정은 종목별 작도에 중복 저장하지 않는다.
        let stored = try XCTUnwrap(defaults.string(forKey: "funnest.layout.v1.upbit.BTC/KRW"))
        // 기존 좌표와 저장 형식 버전만 남았는지 검증한다.
        let layout = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any])
        XCTAssertEqual(Set(layout.keys), ["version", "drawings"])
    }

    @MainActor
    func testKLineChartSharesPreferencesAndKeepsMarketDrawings() async throws {
        // 두 거래소와 다른 차트의 설정이 섞이지 않게 검사한다.
        let keys = [
            UserDataManager.Keys.tradingViewChartSettings, "klineChart.preferences.v1", "klineChart.indicators.v1",
            "klineChart.drawings.v2.upbit.BTC/KRW", "klineChart.drawings.v2.bithumb.ETH/BTC", "funnest.preferences.v1"
        ]
        // 테스트 중에는 이전 버전의 작도 마이그레이션도 막는다.
        let defaults = UserDefaults.standard
        // 기기에 남아 있던 사용자의 설정을 복원한다.
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
        }
        for key in keys { defaults.removeObject(forKey: key) }
        for key in keys where key.hasPrefix("klineChart.drawings") { defaults.set([String: String](), forKey: key) }
        UserDataManager.tradingViewChartSettings = .default
        UserDataManager.tradingViewChartSettings.chartProvider = .klineChart
        // 실제 설정 메뉴가 표시되는 웹뷰를 사용한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 테마 변경과 이전 화면 복귀를 한 창에서 재현한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer { window.isHidden = true }
        func open(_ exchange: Exchange, _ symbol: String) async throws -> TradeChartView {
            // 거래소 응답에 의존하지 않고 설정과 작도를 비교한다.
            let view = TradeChartView.instanceFromNib(symbol: symbol, exchange: exchange) { _, before, _ in
                guard before == nil else { return [] }
                return [TradeChartCandle(timestamp: 1_760_000_000_000, open: 100, high: 103, low: 99, close: 101, volume: 1)]
            }
            view.frame = CGRect(x: 0, y: 0, width: 375, height: 550)
            window.rootViewController?.view.addSubview(view)
            view.screenActive = true
            try await waitForChart(in: view, expression: "!!updateBar")
            return view
        }
        // 설정 창에서 빈 봉을 고르고 격자를 끈 뒤 작도와 지표를 추가한다.
        let bitcoin = try await open(.upbit, "BTC/KRW")
        // 기본값 복원 뒤에도 같은 설정 창을 다시 사용한다.
        let editStyles = """
            document.querySelector('.klinecharts-pro-period-bar > .tools:nth-last-child(3)').click();
            for (let i = 0; i < 2; i++) document.querySelectorAll('.klinecharts-pro-setting-modal-content .klinecharts-pro-select')[i].querySelectorAll('li')[1].click();
            for (let i = 0; i < 6; i++) document.querySelectorAll('.klinecharts-pro-setting-modal-content .klinecharts-pro-switch')[i].click();
            true
            """
        _ = try await bitcoin.webView.evaluateJavaScript(editStyles)
        _ = try await bitcoin.webView.evaluateJavaScript(
            """
            chartEngine().createIndicator({name:'EMA',calcParams:[42]}, true, {id:'candle_pane'});
            chartEngine().createOverlay({name:'horizontalStraightLine',id:'btc-only',points:[{timestamp:1760000000000,value:101}]});
            true
            """
        )
        // 사용자 설정은 테마 변경이나 봉 간격 전환에도 유지된다.
        let customized = """
            chart.getStyles().candle.type === 'candle_stroke' && !chart.getStyles().grid.show &&
            chart.getStyles().yAxis.type === 'percentage' && chart.getStyles().yAxis.reverse &&
            !chart.getStyles().candle.priceMark.last.show && !chart.getStyles().candle.priceMark.high.show &&
            !chart.getStyles().candle.priceMark.low.show && chart.getStyles().indicator.lastValueMark.show
            """
        // 설정 창에서 변경되지 않은 항목을 실패 메시지에 표시한다.
        let styles = try await bitcoin.webView.evaluateJavaScript("JSON.stringify(chartPreferences(chart.getStyles()))")
        // 각 설정은 메뉴를 누르는 즉시 엔진에 반영된다.
        let applied = try await bitcoin.webView.evaluateJavaScript(customized) as? Bool
        XCTAssertEqual(applied, true, String(describing: styles))
        window.overrideUserInterfaceStyle = .dark
        try await waitForChart(in: bitcoin, expression: "chart.getTheme() === 'dark' && " + customized)
        // 테마 전환 시 Pro가 사용자가 바꾼 값을 기본값으로 덮어쓰면 안 된다.
        let resetStyles = "document.querySelector('.klinecharts-pro-modal .klinecharts-pro-button').click(); true"
        _ = try await bitcoin.webView.evaluateJavaScript(resetStyles)
        try await waitForChart(in: bitcoin, expression: "chart.getStyles().candle.type === 'candle_solid' && chart.getStyles().grid.show")
        _ = try await bitcoin.webView.evaluateJavaScript(editStyles)
        bitcoin.intervalButtons[2].sendActions(for: .touchUpInside)
        try await waitForChart(in: bitcoin, expression: "!!updateBar && settings.interval === '240' && " + customized)
        bitcoin.screenActive = false
        // 다른 종목에서도 같은 지표와 스타일을 보지만 원래 종목의 선은 보이지 않는다.
        let ether = try await open(.bithumb, "ETH/BTC")
        try await waitForChart(
            in: ether,
            expression: customized + " && !chartEngine().getOverlayById('btc-only') && chartEngine().getIndicatorByPaneId('candle_pane','EMA')?.calcParams[0] === 42"
        )
        _ = try await ether.webView.evaluateJavaScript(
            """
            document.querySelector('.klinecharts-pro-period-bar > .tools:nth-last-child(3)').click();
            document.querySelector('.klinecharts-pro-modal .klinecharts-pro-button').click();
            chartEngine().removeIndicator('candle_pane','EMA');
            true
            """
        )
        ether.screenActive = false
        bitcoin.screenActive = true
        try await waitForChart(
            in: bitcoin,
            expression: """
                !!updateBar && chart.getStyles().candle.type === 'candle_solid' && chart.getStyles().grid.show &&
                !chartEngine().getIndicatorByPaneId('candle_pane','EMA') && !!chartEngine().getOverlayById('btc-only')
            """
        )
        XCTAssertNil(defaults.string(forKey: "funnest.preferences.v1"))
        bitcoin.screenActive = false
    }

    @MainActor
    func testChartProvidersSwitchAndRestoreInWebKit() async throws {
        // 다른 테스트와 시뮬레이터 사용자의 설정을 보존한다.
        let keys = [
            UserDataManager.Keys.tradingViewChartSettings, UserDataManager.Keys.hasSeenFunnestChartTip,
            "funnest.preferences.v1", "klineChart.preferences.v1",
            "funnest.layout.v1.bithumb.BTC/KRW", "funnest.indicators.v1",
            "klineChart.indicators.v1", "klineChart.drawings.v2.bithumb.BTC/KRW"
        ]
        // 원래 값이 없던 키도 테스트 후에 제거한다.
        let original = keys.map { UserDefaults.standard.object(forKey: $0) }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, original) { UserDefaults.standard.set(value, forKey: key) }
        }

        UserDefaults.standard.set([String: String](), forKey: "klineChart.drawings.v2.bithumb.BTC/KRW")
        #if DEBUG
        // 테스트에서는 Firebase 전송을 차단하고 차트가 바뀔 때만 기록되는지 확인한다.
        let previous = MobitAnalyticsUtil.eventCallBack
        // 화면을 다시 그려도 선택 이벤트가 중복되지 않아야 한다.
        var selections: [String] = []
        MobitAnalyticsUtil.eventCallBack = { name, values in
            if name == "mobit_click_event", let provider = values["chart_provider"] as? String { selections.append(provider) }
        }
        defer { MobitAnalyticsUtil.eventCallBack = previous }
        #endif

        // 거래소 응답만 고정하고 실제 Funnest 번들과 브리지를 실행한다.
        let view = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .bithumb) { interval, before, count in
            if let before, before.timeIntervalSince1970 < 1_760_400_000 { return [] }
            // 봉 변경과 2초 갱신을 구분하는 종가다.
            let price = interval == .hour1 ? 1200.0 : 2400.0
            return (max(0, 100 - count)..<100).map { index in
                TradeChartCandle(
                    timestamp: 1_760_000_000_000 + Int64(index) * 3_600_000,
                    open: price, high: price + 20, low: price - 10,
                    close: price + (count == 2 ? 12 : 10), volume: 0.45
                )
            }
        }
        // 봉 간격이 iOS 캘린더 이벤트 링크로 바뀌면 안 된다.
        XCTAssertFalse(view.webView.configuration.dataDetectorTypes.contains(.calendarEvent))
        // 실제 화면과 동일하게 WKWebView를 창에 부착한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 전체화면 전환과 다크 모드 변경도 같은 창에서 확인한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer {
            view.screenActive = false
            window.isHidden = true
        }
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
        // 원격 CDN 없이 TradingView에 넘기는 거래소와 간격을 확인한다.
        view.webView.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.TradingView = { widget: function(options) { window.testWidget = options; } };",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        window.rootViewController?.view.addSubview(view)
        view.screenActive = true
        // 선택 이력이 없을 때 차트를 열기만 해서는 사용자 선택을 기록하지 않는다.
        XCTAssertEqual(view.selectedProvider, .funnest)
        XCTAssertEqual(view.providerButton.currentTitle, "Funnest")
        XCTAssertNil(UserDataManager.tradingViewChartSettings.chartProvider)
        try await waitForChart(in: view, expression: "typeof Funnest !== 'undefined' && widget?.chart.bars.length === 100")
        try await chooseChart(.tradingView, in: view)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.chartProvider, .tradingView)
        try await waitForChart(in: view, expression: "window.testWidget?.symbol === 'BITHUMB:BTCKRW' && testWidget.interval === '60'")
        try await chooseChart(.funnest, in: view)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.chartProvider, .funnest)
        try await waitForChart(in: view, expression: """
            typeof Funnest !== 'undefined' && widget?.chart.bars.length === 100 && widget.save().symbol === 'BTC/KRW' &&
            settings.exchange === 'BITHUMB' && widget.chart.currentResolution === '60' &&
            document.querySelector('.fnc-attribution')?.offsetWidth > 0 && document.querySelector('canvas')?.width > 0
        """)
        try await waitForChart(in: view, expression: "widget.chart.bars.at(-1).close === 1212")
        _ = try await view.webView.evaluateJavaScript("""
            window.initialChart = widget.chart;
            widget.chart.addIndicator('ema');
            widget.chart.addDrawing({type:'horizontal', points:[{time:widget.chart.bars[50].time, price:1205}]});
            true
        """)
        view.intervalButtons[2].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: """
            widget.chart === initialChart && widget.chart.currentResolution === '240' &&
            widget.chart.bars.at(-1).open === 2400 && widget.chart.getDrawings().length === 1
        """)
        window.overrideUserInterfaceStyle = .dark
        try await waitForChart(in: view, expression: "document.querySelector('.fnc-root')?.dataset.colorScheme === 'dark'")
        _ = try await view.webView.evaluateJavaScript("document.querySelector('.fnc-btn-fullscreen').click()")
        try await waitForChart(in: view, expression: "settings.fullScreen && widget.chart === initialChart")
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        try await waitForChart(in: view, expression: "!settings.fullScreen && widget.chart === initialChart")
        view.isHidden = true
        try await waitForChart(in: view, expression: "!settings.active")
        view.isHidden = false
        try await chooseChart(.klineChart, in: view)
        try await waitForChart(in: view, expression: """
            typeof chartEngine === 'function' && !!updateBar && settings.interval === '240' &&
            chartEngine().getDataList().length === 100 && !chartEngine().getIndicatorByPaneId('candle_pane','EMA') &&
            typeof Funnest === 'undefined' && settings.theme === 'dark'
        """)
        _ = try await view.webView.evaluateJavaScript("""
            chartEngine().createIndicator({name:'EMA',calcParams:[42]}, true, {id:'candle_pane'});
            chartEngine().createOverlay({name:'horizontalStraightLine',id:'k-test',points:[{timestamp:1760180000000,value:2410}]});
            true
        """)
        try await waitForChart(in: view, expression: "!!chartEngine().getOverlayById('k-test')")
        view.intervalButtons[1].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: """
            settings.interval === '60' && !!updateBar && chartEngine().getDataList().at(-1).open === 1200 &&
            chartEngine().getIndicatorByPaneId('candle_pane','EMA')?.calcParams[0] === 42 &&
            !!chartEngine().getOverlayById('k-test')
        """)
        try await chooseChart(.klineChart, in: view)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.chartProvider, .klineChart)
        // 주기를 바꾼 후에도 저장한 작도를 전체화면에서 유지한다.
        view.intervalButtons[2].sendActions(for: .touchUpInside)
        try await waitForChart(in: view, expression: "!!updateBar && settings.interval === '240'")
        _ = try await view.webView.evaluateJavaScript("document.querySelector('#chart-fullscreen').click()")
        try await waitForChart(in: view, expression: "settings.fullScreen && !!chartEngine().getOverlayById('k-test')")
        window.rootViewController?.presentedViewController?.dismiss(animated: false)
        try await waitForChart(in: view, expression: "!settings.fullScreen && !!chartEngine().getOverlayById('k-test')")
        try await chooseChart(.tradingView, in: view)
        try await waitForChart(in: view, expression: "window.testWidget?.interval === '240' && typeof Funnest === 'undefined'")
        try await chooseChart(.funnest, in: view)
        try await waitForChart(in: view, expression: """
            typeof Funnest !== 'undefined' && widget?.chart.currentResolution === '240' &&
            widget.chart.getDrawings()[0]?.points[0].price === 1205 &&
            widget.chart.getIndicators().some(item => item.type === 'ema')
        """)
        #if DEBUG
        XCTAssertEqual(selections, ["tradingView", "funnest", "klineChart", "tradingView", "funnest"])
        #endif
    }

    @MainActor
    private func chooseChart(_ provider: UserDataManager.TradingViewChartSettings.Provider, in view: TradeChartView) async throws {
        // 실제 선택 시트를 통해 웹뷰와 설정을 함께 바꾼다.
        let owner = try XCTUnwrap(view.window?.rootViewController)
        view.providerButton.sendActions(for: .touchUpInside)
        // 화면 전환 중에 다른 모달이 입력을 가로채지 않도록 한다.
        let sheet = try XCTUnwrap(owner.presentedViewController as? TradeChartProviderViewController)
        for _ in 0..<60 where sheet.isBeingPresented {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        // 표시에 쓰는 언어와 무관하게 각 차트의 버튼을 찾는다.
        func buttons(in node: UIView) -> [UIButton] {
            if let button = node as? UIButton {
                return [button]
            }
            return node.subviews.flatMap { buttons(in: $0) }
        }
        // 도움말과 실제 차트 선택 버튼을 구분한다.
        let controls = buttons(in: sheet.view)
        // 선택한 차트만 체크되고 모든 항목이 한 번씩 노출된다.
        let options = controls.filter { $0.accessibilityIdentifier?.hasPrefix("chart.provider.") == true }
        XCTAssertEqual(
            options.map(\.accessibilityIdentifier),
            ["chart.provider.funnest", "chart.provider.klineChart", "chart.provider.tradingView"]
        )
        XCTAssertEqual(options.filter { $0.accessibilityTraits.contains(.selected) }.count, 1)
        XCTAssertEqual(
            options.first { $0.accessibilityTraits.contains(.selected) }?.accessibilityIdentifier,
            "chart.provider." + view.selectedProvider.rawValue
        )
        for option in options {
            // 전환 후에도 추천 표시는 Funnest에만 남는다.
            let recommended = option.accessibilityLabel?.contains(FuturesText.text("settings_palette_recommended"))
            XCTAssertEqual(recommended, option.accessibilityIdentifier == "chart.provider.funnest")
            // 그룹 제목을 건너뛰어도 VoiceOver에서 차트별 거래 연동 여부를 확인할 수 있다.
            let external = option.accessibilityIdentifier == "chart.provider.tradingView"
            // 화면에 보이는 그룹 제목을 접근성 설명에도 사용한다.
            let group = FuturesText.text(external ? "chart_group_external" : "chart_group_local")
            XCTAssertTrue(option.accessibilityValue?.hasPrefix(group) == true)
        }
        if provider == .tradingView {
            // 라이트 및 다크 모드에서 설명과 선택 표시가 잘리지 않는지 확인한다.
            let image = UIGraphicsImageRenderer(bounds: sheet.view.bounds).image { _ in
                sheet.view.drawHierarchy(in: sheet.view.bounds, afterScreenUpdates: true)
            }
            // 시트만 캡처해서 다른 창의 정보를 제외한다.
            let attachment = XCTAttachment(image: image)
            attachment.name = sheet.traitCollection.userInterfaceStyle == .dark ? "chart-provider-dark" : "chart-provider-light"
            attachment.lifetime = .keepAlways
            add(attachment)
            if view.selectedProvider == .funnest {
                // 저장 안내를 닫아도 차트와 선택 시트가 그대로 유지돼야 한다.
                let help = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "chart.storageHelp" })
                XCTAssertEqual(help.accessibilityLabel, FuturesText.text("chart_settings_info_title"))
                XCTAssertGreaterThanOrEqual(help.bounds.width, 44)
                XCTAssertGreaterThanOrEqual(help.bounds.height, 44)
                help.sendActions(for: .touchUpInside)
                // 실제 안내 문구와 확인 버튼의 동작을 검사한다.
                let alert = try XCTUnwrap(sheet.presentedViewController as? MobitAlertViewController)
                for _ in 0..<60 where alert.isBeingPresented {
                    try await Task.sleep(nanoseconds: 30_000_000)
                }
                XCTAssertEqual(alert.contentLabel.text, FuturesText.text("chart_settings_info_message"))
                alert.confirmButton.sendActions(for: .touchUpInside)
                for _ in 0..<60 where sheet.presentedViewController != nil {
                    try await Task.sleep(nanoseconds: 30_000_000)
                }
                XCTAssertNil(sheet.presentedViewController)
                XCTAssertTrue(owner.presentedViewController === sheet)
                XCTAssertEqual(view.selectedProvider, .funnest)
            }
        }
        // 선택 이벤트가 시트를 닫은 뒤에만 다음 동작을 실행한다.
        let button = try XCTUnwrap(options.first { $0.accessibilityIdentifier == "chart.provider." + provider.rawValue })
        button.sendActions(for: .touchUpInside)
        for _ in 0..<60 where owner.presentedViewController != nil {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertNil(owner.presentedViewController)
        XCTAssertEqual(view.providerButton.currentTitle, provider.title)
        XCTAssertEqual(view.selectedProvider, provider)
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
            "[settings?.active, settings?.theme, settings?.fullScreen, typeof Funnest, document.body.innerText.slice(0, 160), typeof window.updateChart].join(' / ')"
        )
        XCTFail("Chart did not become ready: \(expression), \(String(describing: info))")
        throw URLError(.timedOut)
    }

    @MainActor
    func testKLineChartRecoversDamagedLayout() async throws {
        // 정상 작도를 편집할 때 손상된 항목과 지표 원본은 보존한다.
        let drawings = "klineChart.drawings.v2.upbit.BTC/KRW"
        // 지표 전체를 읽지 못한 경우와 일부만 손상된 경우를 구분한다.
        let indicators = "klineChart.indicators.v1"
        // 기존 시뮬레이터 설정에 영향을 주지 않는다.
        let keys = [UserDataManager.Keys.tradingViewChartSettings, drawings, indicators, indicators + ".backup", "klineChart.preferences.v1"]
        // 테스트 전 사용자 상태를 복원한다.
        let defaults = UserDefaults.standard
        // 키가 없었던 경우도 복원한다.
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        UserDataManager.tradingViewChartSettings = .default
        UserDataManager.tradingViewChartSettings.chartProvider = .klineChart
        defaults.set("{", forKey: "klineChart.preferences.v1")
        defaults.set("[", forKey: indicators)
        defaults.set(
            [
                "broken": "{", "invalid": #"{"id":"invalid","name":"horizontalStraightLine","points":[null]}"#,
                "ok": #"{"id":"ok","name":"horizontalStraightLine","points":[{"timestamp":1760000000000,"value":101}]}"#
            ],
            forKey: drawings
        )
        // 손상된 설정으로도 캔들이 표시되는지 실제 번들에서 확인한다.
        let view = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .upbit) { _, before, _ in
            before == nil ? [TradeChartCandle(timestamp: 1_760_000_000_000, open: 100, high: 103, low: 99, close: 101, volume: 1)] : []
        }
        // WebKit이 화면에서 초기화되도록 창에 붙인다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 재진입 때 같은 저장소로 문서를 다시 읽는다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer {
            view.screenActive = false
            window.isHidden = true
        }
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 540)
        window.rootViewController?.view.addSubview(view)
        view.screenActive = true
        try await waitForChart(
            in: view,
            expression: """
                !!updateBar && chartEngine().getDataList().length === 1 && !!chartEngine().getOverlayById('ok') &&
                !chartEngine().getOverlayById('invalid') && !!chartEngine().getIndicatorByPaneId('candle_pane','MA')
            """
        )
        XCTAssertEqual(defaults.string(forKey: indicators), "[")
        _ = try await view.webView.evaluateJavaScript("chartEngine().removeOverlay('ok'); chartEngine().removeIndicator('candle_pane','MA'); true")
        // 브리지에 앞서 보낸 저장 요청 처리가 끝날 때까지 기다린다.
        _ = try await view.webView.callAsyncJavaScript(
            "await window.webkit.messageHandlers.tradeChart.postMessage({action:'load',interval:settings.interval}); return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertEqual(defaults.string(forKey: indicators + ".backup"), "[")
        XCTAssertEqual(defaults.dictionary(forKey: drawings)?["broken"] as? String, "{")
        XCTAssertNil(defaults.dictionary(forKey: drawings)?["ok"])
        defaults.set(#"[null,{"name":"MA","main":true,"lines":[null]},{"name":"EMA","main":true,"calcParams":[42]}]"#, forKey: indicators)
        view.webView.reload()
        try await waitForChart(
            in: view,
            expression: "!!updateBar && chartEngine().getIndicatorByPaneId('candle_pane','EMA')?.calcParams[0] === 42"
        )
        defaults.set("[]", forKey: indicators)
        view.webView.reload()
        try await waitForChart(in: view, expression: "!!updateBar && chartEngine().getIndicatorByPaneId().size === 0")
    }

    @MainActor
    func testLocalChartCandleRecovery() async throws {
        // 차트마다 같은 시세 흐름과 초기 설정을 사용한다.
        let keys = [
            UserDataManager.Keys.tradingViewChartSettings, "funnest.layout.v1.upbit.BTC/KRW", "funnest.indicators.v1",
            "funnest.preferences.v1", "klineChart.preferences.v1", "klineChart.indicators.v1", "klineChart.drawings.v2.upbit.BTC/KRW"
        ]
        // 기존 설정과 작도를 테스트 후 복원한다.
        let defaults = UserDefaults.standard
        // 키가 없었던 경우도 복원한다.
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set([String: String](), forKey: "klineChart.drawings.v2.upbit.BTC/KRW")
        // 타이머에 의존하지 않고 스크립트에서 직접 같은 갱신 함수를 호출한다.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // 두 엔진을 순서대로 같은 크기에서 검증한다.
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        for provider in [UserDataManager.TradingViewChartSettings.Provider.funnest, .klineChart] {
            UserDataManager.tradingViewChartSettings.chartProvider = provider
            // 첫 조회 이후 장단기 누락과 응답 실패를 같은 캔들로 재현한다.
            let view = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .upbit) { _, before, _ in
                guard before == nil else { return [] }
                return (0..<100).map { index in
                    TradeChartCandle(
                        timestamp: 1_760_000_000_000 + Int64(index) * 3_600_000,
                        open: 100,
                        high: 103,
                        low: 99,
                        close: 101,
                        volume: 1
                    )
                }
            }
            defer {
                view.screenActive = false
                view.removeFromSuperview()
            }
            view.frame = CGRect(x: 0, y: 0, width: 375, height: 540)
            window.rootViewController?.view.addSubview(view)
            view.screenActive = true
            try await waitForChart(in: view, expression: provider == .funnest ? "!!subscription" : "!!updateBar")
            // 폴링과 동일한 경로에서 두 번째 요청 실패 시 기존 화면도 검사한다.
            let results = try await view.webView.callAsyncJavaScript(
                """
                const funnest = typeof widget !== 'undefined';
                const data = () => funnest ? widget.chart.bars : chartEngine().getDataList();
                const stamp = bar => bar.time ?? bar.timestamp;
                const refresh = () => funnest ? subscription.refresh() : refreshLatest();
                const start = stamp(data()[0]);
                const requests = [], results = [];
                let end = 99, response;
                const fetch = async count => {
                  requests.push(count);
                  if (response === 'empty') return [];
                  if (response === 'offline' && count === 200) throw new Error('offline');
                  if (response === 'partial' && count === 200) count = 2;
                  return Array.from({length: count}, (_, i) => ({
                    [funnest ? 'time' : 'timestamp']: start + (end - count + i + 1) * 3600000,
                    open:100, high:103, low:99, close:102, volume:2
                  }));
                };
                if (funnest) fetchBars = (_, count) => fetch(count);
                else fetchPage = fetch;
                for (const [index, mode] of [[100],[105],[500,'empty'],[500,'offline'],[500,'partial'],[500]]) {
                  end = index;
                  response = mode;
                  await refresh();
                  const bars = data();
                  results.push([requests.splice(0).join(','), bars.length, (stamp(bars[0])-start)/3600000,
                    (stamp(bars.at(-1))-start)/3600000].join('/'));
                }
                return results;
                """,
                arguments: [:],
                in: nil,
                contentWorld: .page
            ) as? [String]
            XCTAssertEqual(
                results,
                [
                    "2/101/0/100", "2,200/106/0/105", "2/106/0/105",
                    "2,200/106/0/105", "2,200/106/0/105", "2,200/200/301/500"
                ],
                provider.rawValue
            )
            try await checkCandleStatus(in: view)
        }
    }

    @MainActor
    private func checkCandleStatus(in view: TradeChartView) async throws {
        // 지연 시간만 제어하고 실제 차트의 자동 갱신과 버튼 동작을 검증한다.
        let states = try await view.webView.callAsyncJavaScript(
            """
            const funnest = typeof widget !== 'undefined';
            const refresh = () => funnest ? subscription.refresh() : refreshLatest();
            const bars = (funnest ? widget.chart.bars : chartEngine().getDataList()).slice(-2);
            const originalSet = window.setTimeout, originalClear = window.clearTimeout;
            const originalFetch = funnest ? fetchBars : fetchPage;
            const alarms = new Map();
            const states = [];
            const current = () => document.querySelector('.candle-status:not([hidden])')?.dataset.state ?? 'normal';
            let requests = 0, response = bars;
            const fetch = async () => { requests++; return response; };
            if (funnest) fetchBars = fetch;
            else fetchPage = fetch;
            try {
              window.setTimeout = (fn, ms, ...args) => {
                if (ms !== 10000 && ms !== 30000) return originalSet(fn, ms, ...args);
                alarms.set(ms, fn);
                return -ms;
              };
              window.clearTimeout = id => alarms.delete(-id) || originalClear(id);
              await refresh();
              const firstAlarm = alarms.get(10000);
              await refresh();
              states.push(firstAlarm && firstAlarm !== alarms.get(10000) ? current() : 'unchanged price rejected');
              const staleAlarm = alarms.get(10000);
              response = [bars[0]];
              await refresh();
              response = [];
              await refresh();
              states.push(staleAlarm === alarms.get(10000) ? current() : 'stale or empty response accepted');
              alarms.get(10000)();
              states.push(current());
              const button = document.querySelector('.candle-status button');
              const previous = requests;
              button.click();
              button.click();
              states.push(current(), String(requests - previous));
              await new Promise(done => originalSet(done, 0));
              states.push(current());
              alarms.get(30000)();
              states.push(current());
              response = bars;
              button.click();
              await new Promise(done => originalSet(done, 0));
              states.push(current());
              alarms.get(10000)();
              window.updateChart({...settings, active:false});
              states.push(current(), String(alarms.size));
              return states;
            } finally {
              if (funnest) fetchBars = originalFetch;
              else fetchPage = originalFetch;
              window.setTimeout = originalSet;
              window.clearTimeout = originalClear;
            }
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String]
        XCTAssertEqual(
            states,
            ["normal", "normal", "delayed", "retrying", "1", "delayed", "failed", "normal", "normal", "0"],
            view.selectedProvider.rawValue
        )
    }

    func testChartProviderRestoresPreviousKeys() {
        // 원본 데이터를 그대로 복구해 선택 및 간격 테스트가 다른 검사에 영향을 주지 않는다.
        let key = UserDataManager.Keys.tradingViewChartSettings
        // 키가 없던 경우에도 초기 상태를 유지한다.
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        // KLineChart 브랜치에서 사용하던 선택과 바로가기 순서를 복원한다.
        let legacy = #"{"provider":"klineChart","interval":"240","theme":"dark","showsToolbar":true,"preferredIntervals":["1","5","60","240"]}"#
        UserDefaults.standard.set(Data(legacy.utf8), forKey: key)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.chartProvider, .klineChart)
        UserDataManager.tradingViewChartSettings.chartProvider = .funnest
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.chartProvider, .funnest)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.interval, .hour4)
        XCTAssertEqual(UserDataManager.tradingViewChartSettings.quickIntervals, [.minute1, .minute5, .hour1, .hour4])
    }

    func testChartIntervalShortcutsKeepPreviousSettings() throws {
        // 바로가기 설정이 없던 앱의 월봉 선택을 보존한다.
        let legacy = #"{"interval":"1M","theme":"dark","showsToolbar":true}"#
        // 이전 버전의 설정은 기본 바로가기와 함께 복구한다.
        var settings = try JSONDecoder().decode(UserDataManager.TradingViewChartSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(settings.interval, .month1)
        XCTAssertNil(settings.chartProvider)
        XCTAssertEqual(settings.quickIntervals, [.minute15, .hour1, .hour4, .day1])
        settings.preferredIntervals = [.minute1, .minute1, .minute10, .hour1]
        XCTAssertEqual(settings.quickIntervals, [.minute15, .hour1, .hour4, .day1])
        settings.preferredIntervals = [.minute1, .minute3, .minute10, .minute30]
        XCTAssertEqual(settings.quickIntervals, [.minute1, .minute3, .minute10, .minute30])
    }

    @MainActor
    func testChartDefaultPreservesSavedProviderAndInterval() {
        // 저장된 직접 선택과 차트 종류가 없던 구버전 설정을 모두 확인한다.
        let key = UserDataManager.Keys.tradingViewChartSettings
        // 기존 설정을 복원해 다른 차트 테스트와 분리한다.
        let original = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        for (selection, expected) in [
            ("", UserDataManager.TradingViewChartSettings.Provider.funnest),
            (#""provider":"klineChart","#, .klineChart),
            (#""chartProvider":"tradingView","#, .tradingView)
        ] {
            // 실제 저장 키를 통해 새 거래 화면에서도 봉 간격이 유지되는지 검사한다.
            let json = "{\(selection)\"interval\":\"240\",\"theme\":\"dark\",\"showsToolbar\":true}"
            UserDefaults.standard.set(Data(json.utf8), forKey: key)
            // 창에 연결하기 전에도 복구한 차트와 간격이 툴바에 반영된다.
            let chart = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .upbit) { _, _, _ in [] }
            XCTAssertEqual(chart.selectedProvider, expected)
            XCTAssertEqual(chart.providerButton.currentTitle, expected.title)
            XCTAssertTrue(chart.intervalButtons[2].isSelected)
        }
    }

    @MainActor
    func testChartPickerKeepsNamesAndRecommendationVisible() throws {
        // 접근성 이름만으로는 화면의 말줄임을 찾을 수 없어 실제 라벨을 확인한다.
        func labels(in node: UIView) -> [UILabel] {
            if let label = node as? UILabel { return [label] }
            return node.subviews.flatMap { labels(in: $0) }
        }
        for width: CGFloat in [320, 375, 402] {
            // 추천 문구와 체크 아이콘이 동시에 있는 경우를 검사한다.
            let sheet = TradeChartProviderViewController(selected: .funnest) { _ in }
            sheet.prepareSheet(for: width)
            sheet.view.frame = CGRect(origin: .zero, size: sheet.preferredContentSize)
            sheet.view.layoutIfNeeded()
            // 공통 기능은 같은 그룹 안에서 한 번만 표시한다.
            let visibleLabels = labels(in: sheet.view)
            for key in ["chart_group_local", "chart_group_external"] {
                XCTAssertEqual(visibleLabels.filter { $0.text == FuturesText.text(key) }.count, 1)
            }
            for name in ["Funnest", "KLineChart", "TradingView", FuturesText.text("settings_palette_recommended")] {
                // 차트 이름과 추천 문구가 한 줄에 들어갈 공간을 확보해야 한다.
                let label = try XCTUnwrap(visibleLabels.first { $0.text == name })
                XCTAssertGreaterThanOrEqual(label.bounds.width + 1, label.intrinsicContentSize.width, name)
                XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.font.lineHeight, name)
            }
        }
    }

    @MainActor
    func testTradeChartToolbarKeepsModesAndIntervalsOnOneRow() throws {
        // 화면 폭에 따른 기본 바로가기 배치를 저장된 사용자 설정과 분리한다.
        let previous = UserDataManager.tradingViewChartSettings
        defer { UserDataManager.tradingViewChartSettings = previous }
        UserDataManager.tradingViewChartSettings = .default
        // 기본 차트보다 이름이 긴 TradingView를 기준으로 툴바 폭을 검증한다.
        UserDataManager.tradingViewChartSettings.chartProvider = .tradingView
        // 창에 연결하지 않아 시세 요청 없이 실제 차트 설정을 표시한다.
        let chart = TradeChartView.instanceFromNib(symbol: "BTC/KRW", exchange: .upbit) { _, _, _ in [] }
        // 좁은 폭에서도 전체 이름과 더보기 버튼을 고정한다.
        let provider = try XCTUnwrap(chart.providerButton)
        // 시트에서 바로가기를 바꿔도 전체 목록은 항상 열 수 있어야 한다.
        let more = try XCTUnwrap(chart.intervalMoreButton)
        XCTAssertEqual(provider.currentTitle, "TradingView")
        XCTAssertEqual(provider.accessibilityValue, provider.currentTitle)
        XCTAssertNotNil(provider.currentImage)
        XCTAssertEqual(chart.intervalButtons.count, 4)
        XCTAssertEqual((chart.intervalButtons + [more]).filter(\.isSelected).count, 1)

        for width: CGFloat in [320, 375, 393, 768] {
            chart.frame = CGRect(x: 0, y: 0, width: width, height: 600)
            chart.layoutIfNeeded()
            XCTAssertLessThanOrEqual(more.frame.maxX, width)
            for button in [provider, more] + chart.intervalButtons {
                XCTAssertFalse(button.hasAmbiguousLayout)
                XCTAssertEqual(button.convert(button.bounds, to: chart).midY, provider.frame.midY, accuracy: 1)
                XCTAssertGreaterThanOrEqual(button.bounds.width + 1, button.intrinsicContentSize.width)
            }
            // 작은 화면에서도 기본 네 간격이 스크롤 없이 모두 보여야 한다.
            let scroll = try XCTUnwrap(chart.intervalButtons.first?.superview?.superview as? UIScrollView)
            XCTAssertGreaterThanOrEqual(scroll.frame.minX, provider.frame.maxX)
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

    func testDarkModeScreenColorsMatchSharedPalette() {
        // XIB와 코드가 참조하는 화면별 색상은 다크 모드에서 같은 역할의 색과 일치해야 한다.
        let groups: [(UIColor.MobitColors, [UIColor.MobitColors])] = [
            (.backgroundPrimary, [.tradeBackground, .investmentBackground, .chartBackground]),
            (.surfacePrimary, [.tradeSurface, .investmentSurface]),
            (.surfaceElevated, [.tradeControlSurface]),
            (.borderPrimary, [.tradeSeparator, .investmentSeparator, .chartGrid]),
            (.textPrimary, [.tradeTextPrimary, .investmentTextPrimary]),
            (.textSecondary, [.tradeTextSecondary, .investmentTextSecondary]),
            (.textTertiary, [.tradeTextTertiary, .investmentTextTertiary, .tabBarItem]),
            (.accentButton, [.accountAction])
        ]
        // 라이트 모드는 화면별로 다른 기존 색상을 허용한다.
        let traits = UITraitCollection(userInterfaceStyle: .dark)
        for (shared, colors) in groups {
            for color in colors {
                assertColor(.mobitColors(color), matches: .mobitColors(shared), traits: traits)
            }
        }
    }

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
                    matches: .mobitColors(.accentButton),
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
                        matches: .mobitColors(.accentButton),
                        traits: alert.traitCollection
                    )
                    assertColor(
                        alert.confirmButton.configuration?.baseForegroundColor ?? alert.confirmButton.titleColor(for: .normal),
                        matches: .white,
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
