//
//  TradeChartView.swift
//  Mobit
//
//  Created by 조성재 on 2/5/25.
//

import UIKit
import WebKit
import SnapKit
import RxSwift

final class TradeChartView: UIView {

  @IBOutlet weak var settingsContainerView: UIView!
  // 현재 이름을 누르면 같은 웹뷰에서 열 차트를 선택한다.
  @IBOutlet weak var providerButton: UIButton!
  // 선택한 차트의 저장 범위와 거래 표시 안내를 연다.
  @IBOutlet private weak var chartInfoButton: UIButton!
  // 사용자가 저장한 순서대로 네 개의 바로가기를 배치한다.
  @IBOutlet private weak var intervalStackView: UIStackView!
  // 아웃렛 컬렉션의 연결 순서 대신 실제 화면 순서를 따른다.
  var intervalButtons: [UIButton] {
    intervalStackView.arrangedSubviews.compactMap { $0 as? UIButton }
  }
  // 바로가기에 없는 간격이 선택되면 버튼에 현재 간격을 표시한다.
  @IBOutlet weak var intervalMoreButton: UIButton!
  // 차트 선택 버튼 아래에서 차트 높이를 바꾸지 않고 첫 이용 안내를 띄운다.
  @IBOutlet private weak var chartTipView: UIView!
  // 차트 전환 방법을 처음 한 번 안내한다.
  @IBOutlet private weak var chartTipLabel: UILabel!
  // 최초 안내만 닫고 현재 차트 설정은 유지한다.
  @IBOutlet private weak var chartTipCloseButton: UIButton!
  @IBOutlet weak var webView: WKWebView!

  // 상세 화면이 선택한 종목만 로컬 차트에 전달한다.
  var symbol: String?
  // 거래 상세 진입 시 선택된 거래소로 TradingView 심볼을 만든다.
  private var exchange: Exchange = .upbit
  // 아직 차트를 선택한 적이 없으면 현재 기본 차트를 연다.
  var selectedProvider: UserDataManager.TradingViewChartSettings.Provider {
    chartSettings.chartProvider ?? .funnest
  }
  // 이 거래 화면의 현물 원장 또는 선물 계좌만 구독한다.
  private var portfolio: TradeChartPortfolio?
  // 웹 문서가 교체되거나 가려지면 보유자산 전달을 중단한다.
  private var portfolioSubscriptions: DisposeBag?
  // 현재 웹 문서에서 허용한 주기와 거래소 요청을 관리한다.
  private var candleFeed: TradeChartFeed?
  // 웹뷰가 먼저 해제돼도 등록한 메시지 핸들러를 정리할 수 있도록 보관한다.
  private var messageController: WKUserContentController?
  // 화면 비활성화와 창 분리가 연이어 발생해도 웹 차트 중지는 한 번만 예약한다.
  private var isChartPausePending = false
  // 전체화면 동안 같은 차트를 다시 열거나 웹 문서를 교체하지 않는다.
  private weak var fullScreenController: TradeChartFullScreenViewController?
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
    portfolio: TradeChartPortfolio? = nil,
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
    selfView.portfolio = portfolio
    selfView.candleFeed = TradeChartFeed(
      exchange: exchange,
      symbol: symbol,
      futures: portfolio?.isFutures == true,
      fetchCandles: fetchCandles,
      openFullScreen: { [weak selfView] in selfView?.openFullScreen() }
    )
    selfView.configure()

