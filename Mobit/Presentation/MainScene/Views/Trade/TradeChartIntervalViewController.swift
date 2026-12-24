import UIKit
import SnapKit

final class TradeChartIntervalViewController: UIViewController {
  // 편집만 완료했을 때 기존 차트의 주기를 유지한다.
  private let interval: TradeChartInterval
  // 시트를 닫아 취소할 수 있도록 바로가기 순서를 임시로 보관한다.
  private var favorites: [TradeChartInterval]
  // 편집 중 교체할 바로가기 위치이며 일반 선택 모드에서는 nil이다.
  private var editingIndex: Int?
  // 간격을 선택하거나 편집을 완료할 때만 원래 차트에 반영한다.
  private let callBack: (TradeChartInterval, [TradeChartInterval]) -> Void
  // 작은 화면에서는 같은 콘텐츠를 스크롤해서 볼 수 있게 한다.
  private let content = UIStackView()
  // 제목과 힌트가 바뀌어도 같은 버튼에서 편집을 완료할 수 있다.
  private let editButton = UIButton(type: .system)
  // 편집을 취소하면 원래 차트의 설정을 그대로 사용한다.
  private let cancelButton = UIButton(type: .system)
  // 교체와 순서 바꾸기를 편집 중에만 설명한다.
  private let hint = UILabel()
  // 첫 행의 선택 위치와 전체 목록의 현재 간격을 구분한다.
  private var favoriteButtons: [UIButton] = []
  // 선택한 간격과 바로가기 포함 여부를 표시한다.
  private var intervalButtons: [UIButton] = []

  init(
    interval: TradeChartInterval,
    preferredIntervals: [TradeChartInterval],
    callBack: @escaping (TradeChartInterval, [TradeChartInterval]) -> Void
  ) {
    self.interval = interval
    self.favorites = preferredIntervals
    self.callBack = callBack
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    sheetPresentationController?.prefersGrabberVisible = true
    sheetPresentationController?.preferredCornerRadius = 24
    sheetPresentationController?.prefersEdgeAttachedInCompactHeight = true
    sheetPresentationController?.detents = [
      .custom { [weak self] context in
        min(self?.preferredContentSize.height ?? context.maximumDetentValue, context.maximumDetentValue)
      }
    ]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { return nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .mobitColors(.backgroundPrimary)
    // 가로 화면에서도 마지막 행까지 접근할 수 있게 시트 높이를 제한한다.
    let scroll = UIScrollView()
    view.addSubview(scroll)
    scroll.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
    content.axis = .vertical
    content.spacing = 10
    content.isLayoutMarginsRelativeArrangement = true
    content.directionalLayoutMargins = .init(top: 24, leading: 20, bottom: 20, trailing: 20)
    scroll.addSubview(content)
    content.snp.makeConstraints {
      $0.edges.equalTo(scroll.contentLayoutGuide)
      $0.width.equalTo(scroll.frameLayoutGuide)
    }

    cancelButton.accessibilityIdentifier = "chart.intervals.cancel"
    cancelButton.setTitle(FuturesText.text("common_cancel"), for: .normal)
    cancelButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
    editButton.accessibilityIdentifier = "chart.intervals.edit"
    editButton.addTarget(self, action: #selector(toggleEditing), for: .touchUpInside)
    addHeading("chart_interval_favorites", button: cancelButton)
    favoriteButtons = addGrid(favorites, isFavorite: true)
    hint.text = FuturesText.text("chart_interval_hint")
    hint.font = .preferredFont(forTextStyle: .footnote)
    hint.adjustsFontForContentSizeCategory = true
    hint.textColor = .mobitColors(.tradeTextSecondary)
    hint.numberOfLines = 0
    content.addArrangedSubview(hint)
    addHeading("chart_interval_all", button: editButton)
    intervalButtons = addGrid(TradeChartInterval.allCases, isFavorite: false)
    updateSelection()
  }

  private func addHeading(_ key: String, button: UIButton) {
    // 긴 제목은 줄을 바꿔 옆 버튼의 터치 영역을 유지한다.
    let label = UILabel()
    label.text = FuturesText.text(key)
    label.textColor = .mobitColors(.tradeTextPrimary)
    label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .bold))
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.accessibilityTraits.insert(.header)
    button.contentHorizontalAlignment = .trailing
    button.setContentCompressionResistancePriority(.init(751), for: .horizontal)
    button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    button.snp.makeConstraints { $0.size.greaterThanOrEqualTo(44).priority(999) }
    // 제목과 편집 동작을 같은 행에 정렬한다.
    let row = UIStackView(arrangedSubviews: [label, button])
    row.alignment = .center
    row.spacing = 8
    row.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
    content.addArrangedSubview(row)
  }

