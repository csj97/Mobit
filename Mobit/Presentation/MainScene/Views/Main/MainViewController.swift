//
//  MainViewController.swift
//  Mobit
//
//  Created by 조성재 on 7/16/24.
//

import FlexLayout
import GoogleMobileAds
import RxCocoa
import RxSwift
import ReactorKit
import PinLayout
import Then
import UIKit
import Network
import SnapKit
import SkeletonView

enum TableViewSection: CaseIterable {
  case main
  case invest
}

enum CryptoSortType: String {
  case normal
  case currentPriceAscending = "현재가↑"  // 오름차순 1,2,3,4
  case currentPriceDescending = "현재가↓" // 내림차순 4,3,2,1
  case previousDayAscending = "전일대비↑"
  case previousDayDescending = "전일대비↓"
  case tradeVolumeAscending = "거래대금↑"
  case tradeVolumeDescending = "거래대금↓"
  // 보유 탭 전용 (표시 시점 정렬)
  case evaluationPriceAscending = "평가금액↑"
  case evaluationPriceDescending = "평가금액↓"
  case averageBuyPriceAscending = "평균매수가↑"
  case averageBuyPriceDescending = "평균매수가↓"
  case profitRateAscending = "수익률↑"
  case profitRateDescending = "수익률↓"
}

/// FlexLayout이 leaf로 측정할 때 내부 Auto Layout 콘텐츠 높이를 돌려주는 컨테이너.
/// (기본 UIView.sizeThatFits는 Auto Layout 크기를 반영하지 않아 고정 높이가 필요해진다)
final class SelfSizingContentView: UIView {
  override func sizeThatFits(_ size: CGSize) -> CGSize {
	let targetWidth = size.width.isFinite && size.width > 0
	  ? size.width : UIView.layoutFittingCompressedSize.width
	let fitting = systemLayoutSizeFitting(
	  CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
	  withHorizontalFittingPriority: .required,
	  verticalFittingPriority: .fittingSizeLevel
	)
	return CGSize(width: size.width, height: fitting.height)
  }
}

class MainViewController: MobitBaseViewController {
  
  weak var coordinator: MainCoordinator?
  // 시세가 바뀌어도 같은 마켓과 셀 종류는 같은 행으로 식별한다.
  struct MarketRowID: Hashable {
    // ETH/KRW와 ETH/BTC처럼 결제 통화가 다른 마켓을 구분한다.
    let market: String
    // 같은 마켓이라도 일반 시세 셀과 보유 탭 셀을 구분한다.
    let isHolding: Bool
  }

  // 스냅샷에는 화면에 표시할 행 ID를 정렬된 순서로 담는다.
  var dataSource: UITableViewDiffableDataSource<TableViewSection, MarketRowID>?
  // 셀을 구성하거나 탭한 종목을 찾을 때 행 ID로 조회하는 표시 데이터다.
  var displayedQuotes: [MarketRowID: CryptoCellInfo] = [:]
  var disposeBag = DisposeBag()
  var reactor: MainReactor
  private let futuresReactor: FuturesAccountReactor?
  // 늦게 열린 화면도 현재 경로 상태와 이후 유실 알림을 함께 받는다.
  private let networkAvailability: Observable<Bool>
  // 숨겨진 메인 화면의 구독이 다른 탭 위에 로딩을 띄우지 않도록 한다.
  private var isMainVisible = false
  // 대기 상한 이후 같은 검증의 이벤트가 화면을 다시 잠그지 않도록 한다.
  private var loadingIndicatorTimedOut = false
  // 화면 잠금의 연속 대기 시간을 재설정하지 않고 한 번만 측정한다.
  private var loadingIndicatorTimeout: Disposable?
  // 화면 잠금 상한과 취소 시점을 실제 대기 없이 검증할 수 있게 한다.
  private let loadingIndicatorScheduler: SchedulerType
  // 같은 보류 결과의 자동 재시도가 오류 안내를 반복하지 않도록 한다.
  private var lastPresentedDataError: String?
  // 자동 복구 때 이 화면이 띄운 오류 알럿만 닫는다.
  private weak var dataErrorAlert: MobitAlertViewController?
  // 셀을 누르는 동안 건너뛴 화면 갱신은 터치가 끝나면 최신 상태로 한 번 반영한다.
  private var needsRefreshAfterHighlight = false
  var isSocketUpdating = false
  var prevSortedButton: UIButton?
  let defaultTitles = ["현재가 ↑↓", "전일대비 ↑↓", "거래대금 ↑↓"]
  // 보유 탭 전용 헤더/정렬 상태 (마켓 정렬과 독립적으로 관리)
  let holdDefaultTitles = ["평가금액 ↑↓", "평균매수가 ↑↓", "수익률 ↑↓"]
  private var holdSortBy: CryptoSortType = .normal
  private let mainNativeAdLastShownDateKey = "main_native_ad_popup_last_shown_date"
  private var hasRequestedMainNativeAd = false
  private var isLoadingMainNativeAd = false
  private var mainNativeAd: NativeAd?
  private var mainAdLoader: AdLoader?
  private var hasCheckedLegacyBTCSettlement = false
  
  var selectedTab: SelectedTab = .krw {
	didSet {
	  marketTabs.selectButton(withTag: selectedTab.rawValue)
	  self.reactor.action.onNext(.setSelectedTab(tab: selectedTab))
	}
  }
  
  private let cellIndentifier = "MainCryptoTableViewCell"
  
  init(
	reactor: MainReactor,
	futuresReactor: FuturesAccountReactor? = nil,
    networkAvailability: Observable<Bool> = NetworkMonitor.shared.availability,
    loadingIndicatorScheduler: SchedulerType = MainScheduler.instance
  ) {
	self.reactor = reactor
	self.futuresReactor = futuresReactor
    self.networkAvailability = networkAvailability
    self.loadingIndicatorScheduler = loadingIndicatorScheduler
	super.init(nibName: nil, bundle: nil)
  }
  
  deinit {
    loadingIndicatorTimeout?.dispose()
  }

  required init?(coder: NSCoder) {
	fatalError("init(coder:) has not been implemented")
  }
  
  // MARK: - UI Components
  let rootContainer: UIView = UIView()

  // FlexLayout이 내부 Auto Layout 콘텐츠 높이를 스스로 측정하도록 SelfSizingContentView 사용
  private let portfolioSummaryView = SelfSizingContentView().then {
	$0.backgroundColor = .clear
  }

  private let totalBalanceTitleLabel: UILabel = UILabel().then {
	$0.text = "총 매수"
	$0.font = .systemFont(ofSize: 12, weight: .medium)
	$0.textColor = .mobitColors(.textSecondary)
  }

  private let totalBalanceLabel: UILabel = UILabel().then {
	$0.text = "0"
	$0.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.textColor = .mobitColors(.textPrimary)
	$0.textAlignment = .right
	$0.adjustsFontSizeToFitWidth = true
	$0.minimumScaleFactor = 0.3
  }

  private let summaryVerticalDividerView: UIView = UIView().then {
	$0.backgroundColor = UIColor.mobitColors(.borderPrimary)
  }

  private let profitLossTitleLabel: UILabel = UILabel().then {
	$0.text = "평가손익"
	$0.font = .systemFont(ofSize: 12, weight: .medium)
	$0.textColor = .mobitColors(.textSecondary)
  }

  private let profitLossValueLabel: UILabel = UILabel().then {
	$0.text = "0"
	$0.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.textColor = .mobitColors(.textPrimary)
	$0.textAlignment = .right
	$0.adjustsFontSizeToFitWidth = true
	$0.minimumScaleFactor = 0.4
  }

  private let evaluationPriceTitleLabel: UILabel = UILabel().then {
	$0.text = "총 평가"
	$0.font = .systemFont(ofSize: 12, weight: .medium)
	$0.textColor = .mobitColors(.textSecondary)
  }

  private let evaluationPriceValueLabel: UILabel = UILabel().then {
	$0.text = "0"
	$0.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.textColor = .mobitColors(.textPrimary)
	$0.textAlignment = .right
	$0.adjustsFontSizeToFitWidth = true
	$0.minimumScaleFactor = 0.3
  }

  private let profitRateTitleLabel: UILabel = UILabel().then {
	$0.text = "수익률"
	$0.font = .systemFont(ofSize: 12, weight: .medium)
	$0.textColor = .mobitColors(.textSecondary)
  }

  private let profitRateValueLabel: UILabel = UILabel().then {
	$0.text = "0 %"
	$0.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.textColor = .mobitColors(.textPrimary)
	$0.textAlignment = .right
	$0.adjustsFontSizeToFitWidth = true
	$0.minimumScaleFactor = 0.4
  }
  
  // 거래소 버튼과 iOS 26 이상 검색 배경에 iOS 18 스타일의 반경을 적용한다.
  private static let searchRowCornerRadius: CGFloat = 10
  // 두 배경의 색상이 다크 모드에서도 함께 바뀌도록 한다.
  private static let searchRowBackgroundColor = UIColor { traits in
	traits.userInterfaceStyle == .dark ? .mobitColors(.surfacePrimary) : .systemGray6
  }

  let searchBar = UISearchBar().then {
	$0.backgroundColor = .clear
	$0.barTintColor = .clear
	$0.backgroundImage = UIImage()
	$0.translatesAutoresizingMaskIntoConstraints = true
  }

  private let exchangeSelectorButton = UIButton(type: .system).then {
	$0.configuration = .plain()
	$0.accessibilityIdentifier = "main.exchange"
	$0.accessibilityLabel = FuturesText.text("investment_select_exchange")
	$0.configuration?.contentInsets = NSDirectionalEdgeInsets(
	  top: 10,
	  leading: 14,
	  bottom: 10,
	  trailing: 12
	)
	$0.configuration?.imagePadding = 10
	$0.tintColor = UIColor.mobitColors(.textSecondary)
	$0.clipsToBounds = true
  }
  
  // 현물과 선물의 마켓 버튼을 트레이딩 상단 탭과 같은 방식으로 표시한다.
  private let marketTabs = MobitNeumorphicSegmentedControl()

  let holdButton: UIButton = UIButton().then {
	$0.setTitle("보유코인", for: .normal)
	$0.tag = 0
  }
  
  let krwButton: UIButton = UIButton().then {
	$0.setTitle("원화마켓", for: .normal)
	$0.tag = 1
  }
  
  let btcButton: UIButton = UIButton().then {
	$0.setTitle("BTC마켓", for: .normal)
	$0.tag = 2
  }
  
  // 관심 버튼
  let favoriteButton: UIButton = UIButton().then {
	$0.setTitle("즐겨찾기", for: .normal)
	$0.tag = 3
  }
  
  // 현재가 기준 정렬 버튼
  let currentPriceButton: UIButton = UIButton().then {
	$0.setTitle("현재가↓↑", for: .normal)
	$0.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.setTitleColor(.mobitColors(.textTertiary), for: .normal)
	$0.setTitleColor(.mobitColors(.accentPrimary), for: .selected)
	$0.tag = 0
  }
  
  // 전일대비
  let previousDayButton: UIButton = UIButton().then {
	$0.setTitle("전일대비↓↑", for: .normal)
	$0.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.setTitleColor(.mobitColors(.textTertiary), for: .normal)
	$0.setTitleColor(.mobitColors(.accentPrimary), for: .selected)
	$0.tag = 1
  }
  
  // 거래대금
  let tradingVolumeButton: UIButton = UIButton().then {
	$0.setTitle("거래대금↓↑", for: .normal)
	$0.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
	$0.setTitleColor(.mobitColors(.textTertiary), for: .normal)
	$0.setTitleColor(.mobitColors(.accentPrimary), for: .selected)
	$0.tag = 2
  }
  