    return selfView
  }

  deinit {
    // 전체화면 전환과 탭 이동 중에는 연결을 유지하고 차트가 해제될 때만 끊는다.
    guard let messageController else { return }
    Task { @MainActor in
      messageController.removeScriptMessageHandler(forName: TradeChartFeed.messageName, contentWorld: .page)
    }
  }

  func configure() {
    guard messageController == nil else { return }
    configureSettingsUI()
    guard let candleFeed else { return }
    // 등록과 해제는 동일한 웹뷰의 컨트롤러에서 처리한다.
    let controller = webView.configuration.userContentController
    messageController = controller
    controller.addScriptMessageHandler(
      candleFeed,
      contentWorld: .page,
      name: TradeChartFeed.messageName
    )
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
    providerButton.accessibilityIdentifier = "chart.provider"
    chartInfoButton.accessibilityLabel = FuturesText.text("chart_settings_info_title")
    updateProviderButton()
    chartTipView.layer.cornerRadius = 10
    chartTipLabel.text = FuturesText.text("chart_funnest_tip")
    chartTipCloseButton.accessibilityLabel = FuturesText.text("chart_tip_close")
    intervalMoreButton.accessibilityLabel = FuturesText.text("chart_interval_more")
    updateIntervalControls()
  }

  /// 차트 테마는 앱 테마(라이트/다크)를 그대로 따른다
  private func currentChartTheme() -> UserDataManager.TradingViewChartSettings.Theme {
    (fullScreenController?.traitCollection ?? traitCollection).userInterfaceStyle == .dark ? .dark : .light
  }

  private func updateProviderButton() {
    providerButton.setTitle(selectedProvider.title, for: .normal)
    providerButton.accessibilityLabel = FuturesText.text("chart_provider_title")
    providerButton.accessibilityValue = selectedProvider.title
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    guard previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true else { return }
    updateChartVisibility()
  }

  @IBAction private func didTapChartInfoButton() {
    dismissChartTip()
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

  private func openFullScreen() {
    guard isLocalChartActive, fullScreenController == nil,
          let owner = ownerViewController(), owner.presentedViewController == nil,
          let symbol, let container = webView.superview else { return }
    dismissChartTip()
    // XIB에서 정의한 기존 제약을 그대로 복원해 탭의 크기 변경을 반영한다.
    let constraints = container.constraints.filter { $0.firstItem === webView || $0.secondItem === webView }
    // 웹 문서와 차트 인스턴스는 새로 만들지 않는다.
    let controller = TradeChartFullScreenViewController(webView: webView)
    controller.title = "\(symbol) · \(chartSettings.interval.title)"
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: FuturesText.text("common_more"),
      style: .plain,
      target: self,
      action: #selector(showIntervals)
    )
    controller.navigationItem.leftBarButtonItem?.accessibilityLabel = FuturesText.text("chart_interval_more")
    controller.onAppearanceChange = { [weak self] in self?.updateChartVisibility() }
    controller.onClose = { [weak self, weak container] in
      guard let self, let container else { return }
      container.insertSubview(self.webView, at: 0)
      NSLayoutConstraint.activate(constraints)
      self.fullScreenController = nil
      self.updateChartVisibility()
    }
    fullScreenController = controller
    owner.present(controller, animated: true)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // 화면 전환 애니메이션 뒤에 창에서 분리돼도 이미 중지한 차트는 다시 호출하지 않는다.
    guard screenActive, !isHidden else { return }
    updateChartVisibility()
  }

  private func updateChartTip() {
    guard isChartVisible, selectedProvider == .tradingView else {
      dismissChartTip()
      return
    }
    guard !UserDefaults.standard.bool(forKey: UserDataManager.Keys.hasSeenFunnestChartTip) else { return }
    UserDefaults.standard.set(true, forKey: UserDataManager.Keys.hasSeenFunnestChartTip)
    chartTipView.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: chartTipLabel.text)
  }

  private func updateChartVisibility() {
    guard let candleFeed, let webView else { return }
    updateChartTip()
    // 화면 복귀 시에만 다른 종목에서 바뀐 지표를 확인한다.
    let resuming = !candleFeed.active && isChartVisible
    candleFeed.active = isChartVisible && selectedProvider != .tradingView
    if !candleFeed.active { portfolioSubscriptions = nil }
    guard !webView.isLoading else { return }
    if webView.url == nil || (resuming && selectedProvider == .klineChart && candleFeed.needsIndicatorReload) {
      guard isChartVisible else { return }
      loadChart()
    } else if isChartVisible {
      applyChartSettings()
    } else if !isChartPausePending {
      isChartPausePending = true
      // 바로 해제되거나 다시 표시된 차트에는 뒤늦게 중지 요청을 보내지 않는다.
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.isChartPausePending = false
        guard !self.isChartVisible, self.webView?.isLoading == false else { return }
        self.applyChartSettings()
      }
    }
  }

  private func loadChart() {
    portfolioSubscriptions = nil
    guard let url = Bundle.main.url(
      forResource: selectedProvider.documentName,
      withExtension: "html",
      subdirectory: "TradeChart"
    ) else {
      assertionFailure("Missing TradeChart resources")
      return
    }
    candleFeed?.localURL = selectedProvider == .tradingView ? nil : url.standardizedFileURL
    candleFeed?.klineInterval = selectedProvider == .klineChart ? chartSettings.interval : nil
    // 로컬 차트만 번들 루트의 SUIT 글꼴을 사용한다.
    webView.loadFileURL(url, allowingReadAccessTo: selectedProvider != .tradingView ? Bundle.main.bundleURL : url)
  }

  private func applyChartSettings() {
    guard let webView, let symbol, let candleFeed,
          webView.url?.deletingPathExtension().lastPathComponent == selectedProvider.documentName
    else { return }
    // 웹뷰는 직렬화된 인자로만 화면 상태를 받아 종목 이름을 코드로 해석하지 않는다.
    var settings: [String: Any] = [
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
    if selectedProvider != .tradingView {
      settings["refreshLabels"] = [
        "delayed": "chart_refresh_delayed", "retrying": "chart_refresh_retrying",
        "failed": "chart_refresh_failed", "last": "chart_refresh_last", "retry": "chart_refresh_retry"
      ].mapValues(FuturesText.text)
      if let portfolio {
        settings["futures"] = portfolio.isFutures
        settings["labels"] = TradeChartPortfolio.labels
      }
      settings["fullScreen"] = fullScreenController != nil
      settings["chartPreferences"] = candleFeed.chartPreferences
      if selectedProvider == .klineChart {
        settings["indicatorLabels"] = Self.indicatorLabels
      } else {
        #if DEBUG
        settings["logCandles"] = true
        #endif
        settings["visibility"] = candleFeed.visibility
        settings["sharedIndicators"] = candleFeed.funnestIndicators
        settings["exchange"] = exchange.rawValue.uppercased()
        settings["intervals"] = TradeChartInterval.allCases.map(\.rawValue)
      }
    }
    // 반환값이 없는 설정 함수도 WebKit에 명시적으로 Bool을 돌려준다.
    webView.callAsyncJavaScript(
      "window.updateChart(settings); return true;",
      arguments: ["settings": settings],
      in: nil,
      in: .page
    ) { [weak self] result in
      guard self?.webView != nil else { return }
      if case .failure(let error) = result { Log.error(error.localizedDescription) }
    }
    observePortfolio()
  }

  private func observePortfolio() {
    guard let portfolio, portfolioSubscriptions == nil, isLocalChartActive else { return }
    // 지표나 테마 변경으로 차트를 다시 설정해도 구독을 중복 생성하지 않는다.
    let subscriptions = DisposeBag()
    portfolioSubscriptions = subscriptions
    portfolio.executions?
      .distinctUntilChanged()
      .observe(on: MainScheduler.instance)
      .subscribe(onNext: { [weak self] trades in self?.sendPortfolio(trades, field: "trades") })
      .disposed(by: subscriptions)
    portfolio.position
      .distinctUntilChanged()
      .observe(on: MainScheduler.instance)
      .subscribe(onNext: { [weak self] position in self?.sendPortfolio(position, field: "position") })
      .disposed(by: subscriptions)
  }

  private func sendPortfolio<Value: Encodable>(_ value: Value, field: String) {
    guard isLocalChartActive else { return }
    do {
      // 체결 상세를 스크립트 문자열에 삽입하지 않고 WebKit 인자로 전달한다.
      let payload = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
      webView.callAsyncJavaScript(
        "window.updatePortfolio(field, JSON.parse(payload)); return true;",
        arguments: ["field": field, "payload": payload],
        in: nil,
        in: .page
      ) { [weak self] result in
        guard self?.webView != nil else { return }
        if case .failure = result { Log.error("Chart portfolio update failed") }
      }
    } catch {
      Log.error("Chart portfolio encoding failed")
    }
  }

  // 계좌 정보 전달과 전체화면 전환을 현재 보이는 로컬 문서에서만 허용한다.
  private var isLocalChartActive: Bool {
    guard isChartVisible, !webView.isLoading, let localURL = candleFeed?.localURL else { return false }
    return webView.url?.standardizedFileURL == localURL
  }

  // KLineChart의 상세 설정 문구는 처음 사용할 때만 읽는다.
  private static let indicatorLabels: [String: String] = {
    // 지표 설정에만 쓰는 문구는 공통 접두사로 조회한다.
    let keys = [
      "show", "enabled", "apply", "add", "reset", "period", "deviation", "fast", "slow", "signal",
      "start", "step", "maximum", "weight", "line", "color", "width", "style", "solid",
      "dashed", "required", "invalid", "failed", "main", "sub"
    ]
    // 공통 닫기 및 설정 문구를 지표 전용 번역과 함께 전달한다.
    var labels = Dictionary(uniqueKeysWithValues: keys.map { ($0, FuturesText.text("chart_indicator_" + $0)) })
    labels["close"] = FuturesText.text("settings_close")
    labels["settings"] = FuturesText.text("chart_settings")
    return labels
  }()

  @IBAction private func dismissChartTip() {
    guard !chartTipView.isHidden else { return }
    chartTipView.isHidden = true
  }

  @IBAction private func showProviders() {
    guard let owner = ownerViewController(), owner.presentedViewController == nil else { return }
    dismissChartTip()
    // 같은 항목을 다시 탭해도 차트와 진행 중인 작도를 유지한다.
    let sheet = TradeChartProviderViewController(selected: selectedProvider) { [weak self] provider in
      guard let self, provider != self.selectedProvider else { return }
      self.chartSettings.chartProvider = provider
      UserDataManager.tradingViewChartSettings = self.chartSettings
      self.updateProviderButton()
      self.candleFeed?.active = self.isChartVisible && provider != .tradingView
      self.loadChart()
      // 기존 차트 진입 이벤트와 같은 경로에서 실제 변경만 기록한다.
      let event = MobitAnalyticsScreenEventType.trade_chart
      MobitAnalyticsUtil.sendClickEvent(
        location: event.location,
        stepDepth01: event.stepDepth01,
        stepDepth02: event.stepDepth02,
        stepDepth03: "차트 선택",
        extraParameters: ["chart_provider": provider.rawValue]
      )
    }
    sheet.prepareSheet(for: owner.view.safeAreaLayoutGuide.layoutFrame.width)
    owner.present(sheet, animated: true)
    (window as? CustomWindow)?.registerLegacyPresentation(sheet)
  }

  private func updateIntervalControls() {
    // 선택 간격과 바로가기 순서는 독립적으로 유지한다.
    let intervals = chartSettings.quickIntervals
    for (button, interval) in zip(intervalButtons, intervals) {
      button.setTitle(interval.title, for: .normal)
      button.isSelected = interval == chartSettings.interval
    }
    // 바로가기에 없는 주기는 더보기 버튼에 밑줄로 표시한다.
    intervalMoreButton.isSelected = !intervals.contains(chartSettings.interval)
    // 현재 간격이 이미 보이면 펼침 아이콘만 남겨 바로가기 공간을 확보한다.
    intervalMoreButton.setTitle(intervalMoreButton.isSelected ? "\(chartSettings.interval.title) ▾" : nil, for: .normal)
    intervalMoreButton.setImage(intervalMoreButton.isSelected ? nil : UIImage(systemName: "chevron.down"), for: .normal)
    intervalMoreButton.accessibilityValue = chartSettings.interval.title
    if let symbol { fullScreenController?.title = "\(symbol) · \(chartSettings.interval.title)" }
  }

  @IBAction private func showIntervals() {
    guard let owner = fullScreenController ?? ownerViewController(), owner.presentedViewController == nil else { return }
    dismissChartTip()
    // 시트를 닫기 전까지 편집 중인 값은 현재 차트와 분리한다.
    let sheet = TradeChartIntervalViewController(
      interval: chartSettings.interval,
      preferredIntervals: chartSettings.quickIntervals
    ) { [weak self] interval, favorites in
      self?.chartSettings.preferredIntervals = favorites
      self?.selectInterval(interval)
    }
    sheet.prepareSheet(for: owner.view.safeAreaLayoutGuide.layoutFrame.width)
    owner.present(sheet, animated: true)
    (window as? CustomWindow)?.registerLegacyPresentation(sheet)
  }

  @IBAction private func intervalValueChanged(_ sender: UIButton) {
    guard let index = intervalButtons.firstIndex(of: sender) else { return }
    selectInterval(chartSettings.quickIntervals[index])
  }

  private func selectInterval(_ interval: TradeChartInterval) {
    dismissChartTip()
    // 바로가기만 편집하면 현재 확대 위치와 진행 중인 작도를 유지한다.
    let changesPeriod = chartSettings.interval != interval
    chartSettings.interval = interval
    chartSettings.theme = currentChartTheme()
    UserDataManager.tradingViewChartSettings = chartSettings
    updateIntervalControls()
    guard changesPeriod else { return }
    // Pro 0.1은 과거 조회 중 주기 변경을 무시해 새 문서로 이전 요청을 격리한다.
    if selectedProvider == .klineChart {
      loadChart()
    } else if !webView.isLoading {
      applyChartSettings()
    }
  }
}