  private func addGrid(_ intervals: [TradeChartInterval], isFavorite: Bool) -> [UIButton] {
    // 마지막 행은 빈 칸을 남겨 바로가기와 같은 열 너비를 유지한다.
    var buttons: [UIButton] = []
    for start in stride(from: 0, to: intervals.count, by: favorites.count) {
      // 각 행은 네 개의 동일한 너비로 정렬한다.
      let row = UIStackView()
      row.distribution = .fillEqually
      row.spacing = 8
      content.addArrangedSubview(row)
      for index in start..<(start + favorites.count) {
        guard intervals.indices.contains(index) else {
          row.addArrangedSubview(UIView())
          continue
        }
        // 각 행의 위치와 무관하게 원래 간격 또는 바로가기 순서로 처리한다.
        let button = UIButton(type: .custom)
        button.tag = index
        button.accessibilityIdentifier = isFavorite ? "chart.favorite.\(index)" : "chart.interval.\(intervals[index].rawValue)"
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(.mobitColors(.tradeTextPrimary), for: .normal)
        button.layer.cornerRadius = 12
        button.layer.cornerCurve = .continuous
        button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        button.addTarget(self, action: isFavorite ? #selector(tapFavorite(_:)) : #selector(tapInterval(_:)), for: .touchUpInside)
        buttons.append(button)
        row.addArrangedSubview(button)
      }
    }
    return buttons
  }

  private func updateSelection() {
    // 편집 중에는 선택한 위치와 그 위치에 들어 있는 간격을 함께 강조한다.
    let selected = editingIndex.map { favorites[$0] } ?? interval
    hint.isHidden = editingIndex == nil
    cancelButton.isHidden = editingIndex == nil
    // 편집 진입 시에만 연필을 함께 표시한다.
    var action = UIButton.Configuration.plain()
    action.title = FuturesText.text(editingIndex == nil ? "chart_interval_edit" : "chart_interval_done")
    action.image = editingIndex == nil ? UIImage(systemName: "pencil") : nil
    action.imagePlacement = .trailing
    action.imagePadding = 4
    action.contentInsets = .zero
    editButton.configuration = action
    for (button, item) in zip(favoriteButtons, favorites) {
      configure(button, item: item, selected: item == selected)
    }
    for (button, item) in zip(intervalButtons, TradeChartInterval.allCases) {
      configure(button, item: item, selected: item == selected)
    }
  }

  private func configure(_ button: UIButton, item: TradeChartInterval, selected: Bool) {
    button.setTitle(item.title, for: .normal)
    button.isSelected = selected
    button.backgroundColor = selected && editingIndex != nil ? .mobitColors(.segmentSelected) : .tertiarySystemFill
    button.layer.borderWidth = selected ? 1.5 : 0
    button.layer.borderColor = UIColor.mobitColors(.tradeTextPrimary).resolvedColor(with: traitCollection).cgColor
  }

  @objc private func tapFavorite(_ sender: UIButton) {
    guard editingIndex != nil else { return finish(favorites[sender.tag]) }
    editingIndex = sender.tag
    updateSelection()
  }

  @objc private func tapInterval(_ sender: UIButton) {
    // 이미 등록된 간격이면 두 자리를 교환해 중복을 막는다.
    let item = TradeChartInterval.allCases[sender.tag]
    guard let editingIndex else { return finish(item) }
    if let previous = favorites.firstIndex(of: item) {
      favorites.swapAt(previous, editingIndex)
    } else {
      favorites[editingIndex] = item
    }
    updateSelection()
  }

  @objc private func toggleEditing() {
    guard editingIndex == nil else { return finish(interval) }
    editingIndex = favorites.firstIndex(of: interval) ?? 0
    updateSelection()
    sheetPresentationController?.animateChanges {
      self.prepareSheet(for: self.view.safeAreaLayoutGuide.layoutFrame.width)
    }
  }

  @objc private func cancel() { dismiss(animated: true) }

  private func finish(_ selected: TradeChartInterval) {
    guard !isBeingDismissed else { return }
    callBack(selected, favorites)
    dismiss(animated: true)
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { updateSelection() }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    prepareSheet(for: view.safeAreaLayoutGuide.layoutFrame.width)
  }

  func prepareSheet(for width: CGFloat) {
    guard width > 0 else { return }
    loadViewIfNeeded()
    // 편집 안내와 언어, 회전에 따라 실제 콘텐츠에 맞게 시트 높이를 조절한다.
    let size = content.systemLayoutSizeFitting(
      CGSize(width: width, height: 0),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    guard preferredContentSize != size else { return }
    preferredContentSize = size
    sheetPresentationController?.invalidateDetents()
  }
}