  // 우측 하단 플로팅 버튼: 탭하면 공포·탐욕 지수 바텀시트를 띄운다
  private let fearGreedFloatingButton: UIButton = UIButton().then {
	$0.backgroundColor = .mobitColors(.surfaceElevated)
	$0.layer.cornerRadius = TradingControlsLayout.accessorySize / 2
	$0.accessibilityIdentifier = "fearGreedFloatingButton"
	// 떠 있는 듯한 입체 음영
	$0.layer.applyShadow(color: .black, alpha: 0.25, x: 0, y: 4, blur: 12)

	let font = UIFont.systemFont(ofSize: 12, weight: .bold)
	let paragraph = NSMutableParagraphStyle()
	paragraph.alignment = .center
	// 공포=파랑 / 탐욕=빨강 (앱 관례, 게이지와 동일)
	let title = NSMutableAttributedString(
	  string: "공포\n",
	  attributes: [.foregroundColor: UIColor(hex: "#4C6EF5"), .font: font, .paragraphStyle: paragraph]
	)
	title.append(NSAttributedString(
	  string: "탐욕",
	  attributes: [.foregroundColor: UIColor(hex: "#FA5252"), .font: font, .paragraphStyle: paragraph]
	))
	$0.titleLabel?.numberOfLines = 2
	$0.titleLabel?.textAlignment = .center
	$0.setAttributedTitle(title, for: .normal)
	$0.accessibilityLabel = "공포·탐욕 지수"
  }

  let tableView: UITableView = UITableView().then {
	$0.separatorStyle = .singleLine
	$0.separatorInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
  }
  
  let noHoldView: UIView = UIView().then {
	$0.backgroundColor = .mobitColors(.backgroundPrimary)
	$0.isHidden = true
  }
  
  let noHoldLabel: UILabel = UILabel().then {
	$0.text = "보유중인 코인이 없습니다."
	$0.font = .systemFont(ofSize: 14, weight: .medium)
	$0.numberOfLines = 0
	$0.textAlignment = .center
	$0.textColor = .mobitColors(.textPrimary)
  }
  
  let noFavoriteView: UIView = UIView().then {
	$0.backgroundColor = .mobitColors(.backgroundPrimary)
	$0.isHidden = true
  }
  
  let noFavoriteLabel: UILabel = UILabel().then {
	$0.text = "즐겨찾기 설정된 코인이 없습니다."
	$0.font = .systemFont(ofSize: 14, weight: .medium)
	$0.numberOfLines = 0
	$0.textAlignment = .center
	$0.textColor = .mobitColors(.textPrimary)
  }
  
  var networkLostView: NetworkLostView? = nil
  var lottieLoadingView: MobitLottieView? = nil
  
  
  // MARK: - Life Cycle
  
  // 화면을 구성한 선물 계좌가 있으면 전역 선택 대신 해당 계좌로 행동을 묶는다.
  private var analyticsAccount: TradingAccountID {
    futuresReactor?.account ?? .spot(for: ExchangeSelectionStore.currentExchange)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    isMainVisible = true
    resetLoadingIndicatorWait()
    updateLoadingIndicator()
	
	// 필요할 때 주석 해제 후, 배포
	// self.reactor.action.onNext(.checkNewVersion)
	self.updatePortfolioSummary()
	self.tableView.reloadData()
	
	guard self.selectedTab == .favorite else { return }
	self.updateFavoriteUI()
  }
  