/// 선택된 탭의 좌우 여백 안쪽에 밑줄을 표시한다.
final class TradeChartTabButton: UIButton {
  override func awakeFromNib() {
    super.awakeFromNib()
    setTitleColor(.mobitColors(.tradeTextSecondary), for: .normal)
    setTitleColor(.mobitColors(.accentPrimary), for: .selected)
  }

  override var isSelected: Bool {
    didSet { setNeedsDisplay() }
  }

  override func draw(_ rect: CGRect) {
    super.draw(rect)
    guard isSelected, let titleLabel else { return }
    // 짧은 탭은 양쪽 8pt를 남기고 강조하되 긴 제목의 밑줄은 줄이지 않는다.
    let underline = titleLabel.frame.union(bounds.insetBy(dx: 8, dy: 0))
    currentTitleColor.setFill()
    UIRectFill(CGRect(x: underline.minX, y: bounds.maxY - 2, width: underline.width, height: 2))
  }
}

extension TradeChartView: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else {
      decisionHandler(.cancel)
      return
    }
    if navigationAction.targetFrame?.isMainFrame != false, !url.isFileURL {
      // 출처 링크는 외부에서 열어 차트 문서와 브리지를 유지한다.
      if navigationAction.navigationType == .linkActivated, url.scheme == "https", let host = url.host,
         host == "charts.funnest.xyz" || host == "tradingview.com" || host.hasSuffix(".tradingview.com") {
        UIApplication.shared.open(url)
      }
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    // 웹뷰의 ‘다시 시도’로 문서가 교체될 때도 최신 원장을 다시 전송한다.
    portfolioSubscriptions = nil
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // 로딩 중 다른 탭으로 이동해도 새 문서는 비활성 상태로 초기화한다.
    guard window != nil else { return }
    applyChartSettings()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    loadChart()
  }
}

