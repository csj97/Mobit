//
//  ViewRule.swift
//  Mobit
//
//  Created by 조성재 on 2/5/25.
//

import Foundation

enum MobitLayout {
  // 한 그룹의 인접한 항목 사이에 둔다.
  static let itemSpacing: CGFloat = 8
  // 화면과 카드 안쪽의 기본 여백이다.
  static let contentInset: CGFloat = 16
  // 서로 다른 정보 그룹을 구분한다.
  static let sectionSpacing: CGFloat = 24
  // 아이콘 크기와 별도로 확보하는 터치 영역이다.
  static let minimumTouchSize: CGFloat = 44
  // 주문 등 주요 동작 버튼의 최소 높이다.
  static let primaryButtonHeight: CGFloat = 48
  // 설정 시트가 축소 표시될 때도 닫기 영역을 44pt 이상 유지한다.
  static let settingsCloseSize: CGFloat = 48
}

@objc protocol ViewRule {
  @objc optional func setUI()
  @objc optional func setData()
}