  override func viewDidLoad() {
	super.viewDidLoad()
	self.view.backgroundColor = .mobitColors(.backgroundPrimary)
	
    UserDataManager.publishCurrentHoldings()

	self.addViews()
	self.setPortfolioSummaryView()
	self.setSearchBar()
	self.setExchangeSelectorButton()
	self.setTableView()
	self.setTabButton()
	self.setButtonGesture()
	self.setUpFlexItems()
	self.setFearGreedFloatingButton()

	self.bind(reactor: self.reactor)
    // 이미 오프라인이면 준비한 콘텐츠 위에 유실 안내를 올린다.
    self.checkNetworkStatus()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    MobitAnalyticsUtil.sendScreenEvent(
      location: "거래소_화면",
      stepDepth01: "거래소_탭",
      stepDepth02: "시세목록_조회",
      account: analyticsAccount
    )
    updateLoadingIndicator()
    self.requestMainNativeAdIfNeeded()
    if !reactor.currentState.totalCryptoList.isEmpty {
      presentLegacyBTCSettlementAlertIfNeeded(markets: reactor.currentState.totalCryptoList)
    }
  }
  
  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    hasCheckedLegacyBTCSettlement = false
    isMainVisible = false
    stopLoadingIndicatorWait()
    hideLoadingIndicator()
    updateMarketListSkeleton()
  }

  override func viewDidLayoutSubviews() {
	super.viewDidLayoutSubviews()
	
	rootContainer.pin.all(self.view.pin.safeArea)
	rootContainer.flex.layout()
    // 테이블 위에 겹친 실제 하단 크롬만 제외하고 목록 안내를 가운데 배치한다.
    let tabs = (navigationController?.parent ?? parent) as? MobitTabBarViewController
    // 부모 Safe Area에 이미 반영된 여백과 별도로 남는 겹침 높이다.
    let emptyGuideBottomInset = tabs?.getTradingContentBottomInset(in: tableView) ?? 0
    // Flex의 소수점 반올림 차이로 같은 크기를 반복 배치하지 않는다.
    let layoutTolerance = 1 / view.contentScaleFactor
    if let listContainer = tableView.superview,
       abs(noHoldView.frame.height - max(0, listContainer.bounds.height - emptyGuideBottomInset)) > layoutTolerance {
      noHoldView.flex.bottom(emptyGuideBottomInset)
      noFavoriteView.flex.bottom(emptyGuideBottomInset)
      rootContainer.flex.layout()
    }
    alignExchangeSelectorBackground()
    updateMarketListSkeleton()
    (navigationController?.parent as? MobitTabBarViewController)?.alignTradingAccessory(fearGreedFloatingButton)
  }
  
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
	self.view.endEditing(true)
  }
  
  // MARK: - Setup
  func addViews() {
	self.view.addSubview(self.rootContainer)
	self.rootContainer.addSubview(self.searchBar)
	self.rootContainer.addSubview(self.exchangeSelectorButton)
	self.rootContainer.addSubview(self.portfolioSummaryView)
	self.rootContainer.addSubview(self.currentPriceButton)
	self.rootContainer.addSubview(self.previousDayButton)
	self.rootContainer.addSubview(self.tradingVolumeButton)
	self.rootContainer.addSubview(self.tableView)
  }

  func setPortfolioSummaryView() {
	let totalBalanceRow = makeSummaryRow(
	  titleLabel: totalBalanceTitleLabel,
	  valueLabel: totalBalanceLabel
	)
	let evaluationPriceRow = makeSummaryRow(
	  titleLabel: evaluationPriceTitleLabel,
	  valueLabel: evaluationPriceValueLabel
	)
	let profitLossRow = makeSummaryRow(
	  titleLabel: profitLossTitleLabel,
	  valueLabel: profitLossValueLabel
	)
	let profitRateRow = makeSummaryRow(
	  titleLabel: profitRateTitleLabel,
	  valueLabel: profitRateValueLabel
	)

	let leftColumnStack = UIStackView(arrangedSubviews: [
	  totalBalanceRow,
	  evaluationPriceRow
	])
	leftColumnStack.axis = .vertical
	leftColumnStack.spacing = 5

	let rightColumnStack = UIStackView(arrangedSubviews: [
	  profitLossRow,
	  profitRateRow
	])
	rightColumnStack.axis = .vertical
	rightColumnStack.spacing = 5

	let contentStack = UIStackView(arrangedSubviews: [
	  leftColumnStack,
	  summaryVerticalDividerView,
	  rightColumnStack
	])
	contentStack.axis = .horizontal
	contentStack.alignment = .fill
	contentStack.distribution = .fill
	contentStack.spacing = 14

	self.portfolioSummaryView.addSubview(contentStack)

	contentStack.snp.makeConstraints { make in
	  make.top.equalToSuperview().offset(10)
	  make.leading.equalToSuperview().inset(14)
	  // FlexLayout의 초기 크기가 0일 때 끝과 하단 여백이 먼저 양보한다.
	  make.trailing.equalToSuperview().inset(14).priority(999)
	  make.bottom.equalToSuperview().inset(10).priority(999)
	}

	leftColumnStack.snp.makeConstraints { make in
	  make.width.equalTo(rightColumnStack)
	}

	summaryVerticalDividerView.snp.makeConstraints { make in
	  make.width.equalTo(1)
	}

	self.updatePortfolioSummary()
  }

  private func makeSummaryRow(
	titleLabel: UILabel,
	valueLabel: UILabel
  ) -> UIStackView {
	let stackView = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
	stackView.axis = .horizontal
	stackView.alignment = .center
	stackView.distribution = .fill
	stackView.spacing = 8
	return stackView
  }

  private func updatePortfolioSummary(
	cryptos: [CryptoTransactionDataModel]? = UserDataManager.userCryptoList
  ) {
	if let futuresReactor {
	  updateFuturesPortfolioSummary(futuresReactor)
	  return
	}
	// 거래소별 자산 분리: 현재 선택 거래소 보유분만 합산한다.
	let currentExchange = ExchangeSelectionStore.currentExchange
	guard let cryptos else {
      totalBalanceLabel.attributedText = attributedPortfolioKRW(nil)
      profitLossValueLabel.attributedText = attributedPortfolioKRW(nil)
      evaluationPriceValueLabel.attributedText = attributedPortfolioKRW(nil)
      profitRateValueLabel.text = "-"
      return
    }
    let holdings = cryptos.filter { $0.staticData.exchange == currentExchange }
	// BTC 마켓 보유분은 BTC 단위로 기록되므로 합산 전에 원화로 환산한다.
	let btcKRWPrice = AppDataManager.shared.lastBTCKRWPrice()
	let totalBuyAmount = PortfolioCalculator.totalBuyAmountDecimal(
	  cryptos: holdings,
	  btcKRWPrice: btcKRWPrice
	)
	let totalProfitLoss = PortfolioCalculator.totalEvaluationProfitLossDecimal(
	  cryptos: holdings,
	  btcKRWPrice: btcKRWPrice
	)
	let totalEvaluationPrice = PortfolioCalculator.totalEvaluationPrice(
	  cryptos: holdings,
	  btcKRWPrice: btcKRWPrice
	)
	let totalProfitRate = PortfolioCalculator.totalProfitRate(
	  totalProfitLoss: totalProfitLoss,
	  totalBuyAmount: totalBuyAmount
	)

	self.totalBalanceLabel.attributedText = self.attributedPortfolioKRW(totalBuyAmount.map(PortfolioCalculator.double))
	self.profitLossValueLabel.attributedText = self.attributedPortfolioKRW(
	  totalProfitLoss.map(PortfolioCalculator.double),
	  formatter: { self.formattedSignedKRW($0, includeUnit: false) }
	)
	self.evaluationPriceValueLabel.attributedText = self.attributedPortfolioKRW(totalEvaluationPrice)
	self.profitRateValueLabel.text = totalProfitRate.map { self.formattedSignedPercent($0) } ?? "-"
	self.profitLossValueLabel.textColor = self.portfolioValueColor(totalProfitLoss.map(PortfolioCalculator.double) ?? 0)
	self.profitRateValueLabel.textColor = self.portfolioValueColor(totalProfitRate ?? 0)
  }

  private func updateFuturesPortfolioSummary(_ reactor: FuturesAccountReactor) {
	let state = reactor.currentState
	let margin = state.snapshot.flatMap { _ in
	  try? reactor.positions.map { try $0.margin }.reduce(Decimal(0), FuturesDecimal.add)
	}
	let valuation = reactor.canDisplayValuation ? try? state.snapshot?.valuation(
	  for: reactor.account,
	  quotes: reactor.valuationQuotes,
	  now: Date(),
	  forDisplay: true
	) : nil
	let rate = valuation.flatMap {
	  $0.reservedMargin > 0
		? try? FuturesDecimal.multiply(FuturesDecimal.divide($0.unrealizedPnL, $0.reservedMargin), 100)
		: Decimal(0)
	}
	let pnl = valuation.map { NSDecimalNumber(decimal: $0.unrealizedPnL).doubleValue }
	let percent = rate.map { NSDecimalNumber(decimal: $0).doubleValue }
	totalBalanceTitleLabel.text = FuturesText.text("futures_total_margin")
	evaluationPriceTitleLabel.text = FuturesText.text("futures_total_evaluation")
	totalBalanceLabel.accessibilityIdentifier = "futures.main.margin"
	evaluationPriceValueLabel.accessibilityIdentifier = "futures.main.equity"
	profitLossValueLabel.accessibilityIdentifier = "futures.main.pnl"
	profitRateValueLabel.accessibilityIdentifier = "futures.main.roe"
	totalBalanceLabel.attributedText = attributedPortfolioKRW(margin.map { NSDecimalNumber(decimal: $0).doubleValue })
	evaluationPriceValueLabel.attributedText = attributedPortfolioKRW(valuation.flatMap { try? NSDecimalNumber(decimal: $0.positionsEquity).doubleValue })
	evaluationPriceValueLabel.accessibilityValue = nil
	profitLossValueLabel.attributedText = attributedPortfolioKRW(
	  pnl,
	  formatter: { self.formattedSignedKRW($0, includeUnit: false) }
	)
	profitRateValueLabel.text = percent.map { formattedSignedPercent($0) } ?? "-"
	profitLossValueLabel.textColor = portfolioValueColor(pnl ?? 0)
	profitRateValueLabel.textColor = portfolioValueColor(percent ?? 0)
  }

  /// BTC/KRW 시세를 아직 받지 못하면 0원 대신 '-'로 표시해 자산이 사라진 것처럼 보이지 않게 한다.
  private func attributedPortfolioKRW(
	_ value: Double?,
	formatter: ((Double) -> String)? = nil
  ) -> NSAttributedString {
	guard let value else { return NSAttributedString(string: "-") }
	return self.attributedKRWAmount(formatter?(value) ?? self.formattedKRW(value))
  }

  private func formattedKRW(_ value: Double) -> String {
	value == 0 ? "0" : abs(value).formatTradingValue()
  }

  // 금액 뒤에 작은 '원' 단위를 붙인다. 숫자는 라벨 기본 색/폰트 유지, '원'만 작게 회색 처리
  private func attributedKRWAmount(_ amountText: String) -> NSAttributedString {
	let numberFont = UIFont.systemFont(ofSize: 12, weight: .semibold)
	let unitFont = UIFont.systemFont(ofSize: 9, weight: .medium)
	let result = NSMutableAttributedString(string: amountText, attributes: [.font: numberFont])
	result.append(NSAttributedString(
	  string: " 원",
	  attributes: [.font: unitFont, .foregroundColor: UIColor.mobitColors(.textSecondary)]
	))
	return result
  }

  private func formattedSignedKRW(_ value: Double, includeUnit: Bool = true) -> String {
	guard value != 0 else { return includeUnit ? "0 \(FuturesText.text("currency_krw_unit"))" : "0" }
	let prefix = value > 0 ? "+" : "-"
	let formattedValue = "\(prefix)\(self.formattedKRW(value))"
	return includeUnit ? "\(formattedValue) \(FuturesText.text("currency_krw_unit"))" : formattedValue
  }

  private func formattedSignedPercent(_ value: Double) -> String {
	guard value != 0 else { return "0 %" }
	let prefix = value > 0 ? "+" : "-"
	let formattedValue = abs(value).formatSignificantDigits(digits: 3)
	return "\(prefix)\(formattedValue) %"
  }

  private func portfolioValueColor(_ value: Double) -> UIColor {
	MarketColorPalette.color(forSignedValue: value)
  }
  
  func setTableView() {
	let nib = UINib(nibName: "MainCryptoTableViewCell", bundle: nil)
	self.tableView.register(nib, forCellReuseIdentifier: self.cellIndentifier)
	self.tableView.register(
	  MainHoldingTableViewCell.self,
	  forCellReuseIdentifier: MainHoldingTableViewCell.reuseIdentifier
	)
	self.tableView.keyboardDismissMode = .onDrag
	self.tableView.backgroundColor = .mobitColors(.backgroundPrimary)
	self.tableView.backgroundView = nil
    self.tableView.isSkeletonable = true
    // XIB 높이는 추정에만 사용하고 실제 행 높이는 Auto Layout으로 측정한다.
    self.tableView.estimatedRowHeight = 60
	// 하단 탭바에 마지막 행이 가리지 않도록 여백 확보
	self.tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 70, right: 0)
	
	self.dataSource = SkeletonDiffableDataSource<TableViewSection, MarketRowID>(
	  tableView: self.tableView,
	  skeletonCellIdentifier: self.cellIndentifier,
	  prepareCellForSkeleton: { cell in
		(cell as? MainCryptoTableViewCell)?.prepareForSkeleton()
	  }
	) { [weak self] (tableView, indexPath, rowID) -> UITableViewCell? in
      guard let self, let crypto = self.displayedQuotes[rowID] else { return nil }
      // 행의 종류에 맞는 셀 재사용 식별자를 선택한다.
      let reuseIdentifier = rowID.isHolding ? MainHoldingTableViewCell.reuseIdentifier : self.cellIndentifier
      // 이 행의 데이터를 표시할 셀을 테이블에서 가져온다.
      let cell = tableView.dequeueReusableCell(withIdentifier: reuseIdentifier, for: indexPath)
      cell.selectionStyle = .none
      self.configure(cell, with: crypto)
	  return cell
	}
	
	self.dataSource?.defaultRowAnimation = .fade
	self.tableView.dataSource = self.dataSource
	self.tableView.delegate = self
  }
  
  private func configure(_ cell: UITableViewCell, with crypto: CryptoCellInfo) {
    if let holdingCell = cell as? MainHoldingTableViewCell {
      holdingCell.configure(crypto: crypto, product: futuresReactor == nil ? .spot : .perpetual)
    } else if let marketCell = cell as? MainCryptoTableViewCell {
      marketCell.configure(crypto: crypto, isScrolling: isSocketUpdating)
    }
  }

  func setButtonGesture() {
	self.currentPriceButton.addTarget(
	  self, action: #selector(tapOnSortButton(_:)), for: .touchUpInside
	)
	self.previousDayButton.addTarget(
	  self, action: #selector(tapOnSortButton(_:)), for: .touchUpInside
	)
	self.tradingVolumeButton.addTarget(
	  self, action: #selector(tapOnSortButton(_:)), for: .touchUpInside
	)
	self.exchangeSelectorButton.addTarget(
	  self,
	  action: #selector(didTapExchangeSelectorButton),
	  for: .touchUpInside
	)
  }
  
  @objc private func tapOnSortButton(_ sender: UIButton) {
	self.resumeSocket()

	let isHold = (self.selectedTab == .hold)
	let titles = isHold ? holdDefaultTitles : defaultTitles

	// 직전 선택 버튼 해제
	if let prevSortedButton = self.prevSortedButton,
	   prevSortedButton !== sender {
	  prevSortedButton.setTitle(titles[prevSortedButton.tag], for: .normal)
	  prevSortedButton.isSelected = false
	}

	// 오름↑ → 내림↓ → 초기(.normal) 3단계 순환
	let (ascending, descending) = self.sortTypes(forButtonTag: sender.tag, isHold: isHold)
	let current = isHold ? self.holdSortBy : self.reactor.currentState.sortBy
	let newSortType: CryptoSortType
	if current == ascending {
	  newSortType = descending
	} else if current == descending {
	  newSortType = .normal
	} else {
	  newSortType = ascending
	}

	// 적용: 보유는 표시 시점 정렬(리액터 미변경), 마켓은 기존 리액터 정렬
	if isHold {
	  self.holdSortBy = newSortType
	  self.refreshDisplayedList()
	} else {
	  self.reactor.action.onNext(.setSortType(sortBy: newSortType))
	}

	MobitAnalyticsUtil.sendClickEvent(event: .exchange_sort, account: analyticsAccount)
	MobitAnalyticsUtil.sendClickEvent(
	  location: "거래소_화면",
	  stepDepth01: "\(self.analyticsTabName(self.selectedTab))_탭",
	  stepDepth02: "정렬_변경",
	  stepDepth03: "\(self.analyticsSortCriterion(forButtonTag: sender.tag, isHold: isHold))_\(self.analyticsSortDirection(for: newSortType))",
	  account: self.analyticsAccount,
	  extraParameters: [
		"selected_tab": self.analyticsTabName(self.selectedTab),
		"sort_criterion": self.analyticsSortCriterion(forButtonTag: sender.tag, isHold: isHold),
		"sort_direction": self.analyticsSortDirection(for: newSortType),
		"sort_label": newSortType == .normal ? "기본순서" : newSortType.rawValue
	  ]
	)

	// 버튼 비주얼 (초기 순서면 기본 상태로 리셋)
	if newSortType == .normal {
	  sender.setTitle(titles[sender.tag], for: .normal)
	  sender.isSelected = false
	  self.prevSortedButton = nil
	} else {
	  sender.setTitle(newSortType.rawValue, for: .normal)
	  sender.isSelected = true
	  self.prevSortedButton = sender
	}
  }
  
  func setTabButton() {
	// 상품별로 노출하는 마켓만 같은 너비로 배치한다.
	let buttons = TradingRules.visibleMarketCurrencies(for: ExchangeSelectionStore.currentProduct).contains(.btc)
	  ? [holdButton, krwButton, btcButton, favoriteButton]
	  : [holdButton, krwButton, favoriteButton]
	for button in buttons {
	  button.addTarget(self, action: #selector(tapOnTabButton(_:)), for: .touchUpInside)
	}
	marketTabs.setButtons(buttons)
	marketTabs.selectButton(withTag: selectedTab.rawValue)
  }
  
  @objc private func tapOnTabButton(_ sender: UIButton) {
	guard sender.tag != self.selectedTab.rawValue else { return }
	
	switch sender.tag {
	case 0:
	  self.reactor.action.onNext(.loadUserCryptos)
	  self.selectedTab = .hold
	  self.refreshDisplayedList()
	  
	case 1:
	  self.selectedTab = .krw
	  self.refreshDisplayedList()
	  
	case 2:
	  self.selectedTab = .btc
	  self.refreshDisplayedList()
	  
	case 3:
	  self.selectedTab = .favorite
	  self.refreshDisplayedList()

	default:
	  break
	}

	MobitAnalyticsUtil.sendClickEvent(
	  location: "거래소_화면",
	  stepDepth01: "메인_탭",
	  stepDepth02: "탭_선택",
	  stepDepth03: self.analyticsTabName(self.selectedTab),
	  account: self.analyticsAccount,
	  extraParameters: ["selected_tab": self.analyticsTabName(self.selectedTab)]
	)

	// 탭별 정렬 상태에 맞춰 헤더(정렬 버튼) 복원
	self.updateSortHeaderUI()
  }

  /// UISearchBar 설정
  func setSearchBar() {
	// 모든 버전에서 시스템 입력칸의 배치와 편집 동작을 유지한다.
	let field = searchBar.searchTextField
	field.textColor = .mobitColors(.textPrimary)
	field.font = .systemFont(ofSize: 13)
	field.attributedPlaceholder = NSAttributedString(
	  string: "코인명/심볼 검색",
	  attributes: [
		.font: UIFont.systemFont(ofSize: 13),
		.foregroundColor: UIColor.mobitColors(.textTertiary)
	  ]
	)

	if #available(iOS 26.0, *) {
	  // 투명한 입력칸에도 남는 시스템 캡슐 테두리와 그림자를 제거한다.
	  field.borderStyle = .none
	  field.backgroundColor = .clear
	  // 거래소 버튼과 같은 모서리를 적용할 배경이다.
	  let background = UIView()
	  background.isUserInteractionEnabled = false
	  background.backgroundColor = Self.searchRowBackgroundColor
	  background.layer.cornerCurve = .continuous
	  background.layer.cornerRadius = Self.searchRowCornerRadius
	  searchBar.insertSubview(background, at: 0)
	  background.snp.makeConstraints { $0.edges.equalTo(field) }
	} else {
	  field.backgroundColor = Self.searchRowBackgroundColor
	}
	self.searchBar.delegate = self
  }

  func setExchangeSelectorButton() {
	var configuration = UIButton.Configuration.plain()
	configuration.imagePlacement = .leading
	configuration.imagePadding = 6
	configuration.indicator = .popup
	configuration.contentInsets = NSDirectionalEdgeInsets(
	  top: 7,
	  leading: 10,
	  bottom: 7,
	  trailing: 12
	)
	configuration.baseForegroundColor = .mobitColors(.textPrimary)
	// 거래소 선택 버튼에 검색 입력칸과 같은 배경을 적용한다.
	var background = UIButton.Configuration.plain().background
	background.backgroundColor = Self.searchRowBackgroundColor
	background.strokeWidth = 0
	configuration.cornerStyle = .fixed
	background.cornerRadius = Self.searchRowCornerRadius
	configuration.background = background
	self.exchangeSelectorButton.configuration = configuration
	self.exchangeSelectorButton.layer.cornerCurve = .continuous
	self.updateExchangeSelectorButtonTitle()
  }
  
  private func alignExchangeSelectorBackground() {
	// UISearchBar 내부 입력칸의 여백은 iOS 버전에 따라 달라진다.
	searchBar.layoutIfNeeded()
	// 두 컨트롤의 터치 영역은 유지하고 입력칸의 상하단만 맞춘다.
	let field = searchBar.searchTextField
	// 버튼 좌표로 변환해 위아래 여백의 픽셀 반올림까지 반영한다.
	let frame = field.convert(field.bounds, to: exchangeSelectorButton)
	guard frame.height > 0 else { return }
	if #unavailable(iOS 17.0) {
	  // iOS 16은 버튼 배경 여백을 무시하므로 터치 영역은 두고 표시 범위만 제한한다.
	  let visibleBounds = CGRect(
		x: 0,
		y: frame.minY,
		width: exchangeSelectorButton.bounds.width,
		height: frame.height
	  )
	  if exchangeSelectorButton.layer.mask?.frame != visibleBounds {
		// 검색 입력칸과 같은 높이와 모서리로 버튼을 표시한다.
		let mask = CALayer()
		mask.frame = visibleBounds
		mask.backgroundColor = UIColor.black.cgColor
		mask.cornerCurve = .continuous
		mask.cornerRadius = Self.searchRowCornerRadius
		exchangeSelectorButton.layer.mask = mask
	  }
	}
	// 배경만 조정해 로고와 제목의 여백은 유지한다.
	let insets = NSDirectionalEdgeInsets(
	  top: frame.minY,
	  leading: 0,
	  bottom: exchangeSelectorButton.bounds.height - frame.maxY,
	  trailing: 0
	)
	guard exchangeSelectorButton.configuration?.background.backgroundInsets != insets else { return }
	exchangeSelectorButton.configuration?.background.backgroundInsets = insets
  }

  /// FlexItem 설정
  func setUpFlexItems() {
	rootContainer.flex
	  .justifyContent(.start)
	  .direction(.column).define { flex in
		// 시스템 검색바의 자연 높이를 따르고 기존 45pt 터치 영역을 보장한다.
		flex.addItem().direction(.row).alignItems(.stretch).minHeight(45).define { flex in
		  flex.addItem(self.searchBar).grow(1).shrink(1)
		  flex.addItem(self.exchangeSelectorButton).marginLeft(4).marginRight(6)
		}

		flex.addItem(self.portfolioSummaryView)
		  .marginTop(4)

		flex.addItem(self.marketTabs).height(MobitLayout.minimumTouchSize)
		
		flex.addItem().direction(.row).define { flex in
		  flex.addItem().basis(0).grow(1).shrink(1)
		  flex.addItem(self.currentPriceButton).basis(0).grow(1).shrink(1)
		  flex.addItem(self.previousDayButton).basis(0).grow(1).shrink(1)
		  flex.addItem(self.tradingVolumeButton).basis(0).grow(1).shrink(1)
		  flex.backgroundColor(UIColor.mobitColors(.surfacePrimary))
		}
		
		flex.addItem(DividerLineView()).height(1)
		
		flex.addItem().direction(.column).define { flex in
		  flex.addItem(self.tableView).grow(1)
		  
		  flex.addItem(self.noHoldView)
			.position(.absolute)
			.top(0).bottom(80).left(0).right(0)
			.justifyContent(.center)
			.alignItems(.center)
			.paddingHorizontal(16)
			.backgroundColor(UIColor.mobitColors(.backgroundPrimary))
			.define { flex in
			  flex.addItem(self.noHoldLabel).width(100%)
			}

		  flex.addItem(self.noFavoriteView)
			.position(.absolute)
			.top(0).bottom(80).left(0).right(0)
			.justifyContent(.center)
			.alignItems(.center)
			.paddingHorizontal(16)
			.backgroundColor(UIColor.mobitColors(.backgroundPrimary))
			.define { flex in
			  flex.addItem(self.noFavoriteLabel).width(100%)
			}
		}.grow(1)
	  }
  }

  private func setFearGreedFloatingButton() {
	self.view.addSubview(self.fearGreedFloatingButton)
	self.fearGreedFloatingButton.snp.makeConstraints { make in
	  make.trailing.equalTo(self.view.safeAreaLayoutGuide).offset(-TradingControlsLayout.horizontalInset)
	  // 하단 탭바(65pt) 위에 띄운다
	  make.bottom.equalTo(self.view.safeAreaLayoutGuide).offset(-(CGFloat(65) + 16))
	  make.width.height.equalTo(TradingControlsLayout.accessorySize)
	}
	self.fearGreedFloatingButton.addTarget(
	  self, action: #selector(didTapFearGreedButton), for: .touchUpInside
	)
  }

  @objc private func didTapFearGreedButton() {
	guard presentedViewController == nil else { return }
	let levelTitle = self.analyticsFearGreedLevelTitle()
	MobitAnalyticsUtil.sendClickEvent(
	  location: "거래소_화면",
	  stepDepth01: "메인_플로팅버튼",
	  stepDepth02: "공포탐욕_설명_열기",
	  stepDepth03: levelTitle,
	  account: self.analyticsAccount,
	  extraParameters: [
		"fear_greed_level": levelTitle,
		"fear_greed_value": self.reactor.currentState.fearGreedState.cachedIndex?.value ?? -1
	  ]
	)
	self.coordinator?.presentFearGreedInfoVC(reactor: reactor)
  }

  @objc private func didTapExchangeSelectorButton() {
	guard presentedViewController == nil else { return }
	// 선택 확정까지 기존 거래소의 시세와 계좌를 유지한다.
	let currentExchange = ExchangeSelectionStore.currentExchange
	// 투자내역과 같은 시트를 사용하고 닫힌 뒤 기존 Coordinator로 전환한다.
	let controller = ExchangeSelectionSheetViewController(
	  selectedExchange: currentExchange
	) { [weak self] exchange in
	  guard let self else { return }
	  // 기존 분석 이벤트는 확인 완료 시점에만 기록한다.
	  let exchangeName = self.analyticsExchangeName(exchange)
	  // 현재 거래소를 다시 확인하면 화면과 소켓을 재구성하지 않는다.
	  let isCurrent = currentExchange == exchange
	  MobitAnalyticsUtil.sendClickEvent(
		location: "거래소_화면",
		stepDepth01: "거래소_선택",
		stepDepth02: "거래소_변경",
		stepDepth03: exchangeName,
		account: TradingAccountID(exchange: exchange, product: self.analyticsAccount.product, currency: .krw),
		extraParameters: [
		  "selected_exchange": exchangeName,
		  "previous_exchange": self.analyticsExchangeName(currentExchange),
		  "change_status": isCurrent ? "변경없음" : "변경있음"
		]
	  )
	  guard isCurrent == false else { return }
	  self.coordinator?.switchExchange(to: exchange)
	}
	controller.prepareSheet(for: view.bounds.width)

	MobitAnalyticsUtil.sendClickEvent(
	  location: "거래소_화면",
	  stepDepth01: "거래소_선택",
	  stepDepth02: "거래소_바텀시트_노출",
	  stepDepth03: self.analyticsExchangeName(currentExchange),
	  account: self.analyticsAccount,
	  extraParameters: ["selected_exchange": self.analyticsExchangeName(currentExchange)]
	)
	self.present(controller, animated: true)
  }

  private func updateExchangeSelectorButtonTitle() {
	let currentExchange = ExchangeSelectionStore.currentExchange
	let displayName = self.exchangeSelectorDisplayName(currentExchange)
	self.exchangeSelectorButton.accessibilityValue = displayName

	var nameAttributes = AttributeContainer()
	nameAttributes.font = .systemFont(ofSize: 15, weight: .semibold)
	nameAttributes.foregroundColor = UIColor.mobitColors(.textPrimary)
	self.exchangeSelectorButton.configuration?.attributedTitle = AttributedString(
	  displayName,
	  attributes: nameAttributes
	)
	self.exchangeSelectorButton.configuration?.image = self.exchangeLogoImage(
	  currentExchange,
	  size: 22
	)
	self.exchangeSelectorButton.configuration?.imagePlacement = .leading
	self.exchangeSelectorButton.configuration?.imagePadding = 6
	self.exchangeSelectorButton.configuration?.contentInsets = NSDirectionalEdgeInsets(
	  top: 7,
	  leading: 10,
	  bottom: 7,
	  trailing: 12
	)
  }
}