/// 상세 화면 위에서 기존 웹뷰만 확장해 진행 중인 작도와 확대 위치를 유지한다.
private final class TradeChartFullScreenViewController: UIViewController {
  // 웹 콘텐츠가 재시작되어도 닫기 버튼은 UIKit에서 제공한다.
  private let webView: WKWebView
  // 전체화면의 테마와 표시 상태를 원래 차트에 전달한다.
  var onAppearanceChange: (() -> Void)?
  // 외부에서 모달을 닫은 경우에도 원래 컨테이너로 복귀한다.
  var onClose: (() -> Void)?

  init(webView: WKWebView) {
    self.webView = webView
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
    modalTransitionStyle = .crossDissolve
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { return nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .mobitColors(.chartBackground)
    // 차트 도구 모음과 구분해 마켓과 주기를 항상 표시한다.
    let bar = UINavigationBar()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close,
      target: self,
      action: #selector(closeChart)
    )
    bar.items = [navigationItem]
    view.addSubview(bar)
    view.addSubview(webView)
    bar.snp.makeConstraints { make in
      make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
    }
    webView.snp.makeConstraints { make in
      make.top.equalTo(bar.snp.bottom)
      make.leading.trailing.bottom.equalTo(view.safeAreaLayoutGuide)
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    onAppearanceChange?()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
      onAppearanceChange?()
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || presentingViewController == nil else { return }
    webView.snp.removeConstraints()
    onClose?()
    onClose = nil
  }

  @objc private func closeChart() {
    guard !isBeingDismissed else { return }
    dismiss(animated: true)
  }
}

/// 웹뷰는 화면을 소유하지 않고 선택된 마켓의 캔들만 요청한다.
final class TradeChartFeed: NSObject, WKScriptMessageHandlerWithReply {
  // 차트의 캔들 요청을 등록하고 해제할 때 사용한다.
  static let messageName = "tradeChart"
  // TradingView는 nil이며, 선택한 번들 문서에만 계좌와 저장소 접근을 허용한다.
  var localURL: URL?
  // KLineChart에서만 문서를 교체하므로 이전 주기의 메시지를 걸러낸다.
  var klineInterval: TradeChartInterval?
  // KLineChart의 기존 저장 형식을 Funnest와 분리한다.
  private var klineLayout: KLineChartLayout
  // 다른 종목에서 지표 구성이 바뀌었을 때만 Pro의 지표 목록과 패널을 다시 만든다.
  var needsIndicatorReload: Bool { klineLayout.indicatorsChanged }
  // 차트마다 설정 형식이 달라 현재 문서에 해당하는 값만 전달한다.
  private var preferenceKey: String {
    klineInterval == nil ? "funnest.preferences.v1" : "klineChart.preferences.v1"
  }
  // 캔들 유형과 표시 설정은 종목에 관계없이 같은 차트에서 공유한다.
  var chartPreferences: String? { UserDefaults.standard.string(forKey: preferenceKey) }
  // Funnest의 기존 거래소·종목별 키에는 작도만 남긴다.
  private let layoutKey: String
  // Funnest 지표만 모든 거래소와 종목에서 공유한다.
  private static let funnestIndicatorKey = "funnest.indicators.v1"
  // 다른 종목에서 수정한 지표를 화면 복귀 시에도 반영한다.
  var funnestIndicators: String? {
    UserDefaults.standard.string(forKey: Self.funnestIndicatorKey)
  }
  #if DEBUG
  // 같은 종목의 다른 거래소 요청을 구분하며 계좌 정보는 기록하지 않는다.
  private let logMarket: String
  #endif
  // 설정은 현물과 선물로 나눠 저장하고 계좌 데이터는 저장하지 않는다.
  private let visibilityKey: String
  // 문서 로드 시 마지막 선택을 복원한다.
  var visibility: [String: Bool] {
    UserDefaults.standard.dictionary(forKey: visibilityKey) as? [String: Bool] ?? [:]
  }
  // 화면을 소유하지 않고 기존 웹뷰의 전체화면 전환을 요청한다.
  private let openFullScreen: () -> Void
  typealias FetchCandles = (TradeChartInterval, Date?, Int) async throws -> [TradeChartCandle]
  // 화면이 가려지면 새 조회 요청을 막는다.
  var active = false
  // 화면을 연 거래소와 종목에 고정된 조회 함수다.
  private let fetchCandles: FetchCandles

