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
    view.backgroundColor = sheetColor("#FFFFFF", "#1E222B")
    // 가로 화면이나 큰 글자에서도 마지막 선택지까지 접근할 수 있게 한다.
    let scroll = UIScrollView()
    view.addSubview(scroll)
    scroll.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
    content.axis = .vertical
    content.isLayoutMarginsRelativeArrangement = true
    content.directionalLayoutMargins = .init(top: 26, leading: 20, bottom: 6, trailing: 20)
    scroll.addSubview(content)
    content.snp.makeConstraints {
      $0.edges.equalTo(scroll.contentLayoutGuide)
      $0.width.equalTo(scroll.frameLayoutGuide)
    }

    // 제목이 길어져도 닫기 버튼의 터치 영역을 유지한다.
    let title = UILabel()
    title.text = FuturesText.text("chart_provider_title")
    title.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 18, weight: .bold))
    title.textColor = sheetColor("#111827", "#F3F4F6")
    title.numberOfLines = 0
    title.adjustsFontForContentSizeCategory = true
    title.accessibilityTraits = .header
    // 스와이프가 어려운 사용자도 선택을 바꾸지 않고 닫을 수 있다.
    let close = UIButton(type: .system)
    close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14)), for: .normal)
    close.tintColor = sheetColor("#64748B", "#9CA3AF")
    close.contentHorizontalAlignment = .trailing
    close.accessibilityLabel = FuturesText.text("settings_close")
    close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
    close.snp.makeConstraints { $0.size.equalTo(44) }
    // 제목과 닫기 버튼을 한 행에 표시한다.
    let header = UIStackView(arrangedSubviews: [title, close])
    header.alignment = .center
    content.addArrangedSubview(header)
    content.setCustomSpacing(2, after: header)

    for provider in Provider.allCases {
      // 마지막 항목과 저장 안내 사이에는 여백을 더 둔다.
      let button = makeButton(for: provider)
      content.addArrangedSubview(button)
      // 행과 안내 영역의 구분선을 같은 폭으로 맞춘다.
      let divider = UIView()
      divider.backgroundColor = sheetColor("#EEF2F6", "#262A34")
      divider.snp.makeConstraints { $0.height.equalTo(1) }
      content.addArrangedSubview(divider)
      if provider == Provider.allCases.last {
        content.setCustomSpacing(12, after: button)
        content.setCustomSpacing(12, after: divider)
      }
    }
    // 차트 변경 후에도 이전 작도가 사라지지 않는다는 점을 안내한다.
    let note = UILabel()
    note.font = .preferredFont(forTextStyle: .caption1)
    note.adjustsFontForContentSizeCategory = true
    note.numberOfLines = 0
    note.textColor = sheetColor("#94A3B8", "#6B7280")
    note.text = FuturesText.text("chart_storage_note")
    content.addArrangedSubview(note)
  }

  private func sheetColor(_ light: String, _ dark: String) -> UIColor {
    UIColor { traits in UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light) }
  }

  private func makeButton(for provider: Provider) -> UIButton {
    // 선택한 차트의 이름과 체크 표시만 강조한다.
    let current = provider == selected
    // 차트 이름은 설명보다 한 단계 크게 표시한다.
    var title = AttributedString(provider.title)
    title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .bold))
    // 부제는 선택 상태와 무관하게 동일한 대비로 보여준다.
    var detail = AttributedString(FuturesText.text("chart_detail_" + provider.rawValue))
    detail.font = .preferredFont(forTextStyle: .footnote)
    detail.foregroundColor = sheetColor("#64748B", "#9CA3AF")
    // 행 전체를 하나의 접근성 버튼으로 제공한다.
    var config = UIButton.Configuration.plain()
    config.attributedTitle = title
    config.attributedSubtitle = detail
    config.titleAlignment = .leading
    config.titleLineBreakMode = .byWordWrapping
    config.subtitleLineBreakMode = .byWordWrapping
    config.titlePadding = 4
    config.baseForegroundColor = current ? sheetColor("#124170", "#60A5FA") : sheetColor("#111827", "#F9FAFB")
    config.contentInsets = .init(top: 15, leading: 0, bottom: 15, trailing: 0)
    if current {
      config.imagePlacement = .trailing
      config.imagePadding = 16
      config.image = UIImage(systemName: "checkmark")
      config.preferredSymbolConfigurationForImage = .init(pointSize: 16, weight: .semibold)
    }

    // 같은 항목을 다시 선택해도 웹뷰를 다시 로드하지 않는다.
    let button = UIButton(configuration: config)
    button.contentHorizontalAlignment = current ? .fill : .leading
    button.titleLabel?.adjustsFontForContentSizeCategory = true
    button.subtitleLabel?.adjustsFontForContentSizeCategory = true
    button.accessibilityIdentifier = "chart.provider." + provider.rawValue
    button.accessibilityLabel = String(title.characters)
    button.accessibilityValue = String(detail.characters)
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