private extension MainViewController {
  func exchangeSelectorDisplayName(_ exchange: Exchange) -> String {
	switch exchange {
	case .upbit:
	  return "업비트"
	case .bithumb:
	  return "빗썸"
	case .binance:
	  return "Binance"
	case .okx:
	  return "OKX"
	}
  }

  func exchangeLogoImage(_ exchange: Exchange, size: CGFloat) -> UIImage? {
	let assetName: String
	switch exchange {
	case .upbit:
	  assetName = "upbit_logo"
	case .bithumb:
	  assetName = "bithumb_logo"
	case .binance, .okx:
	  return nil
	}

	guard let image = UIImage(named: assetName) else { return nil }
	let targetSize = CGSize(width: size, height: size)
	let renderer = UIGraphicsImageRenderer(size: targetSize)
	return renderer.image { _ in
	  image.draw(in: CGRect(origin: .zero, size: targetSize))
	}.withRenderingMode(.alwaysOriginal)
  }

  func analyticsTabName(_ tab: SelectedTab) -> String {
	switch tab {
	case .hold: return "보유코인"
	case .krw: return "원화마켓"
	case .btc: return "BTC마켓"
	case .favorite: return "즐겨찾기"
	}
  }

  func analyticsSortCriterion(forButtonTag tag: Int, isHold: Bool) -> String {
	if isHold {
	  switch tag {
	  case 0: return "평가금액"
	  case 1: return "평균매수가"
	  case 2: return "수익률"
	  default: return "알수없음"
	  }
	}

	switch tag {
	case 0: return "현재가"
	case 1: return "전일대비"
	case 2: return "거래대금"
	default: return "알수없음"
	}
  }