  init(
    exchange: Exchange,
    symbol: String,
    futures: Bool,
    fetchCandles: @escaping FetchCandles,
    openFullScreen: @escaping () -> Void
  ) {
    klineLayout = KLineChartLayout(exchange: exchange, symbol: symbol, futures: futures)
    visibilityKey = futures ? "funnest.visibility.futures.v1" : "funnest.visibility.spot.v1"
    layoutKey = "funnest.layout.v1.\(exchange.rawValue).\(symbol)"
    #if DEBUG
    logMarket = "\(exchange.rawValue) \(symbol)"
    #endif
    self.openFullScreen = openFullScreen
    self.fetchCandles = fetchCandles
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    guard message.frameInfo.isMainFrame,
          let url = message.frameInfo.request.url, url.isFileURL, url.standardizedFileURL == localURL,
          let body = message.body as? [String: Any] else {
      replyHandler(nil, "invalid document")
      return
    }
    if let klineInterval, body["interval"] as? String != klineInterval.rawValue {
      replyHandler(nil, "inactive interval")
      return
    }
    if body["action"] as? String == "savePreferences" {
      guard let preferences = body["preferences"] as? String, preferences.utf8.count <= 1_000_000 else {
        replyHandler(nil, "invalid preferences")
        return
      }
      UserDefaults.standard.set(preferences, forKey: preferenceKey)
      replyHandler(nil, nil)
      return
    }
    if klineInterval != nil, let action = body["action"] as? String, action != "candles", action != "fullScreen" {
      klineLayout.handle(body, replyHandler: replyHandler)
      return
    }
    switch body["action"] as? String {
    case "fullScreen":
      openFullScreen()
      replyHandler(nil, nil)
      return
    case "load":
      replyHandler(UserDefaults.standard.string(forKey: layoutKey), nil)
      return
    case "visibility":
      guard let flags = body["visibility"] as? [String: Bool],
            flags.keys.allSatisfy({ ["buy", "sell", "average", "entry", "liquidation", "pnl", "rate", "quantity"].contains($0) }) else {
        replyHandler(nil, "invalid visibility")
        return
      }
      UserDefaults.standard.set(flags, forKey: visibilityKey)
      replyHandler(nil, nil)
      return
    case "save", "saveIndicators":
      // 작도만 바뀐 화면이 다른 종목에서 저장한 지표를 덮어쓰지 않게 분리한다.
      let savesIndicators = body["action"] as? String == "saveIndicators"
      guard let layout = body["layout"] as? String, layout.utf8.count <= 1_000_000 else {
        replyHandler(nil, "invalid layout")
        return
      }
      UserDefaults.standard.set(layout, forKey: savesIndicators ? Self.funnestIndicatorKey : layoutKey)
      replyHandler(nil, nil)
      return
    #if DEBUG
    case "candlesApplied":
      if let raw = body["interval"] as? String, let interval = TradeChartInterval(rawValue: raw),
         let total = body["total"] as? Int {
        Log.debug("\(logMarket) \(interval.title) applied total=\(total)", tag: "Funnest")
      }
      replyHandler(nil, nil)
      return
    #endif
    case "candles":
      break
    default:
      replyHandler(nil, "invalid action")
      return
    }
    guard active, let raw = body["interval"] as? String, let interval = TradeChartInterval(rawValue: raw),
          let count = body["count"] as? Int, (1...200).contains(count)
    else {
      replyHandler(nil, "inactive")
      return
    }
    // 첫 페이지는 최신 봉부터, 이전 페이지는 가장 오래된 봉 직전부터 요청한다.
    let before = (body["before"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
    Task { @MainActor in
      #if DEBUG
      // 조회 시간은 브리지 진입부터 거래소 응답 디코딩까지 측정한다.
      let start = ProcessInfo.processInfo.systemUptime
      func logPage(_ event: String) {
        guard let phase = body["phase"] as? String, phase == "initial" || phase == "prefetch" else { return }
        Log.debug("\(logMarket) \(interval.title) \(phase) \(event)", tag: "Funnest")
      }
      logPage("request count=\(count) before=\(before?.ISO8601Format() ?? "latest")")
      #endif
      do {
        // JSON 배열은 WebKit 메시지 응답으로 한 번에 전달한다.
        let candles = try await fetchCandles(interval, before, count)
        #if DEBUG
        logPage("response received=\(candles.count) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
        #endif
        replyHandler(String(decoding: try JSONEncoder().encode(candles), as: UTF8.self), nil)
      } catch {
        #if DEBUG
        logPage("failed elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
        #endif
        replyHandler(nil, "unavailable")
      }
    }
  }
}

private struct KLineChartLayout {
  // 거래 정보의 표시 여부만 현물과 선물로 나눠 저장한다.
  private let visibilityKey: String
  // 차트의 시간·가격 좌표가 다른 거래소나 종목에 섞이지 않게 한다.
  private let drawingKey: String
  // 공통 작도 목록이 없는 경우에만 이전 봉 간격별 저장값을 읽는다.
  private let legacyDrawingKey: String
  // 지표 선택과 기간, 선 스타일은 모든 종목에서 공유한다.
  private let indicatorKey = "klineChart.indicators.v1"
  // 현재 웹뷰에 반영된 지표와 다른 화면에서 마지막으로 저장한 지표를 비교한다.
  private var loadedIndicators: String?
  // 현재 웹뷰의 지표를 재구성해야 하는지 판별한다.
  var indicatorsChanged: Bool { loadedIndicators != UserDefaults.standard.string(forKey: indicatorKey) }

  init(exchange: Exchange, symbol: String, futures: Bool) {
    visibilityKey = futures ? "klineChart.visibility.futures.v1" : "klineChart.visibility.spot.v1"
    drawingKey = "klineChart.drawings.v2.\(exchange.rawValue).\(symbol)"
    legacyDrawingKey = "klineChart.drawings.v1.\(exchange.rawValue).\(symbol)"
  }

  mutating func handle(
    _ body: [String: Any],
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    switch body["action"] as? String {
    case "load":
      // 최초 설치와 사용자가 모두 삭제한 빈 배열을 구분한다.
      var layout: [String: Any] = [:]
      layout["visibility"] = UserDefaults.standard.dictionary(forKey: visibilityKey)
      loadedIndicators = UserDefaults.standard.string(forKey: indicatorKey)
      layout["indicators"] = loadedIndicators
      if let drawings = UserDefaults.standard.dictionary(forKey: drawingKey) {
        layout["drawings"] = drawings
      } else {
        // 원본은 그대로 두고 웹 차트에서 원래 간격을 기준으로 좌표를 변환한다.
        var legacy: [String: String] = [:]
        for interval in TradeChartInterval.allCases {
          legacy[interval.rawValue] = UserDefaults.standard.string(forKey: "\(legacyDrawingKey).\(interval.rawValue)")
        }
        layout["legacyDrawings"] = legacy
      }
      replyHandler(layout, nil)
    case "migrateDrawings":
      // 두 차트가 동시에 열려도 먼저 저장한 편집이나 전체 삭제를 덮어쓰지 않는다.
      if let current = UserDefaults.standard.dictionary(forKey: drawingKey) {
        replyHandler(current, nil)
      } else if let drawings = body["drawings"] as? [String: String] {
        UserDefaults.standard.set(drawings, forKey: drawingKey)
        replyHandler(drawings, nil)
      } else {
        replyHandler(nil, "invalid drawings")
      }
    case "save":
      if let visibility = body["visibility"] as? [String: Bool] {
        UserDefaults.standard.set(visibility, forKey: visibilityKey)
      }
      if let indicators = body["indicators"] as? String {
        // 복구된 목록을 처음 수정할 때만 손상된 원본을 별도 보존한다.
        if body["backupIndicators"] as? Bool == true, let loadedIndicators {
          UserDefaults.standard.set(loadedIndicators, forKey: indicatorKey + ".backup")
        }
        loadedIndicators = indicators
        UserDefaults.standard.set(indicators, forKey: indicatorKey)
      }
      if let changes = body["drawings"] as? [String: String] {
        // 다른 차트나 숨겨진 보조 지표의 작도를 보존하고 명시적으로 지운 ID만 삭제한다.
        var drawings = UserDefaults.standard.dictionary(forKey: drawingKey) ?? [:]
        for (id, drawing) in changes {
          drawings[id] = drawing.isEmpty ? nil : drawing
        }
        UserDefaults.standard.set(drawings, forKey: drawingKey)
      }
      replyHandler(nil, nil)
    default:
      replyHandler(nil, "invalid action")
    }
  }
}
