import UIKit
import SnapKit

extension UserDataManager.TradingViewChartSettings.Provider {
  // 툴바와 선택 시트는 같은 표시 이름을 사용한다.
  var title: String { FuturesText.text("chart_provider_" + rawValue) }
}

final class TradeChartProviderViewController: UIViewController {
  typealias Provider = UserDataManager.TradingViewChartSettings.Provider
  // 열려 있는 차트에만 선택 표시를 붙인다.
  private let selected: Provider
  // 시트를 닫기 전에 선택한 차트를 원래 화면에 전달한다.
  private let callBack: (Provider) -> Void
  // 회전이나 글자 크기 변경 시 내용에 맞춰 높이를 조절한다.
  private let content = UIStackView()

  init(selected: Provider, callBack: @escaping (Provider) -> Void) {
    self.selected = selected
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
    // 가로 화면이나 큰 글자에서도 마지막 선택지까지 접근할 수 있게 한다.
    let scroll = UIScrollView()
    view.addSubview(scroll)
    scroll.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
    content.axis = .vertical
    content.spacing = 6
    content.isLayoutMarginsRelativeArrangement = true
    content.directionalLayoutMargins = .init(top: 20, leading: 20, bottom: 12, trailing: 20)
    scroll.addSubview(content)
    content.snp.makeConstraints {
      $0.edges.equalTo(scroll.contentLayoutGuide)
      $0.width.equalTo(scroll.frameLayoutGuide)
    }

    // 제목이 길어져도 닫기 버튼의 터치 영역을 유지한다.
    let title = makeLabel(
      FuturesText.text("chart_provider_title"),
      style: .title3,
      weight: .bold,
      color: .mobitColors(.tradeTextPrimary)
    )
    title.accessibilityTraits = .header
    title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    // 스와이프가 어려운 사용자도 선택을 바꾸지 않고 닫을 수 있다.
    let close = UIButton(type: .system)
    close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
    close.tintColor = .mobitColors(.tradeTextSecondary)
    close.contentHorizontalAlignment = .trailing
    close.accessibilityLabel = FuturesText.text("settings_close")
    close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
    close.snp.makeConstraints { $0.size.equalTo(44) }
    // 저장 범위 안내는 차트 종류와 관계없이 제목 옆에서 연다.
    let header = UIStackView(arrangedSubviews: [title, makeStorageHelpButton(), UIView(), close])
    header.alignment = .center
    content.addArrangedSubview(header)
    content.setCustomSpacing(16, after: header)

    addSection("chart_group_local", providers: [.funnest, .klineChart])
    // 같은 기능을 지원하는 차트끼리는 여백으로, 외부 차트와는 선으로 구분한다.
    let divider = UIView()
    divider.backgroundColor = .mobitColors(.tradeSeparator)
    divider.snp.makeConstraints { $0.height.equalTo(1 / max(1, traitCollection.displayScale)) }
    content.addArrangedSubview(divider)
    content.setCustomSpacing(20, after: divider)
    addSection("chart_group_external", providers: [.tradingView])
  }

  private func addSection(_ titleKey: String, providers: [Provider]) {
    // 직접 항목을 탐색할 때도 같은 그룹 이름을 읽어 준다.
    let group = FuturesText.text(titleKey)
    // 거래 표시와 자동 저장 여부는 그룹마다 한 번만 안내한다.
    let heading = makeLabel(
      group,
      style: .footnote,
      weight: .medium,
      color: .mobitColors(.tradeTextSecondary)
    )
    heading.accessibilityTraits = .header
    content.addArrangedSubview(heading)
    content.setCustomSpacing(4, after: heading)
    for provider in providers {
      content.addArrangedSubview(makeButton(for: provider, group: group))
    }
  }