  func analyticsSortDirection(for sortType: CryptoSortType) -> String {
	switch sortType {
	case .normal:
	  return "기본순서"
	case .currentPriceAscending,
		.previousDayAscending,
		.tradeVolumeAscending,
		.evaluationPriceAscending,
		.averageBuyPriceAscending,
		.profitRateAscending:
	  return "오름차순"
	case .currentPriceDescending,
		.previousDayDescending,
		.tradeVolumeDescending,
		.evaluationPriceDescending,
		.averageBuyPriceDescending,
		.profitRateDescending:
	  return "내림차순"
	}
  }

  func analyticsFearGreedLevelTitle() -> String {
	guard let value = self.reactor.currentState.fearGreedState.cachedIndex?.value else {
	  return "데이터없음"
	}
	return FearGreedLevel(value: value).title
  }

  func analyticsExchangeName(_ exchange: Exchange) -> String {
	switch exchange {
	case .upbit:
	  return "업비트"
	case .bithumb:
	  return "빗썸"
	case .binance:
	  return "바이낸스"
	case .okx:
	  return "OKX"
	}
  }
}

// MARK: - Main Native Ad
extension MainViewController {
  private func requestMainNativeAdIfNeeded() {
    guard self.hasRequestedMainNativeAd == false else { return }
    self.hasRequestedMainNativeAd = true

    let defaults = UserDefaults.standard
    let todayKey = self.mainNativeAdTodayKey()
    let lastShownDate = defaults.string(forKey: self.mainNativeAdLastShownDateKey)

    if lastShownDate == todayKey {
      return
    }

    self.loadMainNativeAd()
  }

  private func mainNativeAdTodayKey() -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar.current
    formatter.locale = Locale(identifier: "ko_KR")
    formatter.timeZone = TimeZone.current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
  }

  private func loadMainNativeAd() {
    guard self.isLoadingMainNativeAd == false else { return }
    self.isLoadingMainNativeAd = true
    self.mainNativeAd = nil
    self.mainAdLoader?.delegate = nil
    self.mainAdLoader = nil

    let options = NativeAdViewAdOptions()
    let multipleOptions = MultipleAdsAdLoaderOptions()
    multipleOptions.numberOfAds = 1

    let adLoader = AdLoader(
      adUnitID: MobitConstants.nativeAdType,
      rootViewController: self,
      adTypes: [.native],
      options: [options, multipleOptions]
    )
    self.mainAdLoader = adLoader
    adLoader.delegate = self
    adLoader.load(Request())
  }

  private func presentMainNativeAdIfNeeded() {
    guard let ad = self.mainNativeAd else { return }
    guard self.presentedViewController == nil else { return }
    guard self.view.window != nil else { return }

    let popup = MainNativeAdPopupViewController(ad: ad) { [weak self] in
      self?.mainNativeAd = nil
    }
    popup.modalPresentationStyle = .overFullScreen
    popup.modalTransitionStyle = .crossDissolve
    self.present(popup, animated: true)
  }

  // 현재 거래소 목록에서 확인된 종목만 최신 체결가로 구형 BTC 보상을 요청한다.
  private func listedPairsForLegacySettlement(in markets: [CryptoCellInfo]) -> Set<ExchangePairID> {
    Set(markets.map {
      ExchangeMarketCodeConverter.pairID(fromDisplayMarket: $0.market, exchange: reactor.exchange)
    })
  }

  private func presentLegacyBTCSettlementAlertIfNeeded(markets: [CryptoCellInfo]) {
    guard futuresReactor == nil, !hasCheckedLegacyBTCSettlement,
          view.window != nil,
          presentedViewController == nil else { return }
    // 안내와 확인 버튼은 같은 목록을 사용하고 지급 직전에 거래소에서 다시 확인한다.
    let listedPairs = listedPairsForLegacySettlement(in: markets)
    guard let legacyHoldings = UserDataManager.legacyBTCMarketHoldings(in: listedPairs) else { return }
    guard !legacyHoldings.isEmpty else {
      hasCheckedLegacyBTCSettlement = true
      return
    }

    hasCheckedLegacyBTCSettlement = true

    show(
      alertType: .onlyConfirm,
      title: FuturesText.text("legacy_btc_settlement_title"),
      content: FuturesText.text("legacy_btc_settlement_message")
    ) { [weak self] confirmed in
      guard let self, confirmed else { return }
      self.reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: listedPairs))
    }
  }

  private func showLegacyBTCSettlementRetry(message: String) {
    guard viewIfLoaded?.window != nil, isMainVisible else { return }
    show(
      alertType: .canCancel,
      title: FuturesText.text("common_notice"),
      content: message,
      confirmTitle: FuturesText.text("data_retry")
    ) { [weak self] confirmed in
      guard let self, confirmed else { return }
      // 재시도는 현재 표시 중인 마켓에서 시작한다.
      let listedPairs = self.listedPairsForLegacySettlement(in: self.reactor.currentState.totalCryptoList)
      self.reactor.action.onNext(.settleLegacyBTCMarketHoldings(listedPairs: listedPairs))
    }
  }
}

// MARK: - Reactor Binding
extension MainViewController: View {
  
  func bind(reactor: MainReactor) {
	futuresReactor?.state
	  .observe(on: MainScheduler.instance)
	  .subscribe(onNext: { [weak self] _ in
		guard let self else { return }
		self.updatePortfolioSummary()
		if self.selectedTab == .hold { self.refreshDisplayedList() }
	  })
	  .disposed(by: disposeBag)
	
	// totalCryptoList 변경 감지 → 현재 탭에 맞게 필터링하여 스냅샷 적용
	reactor.state
	  .map { $0.totalCryptoList }
	  .throttle(.milliseconds(100), scheduler: MainScheduler.instance)
	  .distinctUntilChanged()
	  .observe(on: MainScheduler.instance)
	.subscribe(onNext: { [weak self] totalList in
		guard let self = self else { return }
		guard !self.isSocketUpdating else { return }
		
		self.updateUserCryptoList(from: totalList)
		
		self.refreshDisplayedList(totalList: totalList)

        if !totalList.isEmpty {
          self.presentLegacyBTCSettlementAlertIfNeeded(markets: totalList)
        }
	  })
	  .disposed(by: self.disposeBag)
	
	// 버전 체크
	reactor.state
	  .map { $0.isVersionDifferent }
	  .distinctUntilChanged()
	  .observe(on: MainScheduler.instance)
	  .subscribe(onNext: { [weak self] isDiffer in
		if isDiffer {
		  self?.coordinator?.pushNoticeAppUpdateVC()
		}
	  })
	  .disposed(by: self.disposeBag)
	
    // 상태 캐시가 반영된 다음 두 조회의 진행 여부를 함께 판단한다.
    Observable.merge(
      reactor.state.map { _ in () },
      futuresReactor?.state.map { _ in () } ?? .empty()
    )
      .observe(on: MainScheduler.asyncInstance)
      .subscribe(onNext: { [weak self] in self?.updateLoadingIndicator() })
      .disposed(by: disposeBag)

    NotificationCenter.default.rx.notification(UIApplication.willResignActiveNotification)
      .observe(on: MainScheduler.instance)
      .subscribe(onNext: { [weak self] _ in
        // 실제 applicationState 전환 전 도착한 상태 이벤트도 표시를 재개하지 못하게 한다.
        self?.loadingIndicatorTimedOut = true
        self?.stopLoadingIndicatorWait()
        self?.hideLoadingIndicator()
        self?.updateMarketListSkeleton()
      })
      .disposed(by: disposeBag)
    NotificationCenter.default.rx.notification(UIApplication.didBecomeActiveNotification)
      .observe(on: MainScheduler.asyncInstance)
      .subscribe(onNext: { [weak self] _ in
        self?.resetLoadingIndicatorWait()
        self?.updateLoadingIndicator()
      }).disposed(by: disposeBag)

	reactor.state
	  .map { $0.userCryptos }
	  .distinctUntilChanged()
	  .observe(on: MainScheduler.instance)
	  .subscribe(onNext: { [weak self] _ in
		guard let self = self else { return }
		self.updatePortfolioSummary()
		guard self.selectedTab == .hold else { return }
		self.refreshDisplayedList()
	  })
	  .disposed(by: self.disposeBag)

    reactor.state
      .map { $0.legacyBTCSettlementState }
      .distinctUntilChanged()
      .observe(on: MainScheduler.instance)
      .subscribe(onNext: { [weak self] state in
        guard let self else { return }
        switch state {
        case .idle:
          break
        case .loading:
          self.updateLoadingIndicator()
        case .completed(let remainingHoldingCount):
          self.updateLoadingIndicator()
          self.reactor.action.onNext(.loadUserCryptos)
          self.updatePortfolioSummary()
          if self.selectedTab == .hold { self.refreshDisplayedList() }
          if remainingHoldingCount > 0 {
            self.showLegacyBTCSettlementRetry(
              message: String(format: FuturesText.text("legacy_btc_settlement_remaining"), remainingHoldingCount)
            )
          }
        case .failed(let message):
          self.updateLoadingIndicator()
          self.showLegacyBTCSettlementRetry(message: message)
        }
      })
      .disposed(by: self.disposeBag)

    AppDataManager.shared.btcKRWPriceUpdates
      .observe(on: MainScheduler.instance)
      .filter { $0 == ExchangeSelectionStore.currentExchange }
      .subscribe(onNext: { [weak self] _ in
        self?.updatePortfolioSummary()
        if self?.selectedTab == .hold { self?.refreshDisplayedList() }
      })
      .disposed(by: self.disposeBag)

	UserDataManager.userAvailableBalanceObservable
	  .observe(on: MainScheduler.instance)
	  .subscribe(onNext: { [weak self] _ in
		self?.updatePortfolioSummary()
	  })
	  .disposed(by: self.disposeBag)
  }

  private func updateLoadingIndicator() {
    defer { updateMarketListSkeleton() }
    // 하나의 요청이 실패하면 전체 화면 잠금보다 오류·재시도 안내를 우선한다.
    let errorMessage = reactor.currentState.errorMessage != nil ? FuturesText.text("market_data_error")
      : futuresReactor.flatMap { reactor -> String? in
        guard reactor.needsDataRetry else { return nil }
        if reactor.currentState.loadFailed || reactor.currentState.dataFailure?.hold == .storageFailed {
          return FuturesText.text("futures_storage_error")
        }
        if case .storageFailed = reactor.currentState.status { return FuturesText.text("futures_storage_error") }
        return FuturesText.text("futures_data_held")
      }
    if let alert = dataErrorAlert, alert.content != errorMessage || networkLostView != nil {
      // 표시 전환 중의 닫기는 UIKit이 무시할 수 있어 표시 완료에서 다시 확인한다.
      guard !alert.isBeingPresented, !alert.isBeingDismissed else { return }
      if alert.presentingViewController != nil {
        alert.dismiss(animated: false) { [weak self, weak alert] in
          guard let self else { return }
          if self.dataErrorAlert === alert { self.dataErrorAlert = nil }
          self.updateLoadingIndicator()
        }
        return
      }
      dataErrorAlert = nil
    }
    // 복귀 검증은 공통 탭 컨테이너가 표시하고 메인은 최초 빈 목록 조회만 담당한다.
    let updating = reactor.currentState.isLoading && reactor.currentState.totalCryptoList.isEmpty
    if !updating { resetLoadingIndicatorWait() }
    guard isMainVisible else { return }
    guard viewIfLoaded?.window != nil,
      UIApplication.shared.applicationState == .active, networkLostView == nil else {
      stopLoadingIndicatorWait()
      hideLoadingIndicator()
      return
    }
    if errorMessage != nil {
      coordinator?.finishForegroundIndicator()
    }
    if reactor.currentState.legacyBTCSettlementState == .loading {
      stopLoadingIndicatorWait()
      showLoadingIndicator()
    } else if updating && errorMessage == nil && !loadingIndicatorTimedOut && lastPresentedDataError == nil {
      hideLoadingIndicator()
      if loadingIndicatorTimeout == nil {
        loadingIndicatorTimeout = Observable<Int>.timer(
          MainReactor.marketRequestTimeout,
          scheduler: loadingIndicatorScheduler
        )
          .observe(on: MainScheduler.instance)
          .subscribe(onNext: { [weak self] _ in
            self?.loadingIndicatorTimedOut = true
            self?.updateLoadingIndicator()
          })
      }
    } else {
      stopLoadingIndicatorWait()
      hideLoadingIndicator()
    }
    guard let errorMessage else {
      lastPresentedDataError = nil
      return
    }
    guard presentedViewController == nil,
      reactor.currentState.legacyBTCSettlementState != .loading else { return }
    if reactor.currentState.errorMessage != nil {
      guard errorMessage != lastPresentedDataError else { return }
    } else {
      guard futuresReactor?.claimDataFailureNotice() == true else { return }
    }
    lastPresentedDataError = errorMessage
    // 요약 아래 상태 행 대신 실패 시에만 표시하는 재시도 안내다.
    dataErrorAlert = show(
      alertType: .canCancel,
      content: errorMessage,
      confirmTitle: FuturesText.text("data_retry"),
      cancelTitle: FuturesText.text("common_confirm"),
      completion: { [weak self] in self?.updateLoadingIndicator() }
    ) { [weak self] confirmed in
      guard confirmed else { return }
      self?.retryMainData()
    }
    dataErrorAlert?.view.accessibilityIdentifier = "main.data.error"
  }

