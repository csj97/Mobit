//
//  CustomWindow.swift
//  Mobit
//
//  Created by 조성재 on 4/10/25.
//

import Foundation
import UIKit

enum AppState {
  case foreground, background
}

class CustomWindow: UIWindow {
  // 창을 다른 씬에 연결할 때 이전 씬의 글자 크기 구독을 해제한다.
  private var removeContentSizeObservation: (() -> Void)?
  // iOS 16의 모달은 창과 별도 trait을 받아 표시 중인 모달만 약하게 참조한다.
  private let legacyPresentations = NSHashTable<UIPresentationController>.weakObjects()

  override var windowScene: UIWindowScene? {
    didSet {
      guard oldValue !== windowScene else { return }
      removeContentSizeObservation?()
      removeContentSizeObservation = nil
      if #available(iOS 17.0, *), let windowScene {
        updateContentSize(from: windowScene)
        // 실제 시스템 설정은 글자 크기를 제한한 창의 상위 씬에서 관찰한다.
        let registration = windowScene.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (scene: UIWindowScene, _) in
          self?.updateContentSize(from: scene)
        }
        removeContentSizeObservation = { [weak windowScene] in
          windowScene?.unregisterForTraitChanges(registration)
        }
      }
    }
  }

  override var rootViewController: UIViewController? {
    didSet {
      if #unavailable(iOS 17.0) {
        rootViewController?.view.maximumContentSizeCategory = .large
        updateLegacyContentSize()
      }
    }
  }

  deinit {
    removeContentSizeObservation?()
  }

  override init(frame: CGRect) {
	super.init(frame: frame)
	tintColor = .mobitColors(.accentPrimary)
	
	setupObservers()
  }
  
  required init?(coder: NSCoder) {
	super.init(coder: coder)
	tintColor = .mobitColors(.accentPrimary)
	
	setupObservers()
  }
  
  /// [Background & Foreground] Observers
  private func setupObservers() {
	NotificationCenter.default.addObserver(
	  self,
	  selector: #selector(mobitDidBecomeActive),
	  name: UIApplication.didBecomeActiveNotification,
	  object: nil
	)
	NotificationCenter.default.addObserver(
	  self,
	  selector: #selector(mobitWillResignActive),
	  name: UIApplication.willResignActiveNotification,
	  object: nil
	)
  }

  @available(iOS 17.0, *)
  private func updateContentSize(from scene: UIWindowScene) {
    traitOverrides.preferredContentSizeCategory = min(.large, scene.traitCollection.preferredContentSizeCategory)
  }

  override func didAddSubview(_ subview: UIView) {
    super.didAddSubview(subview)
    if #unavailable(iOS 17.0) {
      // 청산 안내처럼 컨트롤러를 거치지 않고 창에 직접 추가되는 뷰도 포함한다.
      subview.maximumContentSizeCategory = .large
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if #unavailable(iOS 17.0),
       previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
      updateLegacyContentSize()
    }
  }

  func registerLegacyPresentation(_ controller: UIViewController) {
    guard #unavailable(iOS 17.0), let presentation = controller.presentationController,
          !legacyPresentations.contains(presentation) else { return }
    legacyPresentations.add(presentation)
    presentation.overrideTraitCollection = legacyContentSizeOverride
  }

  func updateLegacyContentSize() {
    guard #unavailable(iOS 17.0) else { return }
    // 기본보다 작은 설정에는 UIKit의 원래 값을 전달한다.
    let override = legacyContentSizeOverride
    if let rootViewController {
      for child in rootViewController.children {
        rootViewController.setOverrideTraitCollection(override, forChild: child)
      }
    }
    for presentation in legacyPresentations.allObjects {
      presentation.overrideTraitCollection = override
    }
  }

  // iOS 16에서는 자식 컨트롤러와 프레젠테이션의 글자 크기만 재정의한다.
  private var legacyContentSizeOverride: UITraitCollection? {
    traitCollection.preferredContentSizeCategory > .large ? UITraitCollection(preferredContentSizeCategory: .large) : nil
  }
  
  // 앱이 Foreground로 돌아올 때
  @objc private func mobitDidBecomeActive() {
	DispatchQueue.main.async {
	  guard let controllable = self.prepareSocketControllableController(appState: .foreground) else { return }
	  controllable.resumeSocket()
	}
	//	getVisibleController()?.resumeSocket()
  }
  
  // 앱이 백그라운드로 전환될 때
  @objc private func mobitWillResignActive() {
	DispatchQueue.main.async {
	  guard let controllableVC = self.prepareSocketControllableController(appState: .background) else { return }
	  controllableVC.pauseSocket()
	}
	//	getVisibleController()?.pauseSocket()
  }
  
  private func getVisibleController(from vc: UIViewController?) -> UIViewController? {
	if let nav = vc as? UINavigationController {
	  return getVisibleController(from: nav.visibleViewController)
	} else if let tab = vc as? UITabBarController {
	  return getVisibleController(from: tab.selectedViewController)
	} else if let presented = vc?.presentedViewController {
	  return getVisibleController(from: presented)
	} else {
	  return vc
	}
  }
  
  // 현재 화면의 소켓 제어 대상을 찾고 탭 화면은 소켓 상태도 반영한다.
  private func prepareSocketControllableController(appState: AppState) -> SocketControllable? {
	guard let rootVC = UIApplication.shared.connectedScenes
	  .compactMap({ $0 as? UIWindowScene })
	  .flatMap({ $0.windows })
	  .first(where: { $0.isKeyWindow })?.rootViewController else {
	  return nil
	}
	
	let visibleVC = getVisibleController(from: rootVC)
	
	if let vc = visibleVC as? MobitTabBarViewController {
	  vc.controlSocket(appState: appState)
	  return nil
	}
	
	return visibleVC as? SocketControllable
  }
}
