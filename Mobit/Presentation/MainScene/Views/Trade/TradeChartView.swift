//
//  TradeChartView.swift
//  Mobit
//
//  Created by 조성재 on 2/5/25.
//

import UIKit
import WebKit
import SnapKit

final class TradeChartView: UIView {
  
  @IBOutlet weak var settingsContainerView: UIView!
  @IBOutlet weak var chartSettingsTitleLabel: UILabel!
  @IBOutlet weak var intervalSegmentedControl: UISegmentedControl!
  // 거래 상세에서 차트 제공자를 전환한다.
  @IBOutlet weak var providerSegmentedControl: UISegmentedControl!
  @IBOutlet weak var webView: WKWebView!
    
  // 상세 화면이 선택한 종목만 로컬 차트에 전달한다.
  var symbol: String?
  // 거래 상세 진입 시 선택된 거래소로 TradingView 심볼을 만든다.
  private var exchange: Exchange = .upbit
  // 아직 차트를 선택한 적이 없으면 현재 기본 차트를 연다.
  private var selectedProvider: UserDataManager.TradingViewChartSettings.Provider {
    chartSettings.provider ?? .klineChart
  }
  // 현재 웹 문서에서 허용한 주기와 거래소 요청을 관리한다.
  private var candleFeed: TradeChartFeed?
  // 저장 키와 기존 사용자의 봉 주기 설정을 이어받는다.
  private var chartSettings = UserDataManager.tradingViewChartSettings
  // 다른 화면에 가려지거나 앱이 비활성일 때 갱신을 멈춘다.
  var screenActive = false {
    didSet { updateChartVisibility() }
  }

  // 차트 탭이 보일 때만 웹 문서와 캔들 조회를 활성화한다.
  private var isChartVisible: Bool {
    screenActive && !isHidden && window != nil && symbol != nil
  }

  override var isHidden: Bool {
    didSet { updateChartVisibility() }
  }

  static func instanceFromNib(
    symbol: String,
    exchange: Exchange,
    fetchCandles: @escaping TradeChartFeed.FetchCandles
  ) -> TradeChartView {
    let selfView = UINib(
      nibName: String(describing: self),
      bundle: nil
    ).instantiate(
      withOwner: self, options: nil
    ).first as? TradeChartView
    
    guard let selfView = selfView else {
      return TradeChartView()
    }
    
    selfView.symbol = symbol
    selfView.exchange = exchange
    selfView.candleFeed = TradeChartFeed(fetchCandles: fetchCandles)
    selfView.configure()
    
    return selfView
  }
  
  func configure() {
    configureSettingsUI()
    guard let candleFeed else { return }
    webView.configuration.userContentController.addScriptMessageHandler(
      candleFeed,
      contentWorld: .page,
      name: "candles"
    )
    if let symbol {
      webView.configuration.userContentController.addScriptMessageHandler(
        TradeChartLayoutStore(exchange: exchange, symbol: symbol),
        contentWorld: .page,
        name: "chartLayout"
      )
    }
    webView.configuration.preferences.isElementFullscreenEnabled = true
    webView.navigationDelegate = self
    webView.scrollView.isScrollEnabled = false
    // WebKit의 페이지 확대만 끄고 캔버스의 멀티터치는 전달한다.
    webView.scrollView.pinchGestureRecognizer?.isEnabled = false
    webView.scrollView.bouncesZoom = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.isOpaque = false
  }

  private func configureSettingsUI() {
	self.backgroundColor = .mobitColors(.tradeBackground)
	self.webView.backgroundColor = .mobitColors(.chartBackground)
	self.webView.scrollView.backgroundColor = .mobitColors(.chartBackground)
	self.settingsContainerView.backgroundColor = .mobitColors(.tradeSurface)
	self.settingsContainerView.layer.cornerRadius = 0
	self.settingsContainerView.layer.borderWidth = 0.5
	self.updateResolvedColors()
	self.chartSettingsTitleLabel.textColor = .mobitColors(.tradeTextPrimary)
	self.configureSegmentedControl(self.intervalSegmentedControl)
    configureSegmentedControl(providerSegmentedControl)
    providerSegmentedControl.accessibilityLabel = FuturesText.text("chart_provider")
    providerSegmentedControl.selectedSegmentIndex = selectedProvider == .klineChart ? 0 : 1
	self.configureChartInfoButton()
	self.intervalSegmentedControl.selectedSegmentIndex = TradeChartInterval.allCases.firstIndex(of: chartSettings.interval) ?? 1
  }

  /// 차트 테마는 앱 테마(라이트/다크)를 그대로 따른다
  private func currentChartTheme() -> UserDataManager.TradingViewChartSettings.Theme {
	self.traitCollection.userInterfaceStyle == .dark ? .dark : .light
  }