  private func updateMarketListSkeleton() {
    // 정상적인 빈 보유·즐겨찾기 목록과 이미 받은 실시간 시세는 로딩으로 덮지 않는다.
    let shouldShow = isMainVisible && viewIfLoaded?.window != nil
      && tableView.bounds.width > 0 && tableView.bounds.height > 0
      && UIApplication.shared.applicationState == .active && networkLostView == nil
      && (selectedTab == .krw || selectedTab == .btc)
      && reactor.currentState.isLoading && reactor.currentState.totalCryptoList.isEmpty
      && reactor.currentState.errorMessage == nil && !loadingIndicatorTimedOut
      && lastPresentedDataError == nil && futuresReactor?.needsDataRetry != true
      && reactor.currentState.legacyBTCSettlementState != .loading
    if shouldShow {
      guard !tableView.sk.isSkeletonActive else { return }
      tableView.showAnimatedGradientSkeleton(transition: .none)
    } else if tableView.sk.isSkeletonActive {
      // 테이블이 숨겨지기 전에 실제 데이터 소스를 복원해야 한다.
      tableView.hideSkeleton(reloadDataAfter: true, transition: .none)
    }
  }

  private func stopLoadingIndicatorWait() {
    loadingIndicatorTimeout?.dispose()
    loadingIndicatorTimeout = nil
  }

  private func resetLoadingIndicatorWait() {
    stopLoadingIndicatorWait()
    loadingIndicatorTimedOut = false
  }

  func retryMainData() {
    resetLoadingIndicatorWait()
    lastPresentedDataError = nil
    if reactor.currentState.errorMessage != nil { reactor.action.onNext(.loadCryptoList) }
    if futuresReactor?.hasVerificationFailure == true { futuresReactor?.action.onNext(.reload) }
  }

  /// 현재 탭 + 검색어에 따라 리스트 필터링
  private func filterListForCurrentTab(totalList: [CryptoCellInfo]) -> [CryptoCellInfo] {
	let searchText = self.searchBar.text?.lowercased() ?? ""
    let currentExchange = ExchangeSelectionStore.currentExchange
    // 목록 한 번의 필터링 중에는 같은 상품 정책을 적용하고 저장 설정을 반복 조회하지 않는다.
    let currentProduct = ExchangeSelectionStore.currentProduct
    let favoritePairIDs = Set(
      UserDataManager.userFavoritePairs
        .filter { $0.exchange == currentExchange }
        .map(\.pairID)
    )
	
    // 선물에서는 관심·보유 탭에서도 BTC 마켓 상세로 진입하지 않도록 제한한다.
    var filteredList = totalList.filter {
      TradingRules.isVisibleMarket($0.market, product: currentProduct)
    }
	
	// 1. 탭별 필터링
	switch self.selectedTab {
	case .hold:
	  if let futuresReactor {
		// 전체 보유 목록이 동일한 검증 기준의 평가 시세를 사용한다.
		let valuationQuotes = futuresReactor.valuationQuotes
		filteredList = filteredList.compactMap { cell in
		  guard let position = futuresReactor.positions.first(where: {
			ExchangePairID(exchange: $0.order.instrument.exchange, rawMarketCode: $0.order.instrument.rawSymbol) == cell.exchangePairID
		  }) else { return nil }
		  var enriched = cell
		  let value = futuresReactor.canDisplayValuation
			? try? FuturesText.valuation(position, quotes: valuationQuotes) : nil
		  enriched.holdingQuantity = NSDecimalNumber(decimal: position.quantity).doubleValue
		  enriched.averageBuyPrice = (try? position.averageEntryPrice).map { NSDecimalNumber(decimal: $0).doubleValue }
		  enriched.averageBuyPriceKRW = enriched.averageBuyPrice
		  enriched.evaluationPrice = value.map { NSDecimalNumber(decimal: $0.displayedEquity).doubleValue }
		  enriched.evaluationProfitLoss = (try? value?.displayedPnL).map { NSDecimalNumber(decimal: $0).doubleValue }
		  enriched.profitRate = value.map { NSDecimalNumber(decimal: $0.displayedROEPercent).doubleValue }
		  return enriched
		}
		break
	  }
	  // 보유 코인만 남기고, 보유데이터(보유량/평단/평가금액/수익률)를 표시 시세 기준으로 채운다.
	  let holdingByMarket = Dictionary(
        (self.reactor.currentState.userCryptos ?? [])
          .filter { $0.staticData.exchange == currentExchange }
          .map { ($0.staticData.exchangePairID, $0) },
		uniquingKeysWith: { first, _ in first }
	  )
	  filteredList = filteredList.compactMap { cell in
        guard let holding = holdingByMarket[cell.exchangePairID] else { return nil }
		var enriched = cell
		let qty = holding.staticData.holdingQuantity
		let avg = holding.staticData.averageBuyPrice
		enriched.holdingQuantity = qty
		enriched.averageBuyPrice = avg
        var pricedHolding = holding
        if let price = cell.tradePrice {
          pricedHolding.dynamicData.evaluationPrice = price * qty
        }
        let valuation = PortfolioCalculator.valuation(
          of: pricedHolding, btcKRWPrice: AppDataManager.shared.lastBTCKRWPrice(for: currentExchange)
        )
        enriched.averageBuyPriceKRW = valuation.averagePriceKRW.map(PortfolioCalculator.double)
        enriched.evaluationPrice = valuation.evaluationKRW.map(PortfolioCalculator.double)
        enriched.evaluationProfitLoss = valuation.profitLossKRW.map(PortfolioCalculator.double)
        enriched.profitRate = valuation.profitRate
		return enriched
	  }

	case .krw:
	  filteredList = filteredList.filter { $0.market.contains("/KRW") }
	  
	case .btc:
	  filteredList = filteredList.filter { $0.market.contains("/BTC") }
	  
	case .favorite:
      filteredList = filteredList.filter { favoritePairIDs.contains($0.exchangePairID) }
	}
	
	// 2. 검색어 필터링
	if !searchText.isEmpty {
	  filteredList = filteredList.filter {
		$0.market.lowercased().contains(searchText) ||
		$0.cryptoName.lowercased().contains(searchText)
	  }
	}

	// 3. 보유 탭은 마켓 정렬과 독립적으로 표시 시점에 정렬
	if self.selectedTab == .hold {
	  filteredList = self.sortHoldList(filteredList, by: self.holdSortBy)
	}

	return filteredList
  }

  /// 보유 탭 표시 시점 정렬 (마켓 정렬과 분리)
  private func sortHoldList(_ list: [CryptoCellInfo], by sortType: CryptoSortType) -> [CryptoCellInfo] {
	switch sortType {
	case .evaluationPriceAscending:  return list.sorted { PortfolioCalculator.orderedBefore($0.evaluationPrice, $1.evaluationPrice, ascending: true) }
	case .evaluationPriceDescending: return list.sorted { PortfolioCalculator.orderedBefore($0.evaluationPrice, $1.evaluationPrice, ascending: false) }
	case .averageBuyPriceAscending:  return list.sorted { PortfolioCalculator.orderedBefore($0.averageBuyPriceKRW, $1.averageBuyPriceKRW, ascending: true) }
	case .averageBuyPriceDescending: return list.sorted { PortfolioCalculator.orderedBefore($0.averageBuyPriceKRW, $1.averageBuyPriceKRW, ascending: false) }
	case .profitRateAscending:       return list.sorted { PortfolioCalculator.orderedBefore($0.profitRate, $1.profitRate, ascending: true) }
	case .profitRateDescending:      return list.sorted { PortfolioCalculator.orderedBefore($0.profitRate, $1.profitRate, ascending: false) }
	default:
	  if let futuresReactor {
		let markets = futuresReactor.positions.map { FuturesText.symbol($0.order.instrument) }
		return list.sorted {
		  (markets.firstIndex(of: $0.market) ?? Int.max) < (markets.firstIndex(of: $1.market) ?? Int.max)
		}
	  }
	  // 초기 순서: 보유 목록 순서 기준 (마켓 정렬 영향 없음)
	  let order = Dictionary(
        (self.reactor.currentState.userCryptos ?? [])
          .filter { $0.staticData.exchange == ExchangeSelectionStore.currentExchange }
          .enumerated()
          .map { ($1.staticData.exchangePairID, $0) },
		uniquingKeysWith: { first, _ in first }
	  )
      return list.sorted {
        (order[$0.exchangePairID] ?? Int.max) < (order[$1.exchangePairID] ?? Int.max)
      }
	}
  }

  /// 버튼 태그 → (오름, 내림) 정렬 타입 (탭에 따라 마켓/보유 컬럼)
  private func sortTypes(forButtonTag tag: Int, isHold: Bool) -> (CryptoSortType, CryptoSortType) {
	if isHold {
	  switch tag {
	  case 0: return (.evaluationPriceAscending, .evaluationPriceDescending)
	  case 1: return (.averageBuyPriceAscending, .averageBuyPriceDescending)
	  case 2: return (.profitRateAscending, .profitRateDescending)
	  default: return (.normal, .normal)
	  }
	} else {
	  switch tag {
	  case 0: return (.currentPriceAscending, .currentPriceDescending)
	  case 1: return (.previousDayAscending, .previousDayDescending)
	  case 2: return (.tradeVolumeAscending, .tradeVolumeDescending)
	  default: return (.normal, .normal)
	  }
	}
  }

  /// 현재 탭의 정렬 상태에 맞춰 헤더(정렬 버튼) 타이틀·선택 상태를 복원한다.
  private func updateSortHeaderUI() {
	let isHold = (self.selectedTab == .hold)
	let titles = isHold ? holdDefaultTitles : defaultTitles
	let currentSort = isHold ? self.holdSortBy : self.reactor.currentState.sortBy
	let buttons = [self.currentPriceButton, self.previousDayButton, self.tradingVolumeButton]
	self.currentPriceButton.superview?.flex.paddingHorizontal(
	  isHold ? MainHoldingTableViewCell.horizontalContentInset : 0
	)

	self.prevSortedButton = nil
	for button in buttons {
	  button.contentHorizontalAlignment = isHold ? .right : .center
	  let (asc, desc) = self.sortTypes(forButtonTag: button.tag, isHold: isHold)
	  if currentSort == asc || currentSort == desc {
		button.setTitle(currentSort.rawValue, for: .normal)
		button.isSelected = true
		self.prevSortedButton = button
	  } else {
		button.setTitle(titles[button.tag], for: .normal)
		button.isSelected = false
	  }
	}
	self.view.setNeedsLayout()
  }
  
