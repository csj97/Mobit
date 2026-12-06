//
//  MainTabBarCoordinator.swift
//  Mobit
//
//  Created by 조성재 on 7/16/24.
//

import UIKit

class AppTabBarCoordinator: BaseCoordinator {
  var childCoordinators = [BaseCoordinator]()
  var navigationController: UINavigationController
  // 탭 화면의 표시 완료를 상위 Coordinator에 전달한다.
  var mainScreenShownCallBack: (() -> Void)?
  // 거래소·상품 전환 후 대기 중인 청산 안내의 표시 조건을 다시 확인한다.
  var tradingSelectionChangedCallBack: (() -> Void)?
  private let mobitTabBarController = MobitTabBarViewController()
  private var futuresCoordinator: FuturesCoordinator?
  private var mainCoordinator: MainCoordinator?
  private var investmentCoordinator: InvestmentCoordinator?
  private var newsCoordinator: NewsCoordinator?
  private var moreCoordinator: MoreCoordinator?
  
  init(navigationController: UINavigationController) {
	self.navigationController = navigationController
  }
  
  // 거래소 변경 시 인트로에서 받은 다른 거래소의 목록을 폐기한다.
  private var launchMarkets: (exchange: Exchange, useCase: MainUseCase)?

  func prefetchLaunchMarketList() {
    // REST 대상과 결과를 소비할 메인 화면의 거래소를 고정한다.
    let exchangeProvider = ExchangeAdapterRegistry.default
    // 같은 UseCase가 진행 중인 요청과 이미 도착한 결과를 모두 이어받는다.
    let useCase = MainUseCase(mainRepository: MainRepository(exchangeProvider: exchangeProvider))
    launchMarkets = (exchangeProvider.exchange, useCase)
    useCase.prefetchLaunchMarketList()
  }

  func start() {
	mobitTabBarController.didAppearCallBack = mainScreenShownCallBack
	mobitTabBarController.onProductSelected = { [weak self] product in
	  guard let self, product != ExchangeSelectionStore.currentProduct else { return }
      MobitAnalyticsUtil.sendClickEvent(
        location: "거래소_화면",
        stepDepth01: "투자모드_선택",
        stepDepth02: "투자모드_변경",
        stepDepth03: MobitAnalyticsUtil.productName(product),
        account: TradingAccountID(exchange: ExchangeSelectionStore.currentExchange, product: product, currency: .krw),
        extraParameters: ["previous_product": MobitAnalyticsUtil.productName(ExchangeSelectionStore.currentProduct)]
      )
	  mainCoordinator?.disconnectSocket()
	  futuresCoordinator?.disconnectSocket()
	  ExchangeSelectionStore.currentProduct = product
	  if TradingRules.Futures.HistoryCheck.shouldRefresh(on: .productSelection, selectedProduct: product) {
		FuturesHistoryCheckService.shared.refresh()
	  }
	  configureTabs(selectedIndex: mobitTabBarController.selectedIndex)
	  tradingSelectionChangedCallBack?()
	}
	self.configureTabs(selectedIndex: 0)
	self.navigationController.viewControllers = [mobitTabBarController]
	(self.navigationController.viewIfLoaded?.window as? CustomWindow)?.updateLegacyContentSize()
	self.navigationController.isNavigationBarHidden = true
  }
  
  func switchExchange(to exchange: Exchange, selectedIndex: Int? = nil) {
	guard ExchangeSelectionStore.currentExchange != exchange else { return }
	// 새 거래소 탭을 구성하기 전에 이전 거래소 소켓 연결을 먼저 종료한다.
	self.mainCoordinator?.disconnectSocket()
	self.futuresCoordinator?.disconnectSocket()
	ExchangeSelectionStore.currentExchange = exchange
	if TradingRules.Futures.HistoryCheck.shouldRefresh(
	  on: .exchangeSelection,
	  selectedProduct: ExchangeSelectionStore.currentProduct
	) { FuturesHistoryCheckService.shared.refresh() }
	// 전환된 거래소의 보유 현금을 구독자에게 즉시 반영한다.
	UserDataManager.publishCurrentExchangeBalance()
	// 정보탭 CMC 캐시를 새 거래소 기준으로 갱신한다.
	AppDataManager.shared.refreshCMCData(for: exchange)
	self.configureTabs(selectedIndex: selectedIndex ?? mobitTabBarController.selectedIndex)
	tradingSelectionChangedCallBack?()
  }

