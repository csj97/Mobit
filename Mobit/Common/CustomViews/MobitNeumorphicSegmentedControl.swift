//
//  MobitNeumorphicSegmentedControl.swift
//  Mobit
//
//  Created by 조성재 on 7/16/25.
//

import UIKit
import SnapKit

final class MobitNeumorphicSegmentedControl: UIView {
  public var onSegmentChanged: ((Int) -> Void)?
  public var segments: [String] = [] {
    didSet {
      // 트레이딩 탭은 제목 순서와 선택 인덱스가 같다.
      let tabs = segments.enumerated().map { index, title in
        // 기존 주문·차트·정보 콜백에 전달할 버튼이다.
        let button = UIButton(type: .custom)
        button.setTitle(title, for: .normal)
        button.tag = index
        button.addTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
        return button
      }
      setButtons(tabs)
    }
  }

  public var selectedIndex: Int = 0 {
    didSet {
      guard oldValue != selectedIndex else { return }
      updateSelection(animated: true)
    }
  }

  private let stackView = UIStackView()
  private var buttons: [UIButton] = []
  // 탭이 바뀌면 같은 밑줄을 새 제목의 중앙으로 이동한다.
  private let underline = UIView()
  // 밑줄이 제목 양쪽으로 조금씩 더 나오도록 한다.
  private let underlinePadding: CGFloat = 6
  // 탭 사이 세로선도 상단 구분선의 두께와 불투명도를 따른다.
  private let topDivider = DividerLineView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupBaseStyle()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    setupBaseStyle()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard let window else { return }
    topDivider.snp.updateConstraints { $0.height.equalTo(1 / window.screen.scale) }
  }

  private func setupBaseStyle() {
    backgroundColor = .mobitColors(.backgroundPrimary)
    stackView.axis = .horizontal
    stackView.distribution = .fillEqually
    addSubview(stackView)
    stackView.snp.makeConstraints { $0.edges.equalToSuperview() }

    for edge in [NSLayoutConstraint.Attribute.top, .bottom] {
      // 경계선이 탭의 터치 범위와 높이를 바꾸지 않게 겹쳐 둔다.
      let line = edge == .top ? topDivider : DividerLineView()
      line.alpha = edge == .top ? 0.7 : 1
      line.isUserInteractionEnabled = false
      addSubview(line)
      line.snp.makeConstraints { make in
        make.horizontalEdges.equalToSuperview()
        make.height.equalTo(0.5)
        if edge == .top {
          make.top.equalToSuperview()
        } else {
          make.bottom.equalToSuperview()
        }
      }
    }

    underline.backgroundColor = .mobitColors(.accentPrimary)
    underline.isUserInteractionEnabled = false
    underline.accessibilityIdentifier = "tabs.underline"
    addSubview(underline)
  }

  func setButtons(_ tabs: [UIButton]) {
    stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
    buttons = tabs
    for (index, button) in tabs.enumerated() {
      button.setTitleColor(.mobitColors(.textSecondary), for: .normal)
      button.setTitleColor(.mobitColors(.accentPrimary), for: .selected)
      stackView.addArrangedSubview(button)
      guard index > 0 else { continue }
      // 버튼 너비는 유지하고 경계에만 짧은 세로선을 그린다.
      let separator = DividerLineView()
      separator.alpha = topDivider.alpha
      separator.isUserInteractionEnabled = false
      button.addSubview(separator)
      separator.snp.makeConstraints { make in
        make.leading.centerY.equalToSuperview()
        make.width.equalTo(topDivider.snp.height)
        make.height.equalTo(16)
      }
    }
    updateSelection(animated: false)
  }

  func selectButton(withTag tag: Int) {
    // BTC마켓이 없는 선물에서는 즐겨찾기 태그와 탭 위치가 다르다.
    guard let index = buttons.firstIndex(where: { $0.tag == tag }) else { return }
    selectedIndex = index
  }

  @objc private func buttonTapped(_ sender: UIButton) {
    selectedIndex = sender.tag
    onSegmentChanged?(selectedIndex)
  }

  private func updateSelection(animated: Bool) {
    guard buttons.indices.contains(selectedIndex) else { return }
    for (index, button) in buttons.enumerated() {
      button.isSelected = index == selectedIndex
      button.titleLabel?.font = button.isSelected
        ? .systemFont(ofSize: 16, weight: .bold)
        : .systemFont(ofSize: 15, weight: .medium)
    }

    // 선택된 글꼴이 적용된 제목을 기준으로 밑줄 길이를 정한다.
    let selectedButton = buttons[selectedIndex]
    underline.snp.remakeConstraints { make in
      make.centerX.equalTo(selectedButton)
      // 좁은 탭에서는 제목 여백보다 버튼 경계를 우선한다.
      make.width.lessThanOrEqualTo(selectedButton)
      make.width.equalTo(selectedButton.intrinsicContentSize.width + 2 * underlinePadding).priority(999)
      make.bottom.equalToSuperview()
      make.height.equalTo(3)
    }
    guard window != nil, underline.bounds.width > 0 else { return }
    guard animated, !UIAccessibility.isReduceMotionEnabled else {
      UIView.performWithoutAnimation { self.layoutIfNeeded() }
      return
    }
    UIView.animate(
      withDuration: 0.24,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]
    ) {
      self.layoutIfNeeded()
    }
  }
}
