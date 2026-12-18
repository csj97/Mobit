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
  @IBOutlet weak var chartSettingsTitleLabel: UILabel!
  // 봉 간격 항목을 앱 언어에 맞춰 표시한다.
  @IBOutlet private weak var intervalTitleLabel: UILabel!
  @IBOutlet weak var intervalSegmentedControl: UISegmentedControl!
  // 바로가기에 없는 간격이 선택되면 버튼에 현재 간격을 표시한다.
  @IBOutlet weak var intervalMoreButton: UIButton!
  // 거래 상세에서 차트 제공자를 전환한다.
  @IBOutlet weak var providerSegmentedControl: UISegmentedControl!
  // 차트 높이를 바꾸지 않고 봉 간격 행 위에 첫 이용 안내를 띄운다.
  @IBOutlet private weak var chartTipView: UIView!
  // 현물과 선물에 맞는 거래 표시 기능을 소개한다.
  @IBOutlet private weak var chartTipLabel: UILabel!
  // 안내 아래의 봉 간격 선택을 다시 사용할 수 있게 한다.
  @IBOutlet private weak var chartTipCloseButton: UIButton!
  @IBOutlet weak var webView: WKWebView!
    
  // 상세 화면이 선택한 종목만 로컬 차트에 전달한다.
  var symbol: String?
  // 거래 상세 진입 시 선택된 거래소로 TradingView 심볼을 만든다.
  private var exchange: Exchange = .upbit
  // 아직 차트를 선택한 적이 없으면 현재 기본 차트를 연다.
  private var selectedProvider: UserDataManager.TradingViewChartSettings.Provider {
    chartSettings.provider ?? .tradingView
  }
  // 현재 웹 문서에서 허용한 주기와 거래소 요청을 관리한다.
  private var candleFeed: TradeChartFeed?
  // 웹뷰가 먼저 해제돼도 등록한 메시지 핸들러를 정리할 수 있도록 보관한다.
  private var messageController: WKUserContentController?
  // 로컬 차트가 보일 때만 선택 마켓의 체결 및 평가 데이터를 구독한다.
  private var portfolio: TradeChartPortfolio?
  // 문서 교체와 화면 이탈 시 시세 전달을 중단한다.
  private var portfolioSubscriptions: DisposeBag?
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
    selfView.candleFeed = TradeChartFeed(fetchCandles: fetchCandles)
    selfView.configure()
    
    return selfView
  }
  
  deinit {
    // 전체화면 전환과 탭 이동 중에는 연결을 유지하고 차트가 해제될 때만 끊는다.
    guard let messageController else { return }
    Task { @MainActor in
      messageController.removeScriptMessageHandler(forName: TradeChartFeed.messageName, contentWorld: .page)
      messageController.removeScriptMessageHandler(forName: TradeChartLayoutStore.messageName, contentWorld: .page)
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
    if let symbol {
      controller.addScriptMessageHandler(
        TradeChartLayoutStore(
          exchange: exchange,
          symbol: symbol,
          futures: portfolio?.isFutures == true,
          openFullScreen: { [weak self] in self?.openFullScreen() }
        ),
        contentWorld: .page,
        name: TradeChartLayoutStore.messageName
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
    chartSettingsTitleLabel.text = FuturesText.text("chart_settings")
    intervalTitleLabel.text = FuturesText.text("chart_interval")
    providerSegmentedControl.setTitle(FuturesText.text("chart_mobit"), forSegmentAt: 1)
    providerSegmentedControl.accessibilityLabel = FuturesText.text("chart_provider")
    providerSegmentedControl.selectedSegmentIndex = selectedProvider == .tradingView ? 0 : 1
    chartTipView.layer.cornerRadius = 10
    chartTipLabel.text = FuturesText.text(portfolio?.isFutures == true ? "chart_tip_futures" : "chart_tip_spot")
    chartTipCloseButton.accessibilityLabel = FuturesText.text("chart_tip_close")
	self.configureChartInfoButton()
    intervalMoreButton.accessibilityLabel = FuturesText.text("chart_interval_more")
    updateIntervalControls()
  }

  /// 차트 테마는 앱 테마(라이트/다크)를 그대로 따른다
  private func currentChartTheme() -> UserDataManager.TradingViewChartSettings.Theme {
    (fullScreenController?.traitCollection ?? traitCollection).userInterfaceStyle == .dark ? .dark : .light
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
    guard isChartVisible else {
      dismissChartTip()
      return
    }
    guard !UserDefaults.standard.bool(forKey: UserDataManager.Keys.hasSeenMobitChartTip) else { return }
    UserDefaults.standard.set(true, forKey: UserDataManager.Keys.hasSeenMobitChartTip)
    chartTipView.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: chartTipLabel.text)
  }

  private func updateChartVisibility() {
    guard let candleFeed, let webView else { return }
    updateChartTip()
    candleFeed.active = isChartVisible && selectedProvider == .klineChart
    if !candleFeed.active { portfolioSubscriptions = nil }
    guard !webView.isLoading else { return }
    if webView.url == nil {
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
    // 차트 폴더 옆에 패키징된 기존 SUIT 글꼴도 읽을 수 있도록 한다.
    webView.loadFileURL(url, allowingReadAccessTo: selectedProvider == .klineChart ? Bundle.main.bundleURL : url)
  }

  private func applyChartSettings() {
    guard let webView, let symbol, candleFeed != nil,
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
    if selectedProvider == .klineChart, let portfolio {
      settings["futures"] = portfolio.isFutures
      settings["labels"] = TradeChartPortfolio.labels
    }
    if selectedProvider == .klineChart {
      settings["fullScreen"] = fullScreenController != nil
      settings["indicatorLabels"] = Self.indicatorLabels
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

  // TradingView 등 외부 스크립트가 실행되는 문서에는 자산 정보를 보내지 않는다.
  private var isLocalChartActive: Bool {
    isChartVisible && selectedProvider == .klineChart && !webView.isLoading && webView.url?.isFileURL == true &&
      webView.url?.standardizedFileURL == TradeChartLayoutStore.localURL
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

  // 웹 편집 화면에서도 앱의 언어 설정을 사용한다.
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

  @IBAction func providerValueChanged(_ sender: UISegmentedControl) {
    dismissChartTip()
    // 한 웹뷰에서 문서를 교체해 이전 차트의 타이머와 구독도 함께 종료한다.
    let provider: UserDataManager.TradingViewChartSettings.Provider = sender.selectedSegmentIndex == 0 ? .tradingView : .klineChart
    guard provider != selectedProvider else { return }
    chartSettings.provider = provider
    UserDataManager.tradingViewChartSettings = chartSettings
    candleFeed?.active = provider == .klineChart && isChartVisible
    loadChart()
  }

  private func updateIntervalControls() {
    // 선택 간격과 바로가기 순서는 독립적으로 유지한다.
    let intervals = chartSettings.quickIntervals
    for (index, interval) in intervals.enumerated() {
      intervalSegmentedControl.setTitle(interval.title, forSegmentAt: index)
    }
    // 목록에서만 선택한 간격도 차트 위에서 확인할 수 있어야 한다.
    let index = intervals.firstIndex(of: chartSettings.interval)
    intervalSegmentedControl.selectedSegmentIndex = index ?? UISegmentedControl.noSegment
    // 바로가기에 있으면 기본 더보기 문구를 복원한다.
    let title = index == nil ? chartSettings.interval.title : FuturesText.text("common_more")
    intervalMoreButton.setTitle("\(title) ▾", for: .normal)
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

  @IBAction func intervalValueChanged(_ sender: UISegmentedControl) {
    guard chartSettings.quickIntervals.indices.contains(sender.selectedSegmentIndex) else { return }
    selectInterval(chartSettings.quickIntervals[sender.selectedSegmentIndex])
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
    candleFeed?.interval = interval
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
    // 로딩 중 다른 탭으로 이동해도 새 문서는 비활성 상태로 초기화한다.
    guard window != nil else { return }
    applyChartSettings()
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    portfolioSubscriptions = nil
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
  static let messageName = "candles"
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
  // 저장 설정과 전체화면 요청을 처리하는 웹 메시지 이름이다.
  static let messageName = "chartLayout"
  // 검증된 로컬 차트의 전체화면 요청만 소유 화면으로 전달한다.
  private let openFullScreen: () -> Void
  // 차트 메시지와 자산 전달이 동일한 번들 파일만 신뢰하도록 한다.
  static let localURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "TradeChart")?.standardizedFileURL
  // 거래 정보의 표시 여부만 현물과 선물로 나눠 저장한다.
  private let visibilityKey: String
  // 차트의 시간·가격 좌표가 다른 거래소나 종목에 섞이지 않게 한다.
  private let drawingKey: String
  // 공통 작도 목록이 없는 경우에만 이전 봉 간격별 저장값을 읽는다.
  private let legacyDrawingKey: String
  // 지표 선택과 기간, 선 스타일은 모든 종목에서 공유한다.
  private let indicatorKey = "klineChart.indicators.v1"

  init(
    exchange: Exchange,
    symbol: String,
    futures: Bool,
    openFullScreen: @escaping () -> Void
  ) {
    self.openFullScreen = openFullScreen
    visibilityKey = futures ? "klineChart.visibility.futures.v1" : "klineChart.visibility.spot.v1"
    drawingKey = "klineChart.drawings.v2.\(exchange.rawValue).\(symbol)"
    legacyDrawingKey = "klineChart.drawings.v1.\(exchange.rawValue).\(symbol)"
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping (Any?, String?) -> Void
  ) {
    guard message.frameInfo.isMainFrame,
          let url = message.frameInfo.request.url, url.isFileURL,
          url.standardizedFileURL == Self.localURL,
          let body = message.body as? [String: Any],
          let rawInterval = body["interval"] as? String, TradeChartInterval(rawValue: rawInterval) != nil
    else {
      replyHandler(nil, "invalid chart")
      return
    }
    switch body["action"] as? String {
    case "fullScreen":
      openFullScreen()
      replyHandler(nil, nil)
    case "load":
      // 최초 설치와 사용자가 모두 삭제한 빈 배열을 구분한다.
      var layout: [String: Any] = [:]
      layout["visibility"] = UserDefaults.standard.dictionary(forKey: visibilityKey)
      layout["indicators"] = UserDefaults.standard.string(forKey: indicatorKey)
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
