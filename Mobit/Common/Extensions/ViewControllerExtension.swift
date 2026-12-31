//
//  ViewControllerExtension.swift
//  Mobit
//
//  Created by 조성재 on 11/28/25.
//

import Foundation
import UIKit
import SnapKit

extension UIViewController {
  
  func presentAverageCalcView(_ customView: UIView, animated: Bool = true) {
	// 반투명 배경 뷰 생성
	let dimView = UIView()
	dimView.backgroundColor = UIColor.black.withAlphaComponent(0.5)
	dimView.alpha = 0.0
	view.addSubview(dimView)
	
	// SnapKit을 사용한 전체 화면 레이아웃
	dimView.snp.makeConstraints { make in
	  make.edges.equalToSuperview()
	}
	
	// 키보드 위 공간이 짧으면 중앙 배치된 계산기 전체를 스크롤한다.
	let scrollView = UIScrollView()
	scrollView.contentInsetAdjustmentBehavior = .never
	dimView.addSubview(scrollView)
	scrollView.addSubview(customView)
	scrollView.snp.makeConstraints { make in
	  make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
	  make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
	}
	scrollView.contentLayoutGuide.snp.makeConstraints { make in
	  make.width.equalTo(scrollView.frameLayoutGuide)
	  make.height.greaterThanOrEqualTo(scrollView.frameLayoutGuide)
	  make.height.equalTo(scrollView.frameLayoutGuide).priority(249)
	}
	customView.snp.makeConstraints { make in
	  make.center.equalTo(scrollView.contentLayoutGuide)
	  make.width.equalTo(scrollView.frameLayoutGuide).multipliedBy(0.85)
	  make.top.greaterThanOrEqualTo(scrollView.contentLayoutGuide).offset(MobitLayout.itemSpacing)
	}

	// 애니메이션
	if animated {
	  customView.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
	  UIView.animate(withDuration: 0.3,
					 delay: 0,
					 usingSpringWithDamping: 0.7,
					 initialSpringVelocity: 0.5,
					 options: .curveEaseInOut) {
		dimView.alpha = 1.0
		customView.transform = .identity
	  }
	} else {
	  dimView.alpha = 1.0
	}
	
	// 닫기 콜백 연결
	if let tradeView = customView as? TradeAverageCalcView {
	  tradeView.onClose = { [weak self, weak dimView] in
		guard let dimView else { return }
		self?.dismissCustomAlertView(dimView)
	  }
	}
  }

  private func dismissCustomAlertView(_ dimView: UIView) {
	UIView.animate(withDuration: 0.2, animations: {
	  dimView.alpha = 0.0
	}) { _ in
	  dimView.removeFromSuperview()
	}
  }
}