  private func applySnapshot(cellInfos: [CryptoCellInfo]) {
    // 이전 탭에서 예약한 목록이 전환 후 화면에 적용되지 않도록 한다.
    let selectedTab = self.selectedTab
    DispatchQueue.main.async { [weak self] in
      guard let self, self.selectedTab == selectedTab else { return }
      self.updateMarketListSkeleton()
      guard !self.tableView.sk.isSkeletonActive else { return }
      self.updateDisplayedRows(cellInfos)
    }
  }

  func updateDisplayedRows(_ cellInfos: [CryptoCellInfo]) {
    guard let dataSource = self.dataSource else { return }
    // 이번 목록에서 같은 행 ID가 여러 번 나오면 첫 번째 데이터를 사용한다.
    var quotes: [MarketRowID: CryptoCellInfo] = [:]
    // 필터와 정렬이 결정한 순서를 보존한다.
    var rows: [MarketRowID] = []
    // 이전에 표시한 목록에도 있고 모델 값이 달라진 행 ID를 모은다.
    var changedRows: [MarketRowID] = []
    for crypto in cellInfos {
      // 선택한 탭에 따라 같은 마켓도 보유 행과 일반 행으로 구분한다.
      let row = MarketRowID(market: crypto.market, isHolding: selectedTab == .hold)
      guard quotes[row] == nil else { continue }
      rows.append(row)
      quotes[row] = crypto
      if let previous = self.displayedQuotes[row], previous != crypto {
        changedRows.append(row)
      }
    }

    // 현재 스냅샷과 새 목록의 행 ID 및 순서를 비교한다.
    let current = dataSource.snapshot()
    // 보유 탭 전환도 셀 종류가 달라지므로 구조 변경으로 취급한다.
    let structureChanged = current.sectionIdentifiers != [.main] || current.itemIdentifiers != rows
    guard structureChanged || !changedRows.isEmpty else { return }
    // 화면 이탈 후 도착한 갱신은 셀을 조회하지 않고 표시 데이터에만 반영한다.
    let isInWindow = tableView.window != nil
    // 셀을 누르는 동안에는 행의 추가·삭제·이동을 미룬다.
    if structureChanged && isInWindow && tableView.visibleCells.contains(where: \.isHighlighted) {
      self.needsRefreshAfterHighlight = true
      return
    }
    self.displayedQuotes = quotes
    if !structureChanged {
      // 화면을 다시 열면 viewWillAppear의 reloadData가 최신 시세로 셀을 구성한다.
      guard isInWindow else { return }
      // 행 ID와 순서가 같으면 스냅샷 적용을 생략하고 변경된 행의 셀만 갱신한다.
      for row in changedRows {
        guard let indexPath = dataSource.indexPath(for: row),
              let cell = tableView.cellForRow(at: indexPath),
              let crypto = quotes[row] else { continue }
        configure(cell, with: crypto)
      }
      return
    }
    // 새 행 순서를 적용하면서 표시 데이터도 달라진 기존 행을 함께 갱신한다.
    var snapshot = NSDiffableDataSourceSnapshot<TableViewSection, MarketRowID>()
    snapshot.appendSections([.main])
    snapshot.appendItems(rows, toSection: .main)
    // 차이 적용은 애니메이션을 꺼도 화면 이탈 후 셀 배치가 실행될 수 있다.
    dataSource.applySnapshotUsingReloadData(snapshot)
  }

  private func refreshDisplayedList(totalList: [CryptoCellInfo]? = nil) {
    // 테이블을 숨기기 전에 로딩용 데이터 소스와 행을 함께 복원한다.
    updateMarketListSkeleton()
	let filteredList = self.filterListForCurrentTab(
	  totalList: totalList ?? reactor.currentState.totalCryptoList
	)

	// 보유, 즐겨찾기 탭은 목록이 비면 테이블 대신 안내문구를 보여준다
	let emptyGuideTab: SelectedTab? = filteredList.isEmpty ? self.selectedTab : nil

	switch emptyGuideTab {
	case .hold:
	  self.tableView.isHidden = true
	  self.noHoldView.isHidden = false
	  if let futuresReactor {
		self.noHoldLabel.text = FuturesText.text(futuresReactor.currentState.loadFailed ? "futures_storage_error" : "futures_no_position")
	  } else {
        self.noHoldLabel.text = FuturesText.text(reactor.currentState.userCryptos == nil ? "futures_storage_error" : "trade_no_coins")
      }
	  self.noFavoriteView.isHidden = true

	case .favorite:
	  self.tableView.isHidden = true
	  self.noHoldView.isHidden = true
	  self.noFavoriteView.isHidden = false

	default:
	  self.tableView.isHidden = false
	  self.noHoldView.isHidden = true
	  self.noFavoriteView.isHidden = true
	}
	// Flex의 이전 문구 측정값을 버려 긴 오류·빈 상태 문구도 다시 가운데 배치한다.
	self.noHoldLabel.flex.markDirty()
	self.noFavoriteLabel.flex.markDirty()
	self.view.setNeedsLayout()
	self.applySnapshot(cellInfos: filteredList)
  }
  
  /// 사용자 매수 목록 업데이트
  private func updateUserCryptoList(from cellInfos: [CryptoCellInfo]) {
	// 전환 전에 예약된 목록 갱신은 새 거래소의 마지막 시세가 될 수 없다.
	guard reactor.exchange == ExchangeSelectionStore.currentExchange,
		  let storedHoldings = UserDataManager.userCryptoList, !storedHoldings.isEmpty else { return }
    // 시세 반영 전후의 보유 목록을 비교해 변경분이 있을 때만 저장한다.
    var userCryptoList = storedHoldings

	// 같은 거래소·마켓에 보유 건이 중복된 구버전 기록은 시세 갱신에서도 보존한다.
	let indicesByPairID = Dictionary(grouping: storedHoldings.indices) { storedHoldings[$0].staticData.exchangePairID }

	for cell in cellInfos {
	  // 시세를 요청한 거래소와 동일한 보유분에만 저장한다.
	  let pairID = ExchangeMarketCodeConverter.pairID(fromDisplayMarket: cell.market, exchange: reactor.exchange)
	  guard let currentPrice = cell.tradePrice, currentPrice.isFinite, currentPrice > 0,
			let indices = indicesByPairID[pairID], indices.count == 1, let idx = indices.first else { continue }

	  let avg = userCryptoList[idx].staticData.averageBuyPrice
	  let qty = userCryptoList[idx].staticData.holdingQuantity

	  userCryptoList[idx].dynamicData.profitRate = MarketDataServiceUtil.shared.calculateProfitRate(
		  currentPrice: currentPrice,
		  averageBuyPrice: avg
		)

	  userCryptoList[idx].dynamicData.evaluationPrice = MarketDataServiceUtil.shared.calculateEvalPrice(
		currentPrice: currentPrice,
		holdingQuantity: qty
	  )

	  userCryptoList[idx].dynamicData.evaluationProfitLoss = MarketDataServiceUtil.shared.calculateEvalProfitLoss(
		currentPrice: currentPrice,
		holdingQuantity: qty,
		averageBuyPrice: avg
	  )
	  userCryptoList[idx].updateSettlementPriceSnapshot(currentPrice: currentPrice)
	}

	if userCryptoList != storedHoldings {
	  UserDataManager.userCryptoList = userCryptoList
	}
	self.updatePortfolioSummary(cryptos: userCryptoList)
  }
  
  /// 즐겨찾기 UI 업데이트
  private func updateFavoriteUI() {
	self.refreshDisplayedList()
  }
}

// MARK: - TableView Delegate
extension MainViewController: UITableViewDelegate {
  
  func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
    guard needsRefreshAfterHighlight else { return }
    needsRefreshAfterHighlight = false
    // applySnapshot은 다음 메인 큐 차례에 실행되어 현재 행 선택을 먼저 완료한다.
    refreshDisplayedList()
  }

  func displayedCrypto(at indexPath: IndexPath) -> CryptoCellInfo? {
    guard let row = dataSource?.itemIdentifier(for: indexPath) else { return nil }
    return displayedQuotes[row]
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    // 검색·정렬 갱신이 예약돼 있어도 사용자가 실제로 누른 종목을 연다.
    guard let selectedCrypto = displayedCrypto(at: indexPath) else { return }
	guard !selectedCrypto.isUpcomingListing else {
	  self.show(
		alertType: .onlyConfirm,
		title: "안내",
		content: "신규 상장 예정 코인입니다.",
		callBack: nil
	  )
	  return
	}
	let symbol = selectedCrypto.market.replacingOccurrences(
	  of: "/(KRW|BTC)",
	  with: "",
	  options: .regularExpression
	)
	
    MobitAnalyticsUtil.sendClickEvent(
      location: "거래소_화면",
      stepDepth01: "종목_목록",
      stepDepth02: "종목_선택",
      stepDepth03: self.analyticsTabName(self.selectedTab),
      account: analyticsAccount,
      instrument: TradingInstrumentID(
        exchange: analyticsAccount.exchange,
        product: analyticsAccount.product,
        rawSymbol: MarketFormat.apiMarket(fromDisplayMarket: selectedCrypto.market),
        settlementCurrency: selectedCrypto.market.hasSuffix("/BTC") ? .btc : .krw
      )
    )
	self.coordinator?.pushCryptoTradeVC(
	  selectCrypto: selectedCrypto,
	  cmcSymbol: symbol,
	  completion: { [weak self] errorMsg in
		guard let self = self else { return }
		
		if let errorMsg = errorMsg {
		  self.show(
			alertType: .onlyConfirm,
			title: "안내",
			content: errorMsg,
			callBack: nil
		  )
		} else {
		  if let searchText = self.searchBar.text, !searchText.isEmpty {
			self.searchBar.text = ""
			self.searchBar.resignFirstResponder()
		  }
		  self.reactor.action.onNext(.disconnectSocket)
		}
	  }
	)
  }
  
  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
	isSocketUpdating = true
  }

  // 감속 없이 드래그가 끝나면 didEndDecelerating이 호출되지 않아 잠금이 남는다.
  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
	guard !decelerate else { return }
	releaseSocketUpdatingLock()
  }

  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
	releaseSocketUpdatingLock()
  }

  /// 잠금 해제 후, 스크롤 중 건너뛴 시세를 현재 상태로 한 번 반영한다.
  private func releaseSocketUpdatingLock() {
	isSocketUpdating = false

	let totalList = reactor.currentState.totalCryptoList
	updateUserCryptoList(from: totalList)
	applySnapshot(cellInfos: filterListForCurrentTab(totalList: totalList))
  }
}


// MARK: - UISearchBarDelegate

extension MainViewController: UISearchBarDelegate {
  
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
	// 검색어가 변경되면 자동으로 필터링됨 (bind에서 처리)
	let filteredList = self.filterListForCurrentTab(
	  totalList: reactor.currentState.totalCryptoList
	)
	self.applySnapshot(cellInfos: filteredList)
  }
  
  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
	searchBar.text = nil
	searchBar.resignFirstResponder()
	
	let filteredList = self.filterListForCurrentTab(
	  totalList: reactor.currentState.totalCryptoList
	)
	self.applySnapshot(cellInfos: filteredList)
  }
}

// MARK: - WebSocket Pause & Resume
extension MainViewController: SocketControllable {
  
  func pauseSocket() {
    self.reactor.action.onNext(.pauseSocket)
  }
  