  private func configureSegmentedControl(_ segmentedControl: UISegmentedControl) {
	segmentedControl.backgroundColor = .mobitColors(.tradeControlSurface)
	segmentedControl.selectedSegmentTintColor = .mobitColors(.segmentSelected)
	segmentedControl.setTitleTextAttributes(
	  [.foregroundColor: UIColor.mobitColors(.tradeTextSecondary)],
	  for: .normal
	)
	segmentedControl.setTitleTextAttributes(
	  [.foregroundColor: UIColor.mobitColors(.tradeTextPrimary)],
	  for: .selected
	)
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
	super.traitCollectionDidChange(previousTraitCollection)
	guard previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true else { return }
	updateResolvedColors()
	configureSegmentedControl(intervalSegmentedControl)
    configureSegmentedControl(providerSegmentedControl)
	// 앱 테마가 바뀌면 차트도 같은 테마로 다시 그린다
	updateChartVisibility()
  }

  private func updateResolvedColors() {
	self.backgroundColor = .mobitColors(.tradeBackground)
	self.settingsContainerView.backgroundColor = .mobitColors(.tradeSurface)
	self.chartSettingsTitleLabel.textColor = .mobitColors(.tradeTextPrimary)
	self.chartInfoButton.tintColor = .mobitColors(.tradeTextTertiary)
	self.settingsContainerView.layer.borderColor = UIColor.mobitColors(.tradeSeparator).resolvedColor(with: traitCollection).cgColor
  }

  private lazy var chartInfoButton: UIButton = {
	let button = UIButton(type: .system)
	let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
	button.setImage(UIImage(systemName: "info.circle", withConfiguration: config), for: .normal)
	button.tintColor = .mobitColors(.tradeTextTertiary)
	button.accessibilityLabel = FuturesText.text("chart_settings_info_title")
	button.addTarget(self, action: #selector(didTapChartInfoButton), for: .touchUpInside)
	return button
  }()

  private func configureChartInfoButton() {
	self.settingsContainerView.addSubview(self.chartInfoButton)
	self.chartInfoButton.snp.makeConstraints { make in
	  make.leading.equalTo(self.chartSettingsTitleLabel.snp.trailing).offset(4)
	  make.centerY.equalTo(self.chartSettingsTitleLabel)
	  make.width.height.equalTo(20)
	}
  }

  @objc private func didTapChartInfoButton() {
    self.ownerViewController()?.show(
      alertType: .onlyConfirm,
      title: FuturesText.text("chart_settings_info_title"),
      content: FuturesText.text("chart_settings_info_message"),
      callBack: nil
	)
  }

  // UIView에서 알럿을 present하기 위해 responder chain으로 소유 뷰컨트롤러를 찾는다.
  private func ownerViewController() -> UIViewController? {
	var responder: UIResponder? = self
	while let current = responder {
	  if let viewController = current as? UIViewController { return viewController }
	  responder = current.next
	}
	return nil
  }
  
  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateChartVisibility()
  }

  private func updateChartVisibility() {
    guard let candleFeed, let webView else { return }
    candleFeed.active = isChartVisible && selectedProvider == .klineChart
    if isChartVisible && webView.url == nil && !webView.isLoading {
      loadChart()
    } else if webView.url != nil && !webView.isLoading {
      applyChartSettings()
    }
  }

  private func loadChart() {
    guard let url = Bundle.main.url(
      forResource: selectedProvider.documentName,
      withExtension: "html",
      subdirectory: "TradeChart"
    ) else {
      assertionFailure("Missing TradeChart resources")
      return
    }
    // 차트 폴더 옆에 패키징된 기존 SUIT 글꼴도 읽을 수 있도록 한다.
    webView.loadFileURL(url, allowingReadAccessTo: selectedProvider == .klineChart ? Bundle.main.bundleURL : url)
  }

  private func applyChartSettings() {
    guard let symbol, candleFeed != nil,
          webView.url?.deletingPathExtension().lastPathComponent == selectedProvider.documentName
    else { return }
    // 웹뷰는 직렬화된 인자로만 화면 상태를 받아 종목 이름을 코드로 해석하지 않는다.
    let settings: [String: Any] = [
      "symbol": selectedProvider == .tradingView
        ? MarketFormat.tradingViewSymbol(fromDisplayMarket: symbol, exchange: exchange)
        : symbol,
      "interval": chartSettings.interval.rawValue,
      "theme": currentChartTheme().rawValue,
      "rise": MarketColorPalette.riseColorHex,
      "fall": MarketColorPalette.fallColorHex,
      "locale": Locale.preferredLanguages.first?.hasPrefix("ko") == true ? "ko-KR" : "en-US",
      "active": isChartVisible,
      "error": FuturesText.text("market_data_error"),
      "empty": FuturesText.text("chart_empty"),
      "retry": FuturesText.text("data_retry")
    ]
    webView.callAsyncJavaScript(
      "window.updateChart(settings)",
      arguments: ["settings": settings],
      in: nil,
      in: .page
    ) { result in
      if case .failure(let error) = result { Log.error(error.localizedDescription) }
    }
  }