  func showPushDestination(_ destination: PushNotificationDestination, exchange: Exchange?) {
    // 모달이 닫힌 시점의 거래소와 비교하고, 다른 경우 목적지 탭을 새 계좌로 구성한다.
    let showDestination: () -> Void = { [weak self] in
      guard let self else { return }
      if let exchange, exchange != ExchangeSelectionStore.currentExchange {
        self.mobitTabBarController.showPushDestination(destination) { index in
          self.switchExchange(to: exchange, selectedIndex: index)
        }
      } else {
        self.mobitTabBarController.showPushDestination(destination)
      }
    }
    if navigationController.presentedViewController != nil {
      navigationController.dismiss(animated: false, completion: showDestination)
    } else {
      showDestination()
    }
  }
  
  private func configureTabs(selectedIndex: Int) {
	mobitTabBarController.bindForegroundVerification(nil)
	futuresCoordinator = nil
	mobitTabBarController.setProduct(ExchangeSelectionStore.currentProduct)
	mobitTabBarController.setTradingChromeHidden(false)
	let newsNavigation = UINavigationController()
	let newsCoordinator = NewsCoordinator(
	  navigationController: newsNavigation,
	  dataManager: AppDataManager.shared
	)
	newsCoordinator.delegate = self
	newsCoordinator.start()
	
	let moreNavigation = UINavigationController()
	let moreCoordinator = MoreCoordinator(navigationController: moreNavigation)
	moreCoordinator.delegate = self
	moreCoordinator.start()
	
	self.newsCoordinator = newsCoordinator
	self.moreCoordinator = moreCoordinator
	let mainNavigation = UINavigationController()
	let mainCoordinator = MainCoordinator(
	  navigationController: mainNavigation,
	  dataManager: AppDataManager.shared,
      mainUseCase: launchMarkets?.exchange == ExchangeSelectionStore.currentExchange ? launchMarkets?.useCase : nil
	)
    launchMarkets = nil
	mainCoordinator.delegate = self
	self.mainCoordinator = mainCoordinator
	if ExchangeSelectionStore.currentProduct == .perpetual {
	  let futures = FuturesCoordinator()
	  futures.delegate = self
	  futures.start()
	  futuresCoordinator = futures
      mobitTabBarController.bindForegroundVerification(futures.reactor)
	  mainCoordinator.futuresReactor = futures.reactor
	  mainCoordinator.start()
	  self.investmentCoordinator = nil
	  childCoordinators = [mainCoordinator, futures, newsCoordinator, moreCoordinator]
	  mobitTabBarController.setViewControllers(
		[mainCoordinator.navigationController, futures.investmentNavigationController,
		 newsCoordinator.navigationController, moreCoordinator.navigationController], selectedIndex: selectedIndex
	  )
	  return
	}
	
	mainCoordinator.start()
	let investNavigation = UINavigationController()
	let investmentCoordinator = InvestmentCoordinator(
	  navigationController: investNavigation,
	  dataManager: AppDataManager.shared
	)
	investmentCoordinator.delegate = self
	investmentCoordinator.onEnterCryptoDetail = { [weak mainCoordinator] in
	  mainCoordinator?.disconnectSocket()
	}
	investmentCoordinator.onExitCryptoDetail = { [weak mainCoordinator] in
	  mainCoordinator?.resumeSocket()
	}
	investmentCoordinator.start()
	
	self.mainCoordinator = mainCoordinator
	self.investmentCoordinator = investmentCoordinator
	childCoordinators = [mainCoordinator, investmentCoordinator, newsCoordinator, moreCoordinator]
	self.mobitTabBarController.setViewControllers([
	  mainCoordinator.navigationController,
	  investmentCoordinator.navigationController,
	  newsCoordinator.navigationController,
	  moreCoordinator.navigationController
	], selectedIndex: selectedIndex)
	if selectedIndex == 1 {
	  // 투자내역에서 계좌를 바꿔도 메인 화면에 의존하는 현물 시세 구독을 먼저 준비한다.
	  mainCoordinator.navigationController.viewControllers.first?.loadViewIfNeeded()
	  mobitTabBarController.controlSocket(appState: .foreground)
	}
  }
}

extension AppTabBarCoordinator: MainCoordinatorDelegate {
  func mainCoordinatorDidRequestHideTabBar() {
	self.mobitTabBarController.setTradingChromeHidden(true)
  }
  
  func mainCoordinatorDidRequestShowTabBar() {
	self.mobitTabBarController.setTradingChromeHidden(false)
  }
  
  func mainCoordinatorDidRequestExchangeSwitch(to exchange: Exchange) {
	self.switchExchange(to: exchange)
  }

  func mainCoordinatorDidRequestFinishForegroundIndicator() {
    mobitTabBarController.finishForegroundIndicator()
  }
}