  func resumeSocket() {
    // 비활성 중 연결이 복구됐어도 실제 복귀 시 실패한 초기 목록을 다시 준비한다.
    self.reactor.action.onNext(reactor.currentState.totalCryptoList.isEmpty || reactor.currentState.errorMessage != nil ? .loadCryptoList : .resumeSocket)
  }
}

extension MainViewController: AdLoaderDelegate, NativeAdLoaderDelegate, NativeAdDelegate {
  func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
    self.isLoadingMainNativeAd = false
    nativeAd.delegate = self
    self.mainNativeAd = nativeAd
    Log.info("메인 네이티브 광고 로드 완료")
    self.presentMainNativeAdIfNeeded()
  }

  func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
    self.isLoadingMainNativeAd = false
    self.mainNativeAd = nil
    Log.info("메인 네이티브 광고 로드 실패: \(error.localizedDescription)")
  }

  func nativeAdDidRecordClick(_ nativeAd: NativeAd) {
    Log.info("메인 네이티브 광고 클릭")
  }

  func nativeAdDidRecordImpression(_ nativeAd: NativeAd) {
	UserDefaults.standard.set(self.mainNativeAdTodayKey(), forKey: self.mainNativeAdLastShownDateKey)
    Log.info("메인 네이티브 광고 노출")
  }
}

// MARK: - Network Monitoring
extension MainViewController {
  
  func checkNetworkStatus() {
    networkAvailability.distinctUntilChanged().observe(on: MainScheduler.instance)
      .subscribe(onNext: { [weak self] isConnected in
        guard let self else { return }
        if !isConnected {
          self.showNetworkLostView()
          self.stopLoadingIndicatorWait()
          self.hideLoadingIndicator()
          self.updateMarketListSkeleton()
          if let alert = self.presentedViewController as? MobitAlertViewController,
            alert.view.accessibilityIdentifier == "main.data.error" {
            alert.dismiss(animated: false)
          }
        } else {
          // 초기 실패한 목록도 재연결 때 다시 읽고 기존 목록은 소켓 연결을 복구한다.
          self.hideNetworkLostView()
          self.resetLoadingIndicatorWait()
          self.updateLoadingIndicator()
          if self.view.window != nil && UIApplication.shared.applicationState == .active {
            self.reactor.action.onNext(self.reactor.currentState.totalCryptoList.isEmpty || self.reactor.currentState.errorMessage != nil ? .loadCryptoList : .resumeSocket)
          }
        }
      }).disposed(by: disposeBag)
  }

  /// 네트워크 유실 화면 노출
  private func showNetworkLostView() {
	
	// 중복 생성 방지
	if self.networkLostView != nil { return }
	
	self.networkLostView = NetworkLostView()
	guard let networkLostView = self.networkLostView else { return }
	
	networkLostView.configure()
	view.addSubview(networkLostView)
	
	networkLostView.snp.makeConstraints { make in
	  make.edges.equalToSuperview()
	}
  }
  
  /// 네트워크 유실 화면 제거
  private func hideNetworkLostView() {
	guard let networkLostView = self.networkLostView else { return }
	networkLostView.removeFromSuperview()
	self.networkLostView = nil
  }
}

final class MainNativeAdPopupViewController: UIViewController {
  private let ad: NativeAd
  private let onDismiss: (() -> Void)?

  init(ad: NativeAd, onDismiss: (() -> Void)? = nil) {
    self.ad = ad
    self.onDismiss = onDismiss
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    self.setupUI()
  }

  private func setupUI() {
    self.view.backgroundColor = .clear

    let dimView = UIView()
    dimView.translatesAutoresizingMaskIntoConstraints = false
    dimView.backgroundColor = UIColor.black.withAlphaComponent(0.45)
    let tapGesture = UITapGestureRecognizer(target: self, action: #selector(self.dismissPopup))
    dimView.addGestureRecognizer(tapGesture)

	let closeBackgroundView = UIView()
	closeBackgroundView.backgroundColor = .mobitColors(.surfaceElevated)
	closeBackgroundView.clipsToBounds = true

	let closeButton = UIButton(type: .system)
	closeButton.tintColor = .mobitColors(.textPrimary)
	let symbolConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
	closeButton.setPreferredSymbolConfiguration(symbolConfig, forImageIn: .normal)
	closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
	closeButton.accessibilityLabel = FuturesText.text("settings_close")
	closeButton.addTarget(self, action: #selector(self.dismissPopup), for: .touchUpInside)

    let cardView = self.makeAdCardView(ad: self.ad)
    cardView.translatesAutoresizingMaskIntoConstraints = false

    self.view.addSubview(dimView)
    self.view.addSubview(closeBackgroundView)
    self.view.addSubview(cardView)
	closeBackgroundView.addSubview(closeButton)
	
	dimView.snp.makeConstraints { make in
	  make.edges.equalToSuperview()
	}
	
	closeBackgroundView.snp.makeConstraints { make in
	  make.trailing.equalTo(cardView.snp.trailing)
	  make.top.equalTo(cardView.snp.bottom)
	  make.width.height.equalTo(MobitLayout.minimumTouchSize)
	  make.bottom.lessThanOrEqualTo(self.view.safeAreaLayoutGuide)
	}

	closeButton.snp.makeConstraints { make in
	  make.edges.equalToSuperview()
	}
	
	cardView.snp.makeConstraints { make in
	  make.centerX.equalToSuperview()
	  // 작은 화면에서는 카드보다 아래에 붙은 닫기 버튼까지 안전 영역에 둔다.
	  make.centerY.equalToSuperview().priority(999)
	  make.leading.greaterThanOrEqualTo(self.view.safeAreaLayoutGuide.snp.leading).offset(16)
	  make.trailing.lessThanOrEqualTo(self.view.safeAreaLayoutGuide.snp.trailing).offset(-16)
	  make.top.greaterThanOrEqualTo(self.view.safeAreaLayoutGuide.snp.top).offset(16)
	  make.width.equalTo(self.view.safeAreaLayoutGuide.snp.width).multipliedBy(0.88).priority(999)
	}
  }

  private func makeAdCardView(ad: NativeAd) -> NativeAdView {
    let adView = NativeAdView()
    adView.backgroundColor = .mobitColors(.surfaceElevated)
    adView.layer.cornerRadius = 4
    adView.layer.masksToBounds = true

    let container = UIView()
    adView.addSubview(container)
	container.snp.makeConstraints { make in
	  make.edges.equalToSuperview().inset(16)
	}

    let badgeLabel = UILabel()
    badgeLabel.text = "광고"
    badgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .bold)
    badgeLabel.textColor = .white
    badgeLabel.backgroundColor = UIColor.mobitPrimary
    badgeLabel.layer.cornerRadius = 4
    badgeLabel.layer.masksToBounds = true
    badgeLabel.textAlignment = .center

    let adChoicesView = AdChoicesView()

    let mediaView = MediaView()
    mediaView.layer.cornerRadius = 12
    mediaView.clipsToBounds = true

    let headlineLabel = UILabel()
    headlineLabel.font = UIFont.boldSystemFont(ofSize: 16)
    headlineLabel.numberOfLines = 0
	headlineLabel.textColor = .mobitColors(.textPrimary)

    let bodyLabel = UILabel()
    bodyLabel.font = UIFont.systemFont(ofSize: 12)
    bodyLabel.numberOfLines = 0
	bodyLabel.textColor = .mobitColors(.textSecondary)

    let ctaButton = UIButton(type: .system)
	
	var config = UIButton.Configuration.filled()
	config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)
	config.baseBackgroundColor = .mobitPrimary
	config.baseForegroundColor = .white
	config.cornerStyle = .fixed
	config.background.cornerRadius = 8
	ctaButton.configuration = config

    ctaButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
	ctaButton.configuration = config
    ctaButton.isUserInteractionEnabled = false

    let iconView = UIImageView()
    iconView.layer.cornerRadius = 8
    iconView.clipsToBounds = true
    iconView.contentMode = .scaleAspectFit

    let advertiserLabel = UILabel()
    advertiserLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
    advertiserLabel.textColor = .mobitColors(.textTertiary)
    advertiserLabel.numberOfLines = 1

    container.addSubview(badgeLabel)
    container.addSubview(adChoicesView)
    container.addSubview(mediaView)
    container.addSubview(iconView)
    container.addSubview(headlineLabel)
    container.addSubview(bodyLabel)
    container.addSubview(ctaButton)
    container.addSubview(advertiserLabel)

    let mediaAspectRatio = ad.mediaContent.aspectRatio > 0 ? ad.mediaContent.aspectRatio : 1.91

    badgeLabel.snp.makeConstraints { make in
      make.top.leading.equalToSuperview()
      make.width.greaterThanOrEqualTo(36)
      make.height.equalTo(22)
    }

    adChoicesView.snp.makeConstraints { make in
      make.centerY.equalTo(badgeLabel.snp.centerY)
      make.trailing.equalToSuperview()
      make.width.lessThanOrEqualTo(40)
      make.height.lessThanOrEqualTo(20)
      make.leading.greaterThanOrEqualTo(badgeLabel.snp.trailing).offset(8)
    }

    mediaView.snp.makeConstraints { make in
      make.top.equalTo(badgeLabel.snp.bottom).offset(12)
      make.leading.trailing.equalToSuperview()
      make.height.equalTo(mediaView.snp.width).dividedBy(mediaAspectRatio).priority(999)
      make.height.greaterThanOrEqualTo(120)
      make.height.lessThanOrEqualTo(container.snp.width).multipliedBy(1.25)
    }

    iconView.snp.makeConstraints { make in
      make.top.equalTo(mediaView.snp.bottom).offset(12)
      make.leading.equalToSuperview()
      make.width.equalTo(container.snp.width).multipliedBy(0.18).priority(999)
      make.width.greaterThanOrEqualTo(44)
      make.width.lessThanOrEqualTo(64)
      make.height.equalTo(iconView.snp.width)
    }

    headlineLabel.snp.makeConstraints { make in
      make.top.equalTo(iconView.snp.top)
      make.leading.equalTo(iconView.snp.trailing).offset(12)
      make.trailing.equalToSuperview()
    }

    bodyLabel.snp.makeConstraints { make in
      make.top.equalTo(headlineLabel.snp.bottom).offset(8)
      make.leading.trailing.equalTo(headlineLabel)
    }

    ctaButton.snp.makeConstraints { make in
      make.top.equalTo(iconView.snp.bottom)
      make.leading.equalTo(iconView.snp.leading)
      make.trailing.lessThanOrEqualToSuperview()
    }

    advertiserLabel.snp.makeConstraints { make in
      make.top.equalTo(ctaButton.snp.bottom).offset(10)
      make.top.greaterThanOrEqualTo(iconView.snp.bottom).offset(10)
      make.leading.trailing.equalToSuperview()
      make.bottom.equalToSuperview()
    }

    headlineLabel.text = ad.headline
    bodyLabel.text = ad.body
    ctaButton.setTitle(ad.callToAction, for: .normal)

    if let icon = ad.icon?.image {
      iconView.image = icon
      iconView.isHidden = false
    } else {
      iconView.isHidden = true
    }

    if let advertiser = ad.advertiser {
      advertiserLabel.text = "제공: \(advertiser)"
      advertiserLabel.isHidden = false
    } else {
      advertiserLabel.isHidden = true
    }

    adView.mediaView = mediaView
    adView.headlineView = headlineLabel
    adView.bodyView = bodyLabel
    adView.callToActionView = ctaButton
    adView.iconView = iconView
    adView.adChoicesView = adChoicesView
    adView.advertiserView = advertiserLabel
    adView.nativeAd = ad

    return adView
  }

  @objc private func dismissPopup() {
    self.dismiss(animated: true) { [weak self] in
      self?.onDismiss?()
    }
  }
}