  @IBAction func providerValueChanged(_ sender: UISegmentedControl) {
    // 한 웹뷰에서 문서를 교체해 이전 차트의 타이머와 구독도 함께 종료한다.
    let provider: UserDataManager.TradingViewChartSettings.Provider = sender.selectedSegmentIndex == 0 ? .klineChart : .tradingView
    guard provider != selectedProvider else { return }
    chartSettings.provider = provider
    UserDataManager.tradingViewChartSettings = chartSettings
    candleFeed?.active = provider == .klineChart && isChartVisible
    loadChart()
  }

  @IBAction func intervalValueChanged(_ sender: UISegmentedControl) {
    guard TradeChartInterval.allCases.indices.contains(sender.selectedSegmentIndex) else { return }
    chartSettings.interval = TradeChartInterval.allCases[sender.selectedSegmentIndex]
    chartSettings.theme = currentChartTheme()
    UserDataManager.tradingViewChartSettings = chartSettings
    candleFeed?.interval = chartSettings.interval
    // Pro 0.1은 히스토리 요청 중 주기 전환을 무시하므로 새 문서로 이전 요청을 격리한다.
    loadChart()
  }
}

extension TradeChartView: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if selectedProvider == .tradingView, navigationAction.navigationType == .linkActivated,
       let url = navigationAction.request.url, url.scheme == "https",
       let host = url.host, host == "tradingview.com" || host.hasSuffix(".tradingview.com"),
       navigationAction.targetFrame?.isMainFrame != false {
      UIApplication.shared.open(url)
      decisionHandler(.cancel)
    } else {
      decisionHandler(.allow)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    applyChartSettings()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    loadChart()
  }
}

/// 웹뷰는 화면을 소유하지 않고 선택된 마켓의 캔들만 요청한다.
final class TradeChartFeed: NSObject, WKScriptMessageHandlerWithReply {
  typealias FetchCandles = (TradeChartInterval, Date?, Int) async throws -> [TradeChartCandle]
  // 화면이 가려지면 새 조회 요청을 막는다.
  var active = false
  // 이전 문서에서 늦게 도착한 요청을 구분한다.
  var interval = UserDataManager.tradingViewChartSettings.interval
  // 화면을 연 거래소와 종목에 고정된 조회 함수다.
  private let fetchCandles: FetchCandles

  init(fetchCandles: @escaping FetchCandles) {
    self.fetchCandles = fetchCandles
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    guard active, message.frameInfo.isMainFrame,
          message.frameInfo.request.url?.lastPathComponent == "index.html",
          let body = message.body as? [String: Any],
          body["interval"] as? String == interval.rawValue,
          let count = body["count"] as? Int, (1...200).contains(count)
    else {
      replyHandler(nil, "inactive")
      return
    }
    // 첫 페이지는 최신 봉부터, 이전 페이지는 가장 오래된 봉 직전부터 요청한다.
    let before = (body["before"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
    Task { @MainActor [interval] in
      do {
        // JSON 배열은 WebKit 메시지 응답으로 한 번에 전달한다.
        let candles = try await fetchCandles(interval, before, count)
        replyHandler(String(decoding: try JSONEncoder().encode(candles), as: UTF8.self), nil)
      } catch {
        replyHandler(nil, "unavailable")
      }
    }
  }
}

/// 차트 문서가 바뀌어도 지표 설정과 종목별 작도를 기기에 보관한다.
private final class TradeChartLayoutStore: NSObject, WKScriptMessageHandlerWithReply {
  // 차트의 시간·가격 좌표가 다른 거래소나 종목에 섞이지 않게 한다.
  private let drawingKey: String
  // 지표 선택과 계산 주기는 모든 KLineChart에서 공유한다.
  private let indicatorKey = "klineChart.indicators.v1"

  init(exchange: Exchange, symbol: String) {
    drawingKey = "klineChart.drawings.v1.\(exchange.rawValue).\(symbol)"
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    guard message.frameInfo.isMainFrame,
          let url = message.frameInfo.request.url, url.isFileURL,
          url.standardizedFileURL == Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "TradeChart")?.standardizedFileURL,
          let body = message.body as? [String: Any],
          let rawInterval = body["interval"] as? String, TradeChartInterval(rawValue: rawInterval) != nil
    else {
      replyHandler(nil, "invalid chart")
      return
    }
    // 봉이 없는 미래 영역의 좌표도 원래 그렸던 간격에서 복원한다.
    let intervalDrawingKey = "\(drawingKey).\(rawInterval)"
    switch body["action"] as? String {
    case "load":
      // 최초 설치와 사용자가 모두 삭제한 빈 배열을 구분한다.
      var layout: [String: String] = [:]
      layout["indicators"] = UserDefaults.standard.string(forKey: indicatorKey)
      layout["drawings"] = UserDefaults.standard.string(forKey: intervalDrawingKey)
      replyHandler(layout, nil)
    case "save":
      if let indicators = body["indicators"] as? String {
        UserDefaults.standard.set(indicators, forKey: indicatorKey)
      }
      if let drawings = body["drawings"] as? String {
        UserDefaults.standard.set(drawings, forKey: intervalDrawingKey)
      }
      replyHandler(nil, nil)
    default:
      replyHandler(nil, "invalid action")
    }
  }
}