  private func makeStorageHelpButton() -> UIButton {
    // 작은 아이콘도 닫기 버튼과 같은 터치 영역을 확보한다.
    let button = UIButton(type: .system)
    button.setImage(
      UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)),
      for: .normal
    )
    button.tintColor = .mobitColors(.tradeTextSecondary)
    button.accessibilityIdentifier = "chart.storageHelp"
    button.accessibilityLabel = FuturesText.text("chart_settings_info_title")
    button.snp.makeConstraints { $0.size.equalTo(44) }
    button.addAction(UIAction { [weak self] _ in
      self?.show(
        alertType: .onlyConfirm,
        title: FuturesText.text("chart_settings_info_title"),
        content: FuturesText.text("chart_settings_info_message"),
        callBack: nil
      )
    }, for: .touchUpInside)
    return button
  }

  private func makeLabel(
    _ text: String,
    style: UIFont.TextStyle,
    weight: UIFont.Weight = .regular,
    color: UIColor
  ) -> UILabel {
    // 글자 크기를 확대해도 제목과 설명이 줄바꿈되도록 한다.
    let label = UILabel()
    label.text = text
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
    label.textColor = color
    // 기본 크기를 기준으로 한 번만 확대 배율을 적용한다.
    let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: .init(preferredContentSizeCategory: .large)).pointSize
    label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    return label
  }

  private func makeButton(for provider: Provider, group: String) -> UIButton {
    // 추천과 현재 선택은 별개로 표시한다.
    let current = provider == selected
    // 추천 문구와 차트 이름은 선택이 바뀌어도 같은 자리에 둔다.
    let title = makeLabel(
      provider.title,
      style: .callout,
      weight: .semibold,
      color: .mobitColors(.tradeTextPrimary)
    )
    title.setContentCompressionResistancePriority(.init(751), for: .horizontal)
    title.lineBreakMode = .byCharWrapping
    // 이름이 짧아도 추천 문구가 바로 옆에 붙도록 한다.
    let heading = UIStackView(arrangedSubviews: [title])
    heading.alignment = .center
    heading.spacing = 8
    // 추천은 현재 선택과 구분해 보조 문구로만 표시한다.
    let recommendation = provider == .funnest ? FuturesText.text("settings_palette_recommended") : nil
    if let recommendation {
      heading.addArrangedSubview(makeLabel(
        recommendation,
        style: .caption1,
        weight: .medium,
        color: .mobitColors(.tradeTextSecondary)
      ))
    }
    heading.addArrangedSubview(UIView())
    // 차트별로 선택에 필요한 차이만 한 줄씩 안내한다.
    let detail = makeLabel(
      FuturesText.text("chart_detail_" + provider.rawValue),
      style: .subheadline,
      color: .mobitColors(.tradeTextSecondary)
    )
    // 선택을 바꿔도 설명의 줄바꿈 위치를 유지한다.
    let labels = UIStackView(arrangedSubviews: [heading, detail])
    labels.axis = .vertical
    labels.spacing = 4
    // 선택 표시를 이름과 설명의 가운데에 맞춘다.
    let check = UIImageView(image: UIImage(systemName: "checkmark"))
    check.preferredSymbolConfiguration = .init(pointSize: 17, weight: .semibold)
    check.tintColor = .mobitColors(.accentPrimary)
    check.alpha = current ? 1 : 0
    check.setContentCompressionResistancePriority(.required, for: .horizontal)
    check.setContentHuggingPriority(.required, for: .horizontal)
    // 모든 행에서 체크 표시 영역까지 탭할 수 있다.
    let stack = UIStackView(arrangedSubviews: [labels, check])
    stack.alignment = .center
    stack.spacing = 12
    stack.isUserInteractionEnabled = false
    // 행 전체를 하나의 접근성 버튼으로 제공한다.
    let button = UIButton(type: .custom)
    button.addSubview(stack)
    stack.snp.makeConstraints {
      $0.leading.trailing.equalToSuperview()
      $0.top.bottom.equalToSuperview().inset(13)
    }
    button.configurationUpdateHandler = { button in button.alpha = button.isHighlighted ? 0.6 : 1 }
    button.accessibilityIdentifier = "chart.provider." + provider.rawValue
    button.accessibilityLabel = [provider.title, recommendation].compactMap { $0 }.joined(separator: ", ")
    button.accessibilityValue = [group, detail.text].compactMap { $0 }.joined(separator: ". ")
    if current { button.accessibilityTraits.insert(.selected) }
    button.addAction(UIAction { [weak self] _ in
      guard let self, !self.isBeingDismissed else { return }
      self.callBack(provider)
      self.dismiss(animated: true)
    }, for: .touchUpInside)
    return button
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    prepareSheet(for: view.safeAreaLayoutGuide.layoutFrame.width)
  }

  func prepareSheet(for width: CGFloat) {
    guard width > 0 else { return }
    loadViewIfNeeded()
    // 실제 시트 폭에 맞춰 다국어 설명의 줄바꿈을 반영한다.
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
