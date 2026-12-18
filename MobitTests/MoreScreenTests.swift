import XCTest
import GoogleMobileAds
import UIKit
import Security
import UserNotifications
import RxSwift
import WebKit
@testable import Mobit

final class MoreScreenTests: XCTestCase {
  @MainActor
  func testMoreLicensesOpensBundledNoticesAndExpandsCopyright() async throws {
    // 실제 XIB의 메뉴를 눌러 오프라인 문서를 확인한다.
    let controller = MoreViewController(accountsUseCase: fixture(), loadBannerAd: { _ in })
    // 모달을 표시할 더보기 화면의 창이다.
    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 사용자가 누르는 메뉴와 표시된 문서를 연결한다.
    let button = try XCTUnwrap(find(controller.view, "more.licenses") as? UIButton)
    button.sendActions(for: .touchUpInside)
    // 원문을 읽은 뒤 접근 가능한 닫기 버튼도 제공해야 한다.
    let reader = try XCTUnwrap((controller.presentedViewController as? UINavigationController)?.topViewController)
    XCTAssertNotNil(reader.navigationItem.rightBarButtonItem)
    // 실제 번들에서 문서 로딩이 끝난 뒤 펼침 동작을 검증한다.
    let webView = try XCTUnwrap(reader.view as? WKWebView)
    // 웹 콘텐츠 프로세스가 시작되는 동안 메인 스레드를 비워 둔다.
    let deadline = Date().addingTimeInterval(20)
    while (webView.url == nil || webView.isLoading) && Date() < deadline {
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    XCTAssertEqual(webView.url?.lastPathComponent, "OpenSourceNotices.html")
    // 간접 의존성은 해당 라이브러리 안에서만 찾아볼 수 있어야 한다.
    let expanded = try await webView.evaluateJavaScript("""
      const groups = [...document.querySelectorAll('main > details')];
      const group = name => groups.find(item => item.firstElementChild.textContent === name);
      const nestedOnly = (parent, dependency) =>
        !groups.some(item => item.firstElementChild.textContent.startsWith(dependency)) &&
        [...group(parent).querySelectorAll('details > summary')].some(item => item.textContent.startsWith(dependency));
      const chart = group('KLineChart Pro');
      chart.firstElementChild.click();
      const engine = [...chart.querySelectorAll('details')].find(item => /^KLineChart [0-9]/.test(item.firstElementChild.textContent));
      engine.firstElementChild.click();
      chart.open && engine.open && engine.querySelector('pre').innerText.includes('Copyright (c) 2019 lihu') &&
        nestedOnly('KLineChart Pro', 'Lodash') && nestedOnly('ReactorKit', 'WeakMapTable') &&
        ['LevelDB', 'nanopb', 'Firebase Shared Swift', 'IsAppEncrypted'].every(
          dependency => nestedOnly('Firebase', dependency)
        )
      """)
    XCTAssertEqual(expanded as? Bool, true)
  }

  func testHoldingAlertAuthRefreshAndRPCUseSameInstallationAfterRelaunch() async throws {
    // 실서버와 실기기 토큰을 사용하지 않고 가입·갱신·재실행을 확인한다.
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HoldingAlertFixtureProtocol.self]
    let session = URLSession(configuration: configuration)
    let installation = UUID()
    // 앱 실행 시 운영 키체인 검색과 겹치지 않는 서비스다.
    let service = "test." + installation.uuidString
    defer {
      session.invalidateAndCancel()
      SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: installation.uuidString,
                     kSecAttrService as String: service] as CFDictionary)
      HoldingAlertFixtureProtocol.reply = nil
    }
    // 저장된 새 JWT로 두 번째 RPC가 바로 호출되는지 순서까지 검증한다.
    var paths: [String] = []
    HoldingAlertFixtureProtocol.reply = { request in
      let path = request.url?.path ?? ""
      paths.append(path)
      XCTAssertTrue(request.value(forHTTPHeaderField: "apikey")?.hasPrefix("sb_publishable_") == true)
      if path == "/auth/v1/signup" || path == "/auth/v1/token" {
        let access = path == "/auth/v1/signup" ? "initial" : "renewed"
        return (200, Data(#"{"access_token":"ACCESS","refresh_token":"fixture","expires_at":4102444800}"#.replacingOccurrences(of: "ACCESS", with: access).utf8))
      }
      return (request.value(forHTTPHeaderField: "Authorization") == "Bearer renewed" ? 204 : 401, Data())
    }
    for _ in 0..<2 {
      try await HoldingAlertAPI(transport: session, keychainService: service).rpc("mobit_set_push_device", installation: installation, data: Data("{}".utf8))
    }
    XCTAssertEqual(paths, ["/auth/v1/signup", "/rest/v1/rpc/mobit_set_push_device", "/auth/v1/token",
                           "/rest/v1/rpc/mobit_set_push_device", "/rest/v1/rpc/mobit_set_push_device"])
  }

  @MainActor
  func testReinstallRetiresOldSessionBeforeRegisteringNewHoldings() async throws {
    // 실제 키체인과 파일을 쓰되 운영 항목·네트워크와 격리한다.
    let service = UUID().uuidString
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(service)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let journal = folder.appendingPathComponent("holding-alert-sync.json")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HoldingAlertFixtureProtocol.self]
    let session = URLSession(configuration: configuration)
    let api = HoldingAlertAPI(transport: session, keychainService: service)
    let previous = HoldingAlertSync.enabled
    defer {
      HoldingAlertSync.enabled = previous
      HoldingAlertFixtureProtocol.reply = nil
      session.invalidateAndCancel()
      try? FileManager.default.removeItem(at: folder)
      SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
    // 같은 FCM 토큰을 재사용해도 이전 세션으로 먼저 해제해야 한다.
    var paths: [String] = []
    var signups = 0
    var offline = false
    HoldingAlertFixtureProtocol.reply = { request in
      let path = request.url?.lastPathComponent ?? ""
      paths.append(path)
      if path == "signup" {
        signups += 1
        return (200, Data("{\"access_token\":\"user-\(signups)\",\"refresh_token\":\"fixture\",\"expires_at\":4102444800}".utf8))
      }
      if path == "mobit_retire_holding_installation" {
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer user-1")
        return (offline ? 503 : 204, Data())
      }
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer user-\(signups)")
      return (204, Data())
    }
    func makeSync() -> HoldingAlertSync {
      HoldingAlertSync(
        journalFolder: { folder },
        notificationPermission: { .authorized },
        registeredToken: { "fixture:reused-device" },
        loadHoldings: { [] },
        retirePreviousInstallations: api.retirePreviousInstallations,
        sendRPC: api.rpc
      )
    }
    var sync = makeSync()
    HoldingAlertSync.enabled = false
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(paths.isEmpty)
    sync.setEnabled(true)
    await sync.syncTask?.value
    XCTAssertEqual(paths, ["signup", "mobit_set_push_device"])
    let original = try JSONDecoder().decode(HoldingAlertSync.Journal.self, from: Data(contentsOf: journal))
    paths.removeAll()

    // 업데이트와 파일 손상은 재설치로 오인하지 않는다.
    sync = makeSync()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(paths.isEmpty)
    HoldingAlertSync.enabled = false
    try Data("incomplete".utf8).write(to: journal)
    sync = makeSync()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(paths.isEmpty)

    // 재설치 시 알림이 꺼져 있어도 정리를 시도하고, 재실행 후에도 실패한 세션을 재사용한다.
    try FileManager.default.removeItem(at: journal)
    offline = true
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(paths, ["mobit_retire_holding_installation"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    offline = false
    sync = makeSync()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(paths, Array(repeating: "mobit_retire_holding_installation", count: 2))
    XCTAssertFalse(HoldingAlertSync.enabled)
    paths.removeAll()
    sync = makeSync()
    sync.setEnabled(true)
    await sync.syncTask?.value
    XCTAssertEqual(paths, ["signup", "mobit_set_push_device"])
    let replacement = try JSONDecoder().decode(HoldingAlertSync.Journal.self, from: Data(contentsOf: journal))
    XCTAssertNotEqual(original.installation, replacement.installation)
    XCTAssertEqual(signups, 2)

    // 일반 인증 오류는 재시도하고, 익명 세션 폐기가 확정되면 새 계정을 만들지 않고 끝낸다.
    try FileManager.default.removeItem(at: journal)
    HoldingAlertSync.enabled = false
    paths.removeAll()
    var expired = false
    HoldingAlertFixtureProtocol.reply = { request in
      let path = request.url?.lastPathComponent ?? ""
      paths.append(path)
      if path == "mobit_retire_holding_installation" { return (401, Data()) }
      XCTAssertEqual(path, "token")
      return (400, Data((expired ? #"{"code":"refresh_token_not_found"}"# : #"{"code":"request_timeout"}"#).utf8))
    }
    sync = makeSync()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(sync.failure, .disable)
    expired = true
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertNil(sync.failure)
    sync = makeSync()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(paths, ["mobit_retire_holding_installation", "token", "mobit_retire_holding_installation", "token"])
  }

  @MainActor
  func testExistingHoldingAlertRetriesWithoutChangingPreferenceOrRevision() async throws {
    // 실제 알림 원장과 사용자 설정을 건드리지 않는 임시 저장소다.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // 테스트 종료 후 기존 사용자 선택을 복원한다.
    let previous = HoldingAlertSync.enabled
    defer {
      HoldingAlertSync.enabled = previous
      try? FileManager.default.removeItem(at: folder)
    }
    // 동기화 실패와 재전송을 확인할 신규 보유 건이다.
    let holding = HoldingAlertSnapshot(
      id: UUID(),
      exchange: "upbit",
      market: "KRW-BTC",
      side: "spot",
      average: "100",
      units: nil,
      cost: nil,
      margin: nil,
      effectiveAt: Date(),
      fill: "100"
    )
    // 동기화가 읽을 보유 목록이다.
    var holdings: [HoldingAlertSnapshot] = []
    // 보유 목록 전송 시 통신 오류를 재현한다.
    var offline = false
    // 재전송한 RPC와 순번을 비교한다.
    var calls: [(String, [String: Any])] = []
    // 외부 네트워크 없이 실제 동기화 경로를 실행한다.
    let sync = HoldingAlertSync(
      journalFolder: { folder },
      notificationPermission: { .authorized },
      registeredToken: { "fixture-device" },
      loadHoldings: { holdings },
      retirePreviousInstallations: {},
      sendRPC: { name, _, data in
        // 전송한 순번과 토큰 제거 여부를 확인한다.
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        calls.append((name, body))
        if offline { throw URLError(.notConnectedToInternet) }
      }
    )
    sync.setEnabled(true)
    await sync.syncTask?.value
    calls.removeAll()
    holdings = [holding]
    offline = true
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(HoldingAlertSync.enabled)
    XCTAssertNil(sync.failure)
    XCTAssertEqual(calls.map(\.0), ["mobit_sync_holding"])
    // 실패한 요청이 같은 순번으로 재전송되는지 확인한다.
    let revision = try XCTUnwrap(calls.first?.1["p_revision"] as? Int64)

    offline = false
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(calls.map(\.0), ["mobit_sync_holding", "mobit_sync_holding"])
    XCTAssertEqual(calls.last?.1["p_revision"] as? Int64, revision)
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(calls.count, 2)
  }

  @MainActor
  func testAutomaticTopicFailureDoesNotTurnOffUserPreference() {
    // 자동 구독 실패를 재현할 알림 항목이다.
    let category = PushCategory.priceAlert
    // 선택값의 기본값 여부까지 복원한다.
    let enabledKey = "push.enabled." + category.rawValue
    // 기존 선택을 테스트 종료 후 되돌린다.
    let previous = UserDefaults.standard.object(forKey: enabledKey)
    defer {
      // 기존 선택값이 있었던 경우에만 해당 값을 되돌린다.
      if let previous { UserDefaults.standard.set(previous, forKey: enabledKey) }
      else { UserDefaults.standard.removeObject(forKey: enabledKey) }
    }
    category.isEnabled = true
    // 자동 구독 실패에 대한 처리만 격리한다.
    let delegate = AppDelegate()
    delegate.recordTopicFailure(category, enabling: true, userInitiated: false)
    XCTAssertTrue(category.isEnabled)
    XCTAssertNil(delegate.topicFailures[category])
  }

  @MainActor
  func testUserRequestedTopicActivationFailureShowsErrorAndTurnsOff() {
    // 수동 활성화 실패를 재현할 알림 항목이다.
    let category = PushCategory.priceAlert
    // 테스트 후 사용자 선택을 복원한다.
    let enabledKey = "push.enabled." + category.rawValue
    // 자동 구독 해제 요청이 외부 SDK에 전달되지 않도록 기록을 격리한다.
    let subscriptionKey = "mobitPushPriceAlertSubscriptionRequested"
    // 키가 없었던 상태도 그대로 복원한다.
    let previousEnabled = UserDefaults.standard.object(forKey: enabledKey)
    // 기존 구독 요청 기록을 복원한다.
    let previousSubscription = UserDefaults.standard.object(forKey: subscriptionKey)
    defer {
      // 기존 선택값이 있었던 경우에만 해당 값을 되돌린다.
      if let previousEnabled { UserDefaults.standard.set(previousEnabled, forKey: enabledKey) }
      else { UserDefaults.standard.removeObject(forKey: enabledKey) }
      // 이전 구독 요청 기록이 있었던 경우에만 해당 값을 되돌린다.
      if let previousSubscription { UserDefaults.standard.set(previousSubscription, forKey: subscriptionKey) }
      else { UserDefaults.standard.removeObject(forKey: subscriptionKey) }
    }
    category.isEnabled = true
    category.hasRequestedSubscription = false
    // 실패 처리에 사용자 요청으로 진입한다.
    let delegate = AppDelegate()
    delegate.recordTopicFailure(category, enabling: true, userInitiated: true)
    XCTAssertFalse(category.isEnabled)
    XCTAssertEqual(delegate.topicFailures[category], .enable)
  }

  @MainActor
  func testHoldingAlertReregistrationSyncsLatestLedgerBeforeToken() async throws {
    // 파일은 재실행 단계에서만 공유하고 테스트가 끝나면 정리한다.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let previous = HoldingAlertSync.enabled
    defer {
      HoldingAlertSync.enabled = previous
      try? FileManager.default.removeItem(at: folder)
    }
    func spot(_ market: String, average: String, id: UUID = UUID()) -> HoldingAlertSnapshot {
      HoldingAlertSnapshot(id: id, exchange: "upbit", market: market, side: "spot", average: average,
                           units: nil, cost: nil, margin: nil, effectiveAt: Date(), fill: average)
    }
    // 꺼진 동안 BTC는 추가 매수, ETH는 전량 매도, SOL은 신규 매수한다.
    let btc = spot("KRW-BTC", average: "100")
    let eth = spot("KRW-ETH", average: "20")
    let sol = spot("KRW-SOL", average: "10")
    var holdings = [btc, eth]
    // 기기 설정과 토큰 교체를 운영 APNs·FCM 접근 없이 재현한다.
    var permission = UNAuthorizationStatus.authorized
    var token = "fixture-device-1"
    var rejectHoldings = false
    // 실제 동기화 코드가 보내는 기기·보유 RPC와 전송 순서를 기록한다.
    var calls: [(name: String, installation: UUID, body: [String: Any])] = []
    func makeSync() -> HoldingAlertSync {
      HoldingAlertSync(
        journalFolder: { folder },
        notificationPermission: { permission },
        registeredToken: { token },
        loadHoldings: { holdings },
        retirePreviousInstallations: {},
        sendRPC: { name, installation, data in
          let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
          calls.append((name, installation, body))
          if rejectHoldings && name == "mobit_sync_holding" { throw URLError(.notConnectedToInternet) }
        }
      )
    }
    var sync = makeSync()
    sync.setEnabled(true)
    await sync.syncTask?.value
    let installation = try XCTUnwrap(calls.first?.installation)
    XCTAssertEqual(calls.map(\.name), ["mobit_sync_holding", "mobit_sync_holding", "mobit_set_push_device"])
    XCTAssertEqual(calls.last?.body["p_token"] as? String, token)

    calls.removeAll()
    sync.setEnabled(false)
    await sync.syncTask?.value
    XCTAssertEqual(calls.map(\.name), ["mobit_set_push_device"])
    XCTAssertTrue(calls.last?.body["p_token"] is NSNull)
    holdings = [spot("KRW-BTC", average: "110", id: btc.id), sol]
    calls.removeAll()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(calls.isEmpty)

    sync = makeSync()
    sync.setEnabled(true)
    await sync.syncTask?.value
    XCTAssertEqual(calls.map(\.name), Array(repeating: "mobit_sync_holding", count: 3) + ["mobit_set_push_device"])
    XCTAssertTrue(calls.allSatisfy { $0.installation == installation })
    XCTAssertEqual(calls.last?.body["p_token"] as? String, token)
    func payload(_ id: UUID) -> [String: Any]? {
      calls.first { $0.body["p_holding"] as? String == id.uuidString }?.body
    }
    XCTAssertEqual(payload(btc.id)?["p_average"] as? String, "110")
    XCTAssertEqual(payload(eth.id)?["p_closed"] as? Bool, true)
    XCTAssertEqual(payload(sol.id)?["p_market"] as? String, "KRW-SOL")

    // 시스템 설정만 껐다 켜면 앱 선호는 유지하고 변경된 토큰으로 복구한다.
    calls.removeAll()
    permission = .denied
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(HoldingAlertSync.enabled)
    XCTAssertEqual(calls.count, 1)
    XCTAssertTrue(calls.last?.body["p_token"] is NSNull)
    calls.removeAll()
    permission = .authorized
    token = "fixture-device-2"
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(calls.map(\.name), ["mobit_set_push_device"])
    XCTAssertEqual(calls.first?.installation, installation)
    XCTAssertEqual(calls.first?.body["p_token"] as? String, token)
    calls.removeAll()
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(calls.isEmpty)

    // 자산 동기화 중 통신이 실패하면 토큰 활성화 전에 OFF로 복구한다.
    sync.setEnabled(false)
    await sync.syncTask?.value
    calls.removeAll()
    holdings.removeAll()
    rejectHoldings = true
    sync.setEnabled(true)
    await sync.syncTask?.value
    XCTAssertEqual(sync.failure, .enable)
    XCTAssertFalse(HoldingAlertSync.enabled)
    XCTAssertFalse(calls.contains { $0.body["p_token"] is String })
    rejectHoldings = false
    calls.removeAll()
    sync.setEnabled(true)
    await sync.syncTask?.value
    XCTAssertEqual(calls.map(\.name), ["mobit_sync_holding", "mobit_sync_holding", "mobit_set_push_device"])
    XCTAssertTrue(calls.dropLast().allSatisfy { $0.body["p_closed"] as? Bool == true })
    XCTAssertEqual(calls.last?.body["p_token"] as? String, token)
    XCTAssertNil(sync.failure)
  }

  @MainActor
  func testSystemPermissionRevocationOfflineKeepsPreferenceAndRetriesRemoval() async throws {
    // 다른 테스트의 익명 세션·원장에 접근하지 않는 저장소다.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let previous = HoldingAlertSync.enabled
    defer {
      HoldingAlertSync.enabled = previous
      try? FileManager.default.removeItem(at: folder)
    }
    // OS에서 권한을 끈 직후 서버 해제가 실패하고 연결이 복구되는 순서를 재현한다.
    var permission = UNAuthorizationStatus.authorized
    var offline = false
    var tokens: [String?] = []
    let sync = HoldingAlertSync(
      journalFolder: { folder },
      notificationPermission: { permission },
      registeredToken: { "fixture-device" },
      loadHoldings: { [] },
      retirePreviousInstallations: {},
      sendRPC: { name, _, data in
        XCTAssertEqual(name, "mobit_set_push_device")
        if offline { throw URLError(.notConnectedToInternet) }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(body["p_token"])
        tokens.append(body["p_token"] as? String)
      }
    )
    sync.setEnabled(true)
    await sync.syncTask?.value
    permission = .denied
    offline = true
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertTrue(HoldingAlertSync.enabled)
    XCTAssertEqual(sync.failure, .disable)
    offline = false
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(tokens, ["fixture-device", nil])
    permission = .authorized
    sync.request(immediate: true)
    await sync.syncTask?.value
    XCTAssertEqual(tokens, ["fixture-device", nil, "fixture-device"])
    XCTAssertNil(sync.failure)
  }

  @MainActor
  func testNotificationMenuAndIndependentDefaultPreferences() throws {
    // 테스트 후 기기별 사용자 설정을 복원한다.
    let keys = PushCategory.allCases.map { "push.enabled." + $0.rawValue } + ["holdingAlerts.enabled"]
    // 기존 선호를 보존한 채 최초 설치 상태를 구성한다.
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
    keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    XCTAssertTrue(PushCategory.allCases.allSatisfy { $0.isEnabled })
    XCTAssertTrue(HoldingAlertSync.enabled)
    PushCategory.priceAlert.isEnabled = false
    XCTAssertTrue(PushCategory.announcement.isEnabled)
    XCTAssertFalse(PushCategory.priceAlert.isEnabled)
    XCTAssertFalse(UNAuthorizationStatus.denied.allowsPush)
    XCTAssertTrue(UNAuthorizationStatus.authorized.allowsPush)
    // 실제 XIB 메뉴가 알림 설정 시트를 여는지 검사한다.
    let controller = MoreViewController(accountsUseCase: fixture(), loadBannerAd: { _ in })
    // 모달을 표시할 창에 더보기 화면을 연결한다.
    let window = UIWindow(frame: UIScreen.main.bounds)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 접근성 식별자로 사용자가 누르는 버튼을 찾는다.
    let button = try XCTUnwrap(find(controller.view, "more.notifications") as? UIButton)
    button.sendActions(for: .touchUpInside)
    // 중앙 팝업에서 정상 상태, 개별 실패, 권한 거부, 복구 순서로 확인한다.
    let dialog = try XCTUnwrap(controller.presentedViewController as? PushSettingsViewController)
    XCTAssertEqual(dialog.modalPresentationStyle, .overFullScreen)
    let error = try XCTUnwrap(find(dialog.view, "pushSettings.error") as? UILabel)
    let price = try XCTUnwrap(find(dialog.view, PushCategory.priceAlert.rawValue) as? UISwitch)
    let notice = try XCTUnwrap(find(dialog.view, PushCategory.announcement.rawValue) as? UISwitch)
    // OS 권한과 저장된 개별 선택이 실제 스위치에도 반영되는지 확인한다.
    let holding = try XCTUnwrap(find(dialog.view, "holdingAlerts") as? UISwitch)
    dialog.render(permission: .authorized, holdingFailure: nil, topicFailures: [:], changingTopics: [])
    XCTAssertTrue(holding.isOn)
    XCTAssertTrue(error.isHidden)
    dialog.view.layoutIfNeeded()
    // 콘텐츠가 보이는 카드 크기와 작은 화면의 좌우 여백을 확인한다.
    let card = try XCTUnwrap(find(dialog.view, "pushSettings.card") as? UIScrollView)
    XCTAssertGreaterThan(card.bounds.height, 300)
    XCTAssertGreaterThanOrEqual(card.frame.minX, 15.5)
    XCTAssertLessThanOrEqual(card.frame.maxX, dialog.view.bounds.width - 15.5)
    // 실제 UIKit 레이아웃을 검토할 수 있도록 팝업을 테스트 결과에 남긴다.
    func capture(_ name: String) {
      dialog.view.layoutIfNeeded()
      let preview = UIGraphicsImageRenderer(bounds: dialog.view.bounds).image { context in
        dialog.view.layer.render(in: context.cgContext)
      }
      let attachment = XCTAttachment(image: preview)
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    capture("push-settings-normal")
    dialog.render(permission: .authorized, holdingFailure: nil, topicFailures: [.priceAlert: .enable], changingTopics: [])
    XCTAssertFalse(error.isHidden)
    XCTAssertTrue(error.text?.contains(FuturesText.text("push_settings_price")) == true)
    XCTAssertFalse(price.isOn)
    XCTAssertTrue(notice.isOn)
    capture("push-settings-error")
    dialog.render(permission: .denied, holdingFailure: nil, topicFailures: [:], changingTopics: [])
    XCTAssertEqual(error.text, FuturesText.text("push_settings_permission"))
    XCTAssertFalse(notice.isEnabled)
    XCTAssertFalse(holding.isOn)
    HoldingAlertSync.enabled = false
    dialog.render(permission: .authorized, holdingFailure: nil, topicFailures: [:], changingTopics: [])
    XCTAssertFalse(holding.isOn)
    XCTAssertTrue(error.isHidden)
    XCTAssertTrue(notice.isOn)
  }

  @MainActor
  func testFailedHoldingActivationTurnsOffAndKeepsErrorAfterCleanup() async throws {
    // 운영 기기 등록과 분리된 경로에서 권한 철회를 재현한다.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let previous = HoldingAlertSync.enabled
    defer { HoldingAlertSync.enabled = previous }
    let sync = HoldingAlertSync(journalFolder: { folder }, notificationPermission: { .denied }, retirePreviousInstallations: {})
    let failed = expectation(description: "개인 알림 활성화 실패")
    let observer = NotificationCenter.default.addObserver(forName: .pushSettingsChanged, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        if sync.failure == .enable { failed.fulfill() }
      }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    sync.setEnabled(true)
    await fulfillment(of: [failed], timeout: 3)
    XCTAssertFalse(HoldingAlertSync.enabled)
    XCTAssertEqual(sync.failure, .enable)
    sync.setEnabled(false)
    XCTAssertNil(sync.failure)
  }

  func testReadsFourIndependentCashBalancesWithoutChangingSelection() throws {
    // 현재 선택이 목록 조회 결과나 충전 대상에 영향을 주지 않아야 한다.
    let previousExchange = ExchangeSelectionStore.currentExchange
    // 다른 테스트가 사용하던 모드를 돌려준다.
    let previousProduct = ExchangeSelectionStore.currentProduct
    defer {
      ExchangeSelectionStore.currentExchange = previousExchange
      ExchangeSelectionStore.currentProduct = previousProduct
    }
    ExchangeSelectionStore.currentExchange = .bithumb
    ExchangeSelectionStore.currentProduct = .perpetual
    // 한 번의 전체 조회가 선물 저장소를 반복해서 열지 않는지 검사한다.
    var futureReads = 0
    // 현물 거래소가 서로 다른 잔고를 유지하는지 확인한다.
    var spotReads: [Exchange] = []
    // 읽기만 하는 실제 사용 사례를 동기 테스트 스케줄러에 연결한다.
    let useCase = MoreAccountsUseCase(
      spotBalance: { spotReads.append($0); return $0 == .upbit ? 123 : 456 },
      futuresSnapshot: {
        futureReads += 1
        return FuturesAccountSnapshot(revision: 0, accounts: [
          FuturesCashAccount(id: MoreAccountsUseCase.accounts[1], availableBalance: 789),
          FuturesCashAccount(id: MoreAccountsUseCase.accounts[3], availableBalance: 987)
        ])
      },
      scheduler: CurrentThreadScheduler.instance
    )
    XCTAssertEqual(try read(useCase).map(\.availableBalance), [123, 789, 456, 987])
    XCTAssertEqual(spotReads, [.upbit, .bithumb])
    XCTAssertEqual(futureReads, 1)
    XCTAssertEqual(ExchangeSelectionStore.currentExchange, .bithumb)
    XCTAssertEqual(ExchangeSelectionStore.currentProduct, .perpetual)
  }

  func testMissingFuturesAccountIsZeroAndDoesNotCreateOrFundIt() throws {
    // 미생성 계좌의 잔고를 읽고도 원본 스냅샷은 그대로여야 한다.
    let snapshot = FuturesAccountSnapshot(revision: 0, accounts: [])
    // 현물과 선물 모두 미충전인 정상 상태다.
    let useCase = MoreAccountsUseCase(spotBalance: { _ in 0 }, futuresSnapshot: { snapshot }, scheduler: CurrentThreadScheduler.instance)
    XCTAssertEqual(try read(useCase).map(\.availableBalance), [0, 0, 0, 0])
    XCTAssertTrue(snapshot.accounts.isEmpty)
  }

  func testStorageFailureDoesNotDisplayZeroOrHideOtherProductBalances() throws {
    // 계좌 목록은 저장 실패를 실제 잔고 0원과 구분해야 한다.
    let useCase = MoreAccountsUseCase(
      spotBalance: { $0 == .upbit ? 20 : 30 },
      futuresSnapshot: { throw AdRewardError.invalidStoredData },
      scheduler: CurrentThreadScheduler.instance
    )
    XCTAssertEqual(try read(useCase).map(\.availableBalance), [20, nil, 30, nil])
    // 잘못된 숫자는 정상 주문 가능 금액으로 표시하지 않는다.
    let invalid = MoreAccountsUseCase(
      spotBalance: { _ in -1 },
      futuresSnapshot: { FuturesAccountSnapshot(revision: 0, accounts: []) },
      scheduler: CurrentThreadScheduler.instance
    )
    XCTAssertEqual(try read(invalid).map(\.availableBalance), [nil, 0, nil, 0])
  }

  func testSpotCashReadDistinguishesUnfundedAccountAndCorruptStorage() throws {
    // 사용자 저장값은 이 읽기 검사가 끝난 뒤 원본으로 복구한다.
    let keys = [UserDataManager.Keys.userInformationByExchange, UserDataManager.Keys.userInformation, UserDataManager.Keys.pendingInvestmentState]
    // 기존 계좌 저장 형식을 변경하지 않고 정상/손상 읽기만 검사한다.
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
    UserDefaults.standard.removeObject(forKey: UserDataManager.Keys.pendingInvestmentState)
    UserDefaults.standard.set(try JSONEncoder().encode(["upbit": MobitUserInformation(userAvailableBalance: 123)]), forKey: keys[0])
    XCTAssertEqual(try UserDataManager.getAvailableBalance(for: .upbit), 123)
    XCTAssertEqual(try UserDataManager.getAvailableBalance(for: .bithumb), 0)
    // 읽기 실패 뒤 원본 바이트를 덮어쓰거나 새 자금을 지급하면 안 된다.
    let corrupt = Data("invalid".utf8)
    UserDefaults.standard.set(corrupt, forKey: keys[0])
    XCTAssertThrowsError(try UserDataManager.getAvailableBalance(for: .upbit))
    XCTAssertEqual(UserDefaults.standard.data(forKey: keys[0]), corrupt)
  }

  @MainActor
  func testMoreBannerUsesAvailableWidthAndPreservesAccountChargeButtons() throws {
    // 레이아웃 갱신이 광고 요청을 반복하지 않는지 실제 요청 크기를 수집한다.
    var requestedSizes: [AdSize] = []
    // 보상형 광고와 배너 광고를 각각 외부 요청 없이 검사한다.
    let controller = MoreViewController(
      accountsUseCase: fixture(),
      presentRewardedAd: { _, _ in XCTFail("Banner must not start a rewarded ad") },
      loadBannerAd: { requestedSizes.append($0.adSize) }
    )
    // 최초 가용 폭이 기본 배너와 같은 320pt여도 광고 요청을 생략하지 않는다.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 568))
    window.rootViewController = controller
    controller.view.frame = window.bounds
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 중앙 영역이 SDK 배너를 직접 담으며 충전 안내 카드로 남지 않아야 한다.
    let container = try XCTUnwrap(find(controller.view, "more.banner.container"))
    // 네트워크 응답과 무관하게 실제 SDK 배너 설정을 확인한다.
    let banner = try XCTUnwrap(container.subviews.first as? BannerView)
    // 광고와 로딩 콘텐츠도 계좌·메뉴 카드와 동일한 모서리 안에 표시한다.
    let accountCard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? MoreCardView }.first { $0 !== container })
    XCTAssertEqual(container.layer.cornerRadius, accountCard.layer.cornerRadius)
    XCTAssertEqual(container.layer.cornerCurve, accountCard.layer.cornerCurve)
    XCTAssertTrue(container.clipsToBounds)
    XCTAssertEqual(banner.adUnitID, MobitConstants.bannerAdType)
    XCTAssertTrue(banner.rootViewController === controller)
    XCTAssertTrue(banner.delegate === controller)
    for width: CGFloat in [360, 320, 393] {
      window.frame.size.width = width
      window.setNeedsLayout()
      window.layoutIfNeeded()
      controller.view.layoutIfNeeded()
      waitUntil { requestedSizes.last?.size.width == floor(container.bounds.width) }
      // 현재 콘텐츠 폭과 SDK의 inline adaptive 요청 폭이 같아야 한다.
      let expectedSize = inlineAdaptiveBanner(width: floor(container.bounds.width), maxHeight: AdSizeLargeBanner.size.height)
      XCTAssertTrue(isAdSizeEqualToSize(size1: banner.adSize, size2: expectedSize))
      XCTAssertEqual(banner.bounds.width, container.bounds.width, accuracy: 0.5)
      XCTAssertLessThanOrEqual(banner.convert(banner.bounds, to: controller.view).maxX, width)
      XCTAssertGreaterThanOrEqual(banner.convert(banner.bounds, to: controller.view).minX, 0)
      // 잔고 갱신이나 동일 폭의 반복 레이아웃은 추가 광고 요청을 만들지 않는다.
      let requestCount = requestedSizes.count
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      // 다음 메인 큐에서 측정하는 광고 요청까지 끝난 뒤 중복 여부를 확인한다.
      let settled = expectation(description: "Banner layout settled")
      DispatchQueue.main.async { settled.fulfill() }
      wait(for: [settled], timeout: 3)
      XCTAssertEqual(requestedSizes.count, requestCount)
      for account in MoreAccountsUseCase.accounts {
        XCTAssertNotNil(find(controller.view, "more.charge.\(account.exchange.rawValue).\(account.product.rawValue)") as? UIButton)
      }
      XCTAssertFalse(banner.hasAmbiguousLayout)
      XCTAssertFalse(container.hasAmbiguousLayout)
      XCTAssertNil(controller.presentedViewController)
      XCTAssertFalse(MobitBaseViewController.isLoadingIndicatorVisible(in: window))
    }
    XCTAssertEqual(requestedSizes.map(\.size.width), [320, 280, 353])
  }

  @MainActor
  func testResetMenuOffersFourAccountsWithoutChangingSelectionOrStartingAds() throws {
    // 계좌 선택을 여는 동안 앱의 현재 거래 모드는 유지한다.
    let previousExchange = ExchangeSelectionStore.currentExchange
    // 현물·선물 초기화 대상을 앱의 현재 상품 선택과 분리한다.
    let previousProduct = ExchangeSelectionStore.currentProduct
    defer {
      ExchangeSelectionStore.currentExchange = previousExchange
      ExchangeSelectionStore.currentProduct = previousProduct
    }
    ExchangeSelectionStore.currentExchange = .bithumb
    ExchangeSelectionStore.currentProduct = .perpetual
    // 초기화 진입에는 보상형 광고가 시작되면 안 된다.
    let controller = MoreViewController(
      accountsUseCase: fixture(),
      presentRewardedAd: { _, _ in XCTFail("Reset selection must not start an ad") },
      loadBannerAd: { _ in }
    )
    // 실제 메뉴 액션과 시스템 시트를 같은 창에서 확인한다.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 메뉴를 두 번 눌러도 하나의 계좌 선택창만 표시한다.
    let resetButton = try XCTUnwrap(find(controller.view, "more.reset") as? UIButton)
    resetButton.sendActions(for: .touchUpInside)
    // 거래소와 상품이 모두 명시된 네 선택지를 확인한다.
    let picker = try XCTUnwrap(controller.presentedViewController as? MoreAccountResetViewController)
    resetButton.sendActions(for: .touchUpInside)
    XCTAssertTrue(controller.presentedViewController === picker)
    XCTAssertEqual(picker.modalPresentationStyle, .pageSheet)
    XCTAssertEqual(picker.sheetPresentationController?.prefersGrabberVisible, true)
    for account in MoreAccountsUseCase.accounts {
      XCTAssertNotNil(find(picker.view, "reset.account.\(account.exchange.rawValue).\(account.product.rawValue)") as? UIControl)
    }
    XCTAssertNotNil(find(picker.view, "reset.cancel") as? UIButton)
    XCTAssertNotNil(find(picker.view, "reset.confirm") as? UIButton)
    XCTAssertEqual(ExchangeSelectionStore.currentExchange, .bithumb)
    XCTAssertEqual(ExchangeSelectionStore.currentProduct, .perpetual)
    waitUntil { !picker.isBeingPresented }
    picker.dismiss(animated: false)
    waitUntil { controller.presentedViewController == nil }
  }

  @MainActor
  func testMoreLayoutScrollsInSmallScreensBothThemesAndLargeText() throws {
    // 계좌 선택을 테스트 전 상태로 복구한다.
    let previousExchange = ExchangeSelectionStore.currentExchange
    // 상품 선택도 테스트 전 상태로 함께 복구한다.
    let previousProduct = ExchangeSelectionStore.currentProduct
    defer {
      ExchangeSelectionStore.currentExchange = previousExchange
      ExchangeSelectionStore.currentProduct = previousProduct
    }
    ExchangeSelectionStore.currentExchange = .upbit
    ExchangeSelectionStore.currentProduct = .spot
    for width: CGFloat in [320, 393] {
      for style in [UIUserInterfaceStyle.light, .dark] {
        // 실제 XIB와 메뉴·계좌 뷰를 외부 광고 요청 없이 렌더링한다.
        let controller = MoreViewController(accountsUseCase: fixture(), presentRewardedAd: { _, _ in XCTFail("Layout must not start an ad") }, loadBannerAd: { _ in })
        // 작은 화면에서도 모든 카드가 세로 스크롤로 이어져야 한다.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: width == 320 ? 568 : 852))
        // 앱과 같은 커스텀 탭바에서도 마지막 메뉴가 가려지지 않아야 한다.
        let tabs = MobitTabBarViewController()
        tabs.setViewControllers([
          UIViewController(), UIViewController(), UIViewController(),
          UINavigationController(rootViewController: controller)
        ], selectedIndex: 3)
        window.rootViewController = tabs
        window.overrideUserInterfaceStyle = style
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        waitUntil { (self.find(controller.view, "more.balance.upbit.spot") as? UILabel)?.text != "—" }
        for large in [false, true] {
          if #available(iOS 17.0, *) {
            controller.traitOverrides.preferredContentSizeCategory = large ? .accessibilityExtraExtraExtraLarge : .large
            controller.updateTraitsIfNeeded()
          }
          window.layoutIfNeeded()
          controller.view.layoutIfNeeded()
          // 실제 화면 전체의 스크롤 컨테이너다.
          let scroll = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIScrollView }.first)
          XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
          XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 1)
          XCTAssertLessThanOrEqual(scroll.convert(scroll.bounds, to: tabs.view).maxY, tabs.mobitTabBar.frame.minY)
          for account in MoreAccountsUseCase.accounts {
            // 각 충전 버튼은 44pt 이상이고 화면 가로 경계 안에 남아야 한다.
            let button = try XCTUnwrap(find(controller.view, "more.charge.\(account.exchange.rawValue).\(account.product.rawValue)") as? UIButton)
            XCTAssertGreaterThanOrEqual(button.bounds.width, 44)
            XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
            // 카드 밖으로 벗어난 버튼은 스크롤해도 누를 수 없다.
            let frame = button.convert(button.bounds, to: controller.view)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, width + 1)
          }
          for row in descendants(controller.view).compactMap({ $0 as? MoreMenuButton }) {
            XCTAssertFalse(row.hasAmbiguousLayout)
            XCTAssertGreaterThanOrEqual(row.bounds.height, 44)
            for label in descendants(row).compactMap({ $0 as? UILabel }).filter({ !$0.isHidden && !($0.text ?? "").isEmpty }) {
              XCTAssertGreaterThan(label.bounds.width, 0)
              XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height)
            }
          }
          // 현재 계좌와 초기화 경고가 같은 인라인 배지 배치를 유지해야 한다.
          for badgeKey in ["more_current_account", "more_caution"] {
            // 숨겨진 다른 계좌의 배지를 제외하고 실제 표시되는 문구를 찾는다.
            let badge = try XCTUnwrap(
              descendants(controller.view).compactMap { $0 as? UILabel }.first {
                !$0.isHidden && $0.text == FuturesText.text(badgeKey)
              }
            )
            if badgeKey == "more_current_account" {
              // 현재 사용 표시는 선택한 업비트 현물 행 안에 있어야 한다.
              let currentAccount = try XCTUnwrap(find(controller.view, "more.account.upbit.spot"))
              XCTAssertTrue(descendants(currentAccount).contains { $0 === badge })
            }
            // 현재 테마에서 배경이 투명해지거나 사라지지 않아야 한다.
            let badgeBackground = try XCTUnwrap(badge.backgroundColor)
            XCTAssertGreaterThan(badgeBackground.resolvedColor(with: badge.traitCollection).cgColor.alpha, 0)
            XCTAssertGreaterThan(badge.layer.cornerRadius, 0)
            XCTAssertGreaterThan(badge.bounds.width, 0)
            XCTAssertGreaterThan(badge.bounds.height, 0)
            XCTAssertGreaterThanOrEqual(
              badge.bounds.height + 1,
              badge.sizeThatFits(CGSize(width: badge.bounds.width, height: .greatestFiniteMagnitude)).height
            )
            // 배지는 관련 제목과 같은 행에 있어야 한다.
            let heading = try XCTUnwrap(badge.superview)
            // 바로 앞 제목을 찾아 다른 열이나 카드 끝으로 떨어지지 않는지 확인한다.
            let title = try XCTUnwrap(heading.subviews.compactMap { $0 as? UILabel }.first { $0 !== badge })
            // 한 줄로 들어갈 제목이 불필요하게 늘어나거나 줄바꿈하지 않아야 한다.
            let titleFont = try XCTUnwrap(title.font)
            // 현재 글꼴로 표시할 제목의 한 줄 크기를 기준으로 비교한다.
            let titleSize = (title.text ?? "").size(withAttributes: [.font: titleFont])
            if titleSize.width + badge.bounds.width + 8 <= heading.bounds.width + 1 {
              XCTAssertEqual(title.bounds.width, titleSize.width, accuracy: 1)
              XCTAssertLessThanOrEqual(title.bounds.height, titleFont.lineHeight + 1)
            }
            XCTAssertEqual(badge.frame.minX - title.frame.maxX, 8, accuracy: 1)
            XCTAssertEqual(badge.frame.midY, title.frame.midY, accuracy: 1)
            XCTAssertLessThanOrEqual(badge.frame.maxX, heading.bounds.maxX + 1)
            XCTAssertFalse(heading.hasAmbiguousLayout)
            XCTAssertFalse(title.hasAmbiguousLayout)
            XCTAssertFalse(badge.hasAmbiguousLayout)
          }
          XCTAssertFalse(MobitBaseViewController.isLoadingIndicatorVisible(in: window))
          for bottom in [false, true] {
            scroll.setContentOffset(CGPoint(x: 0, y: bottom ? max(0, scroll.contentSize.height - scroll.bounds.height) : 0), animated: false)
            // 결과 파일에서 상단 계좌·하단 메뉴를 두 테마로 비교할 수 있게 남긴다.
            let capture = XCTAttachment(image: UIGraphicsImageRenderer(bounds: tabs.view.bounds).image { tabs.view.layer.render(in: $0.cgContext) })
            capture.name = "More-\(Int(width))-\(style == .dark ? "dark" : "light")-\(large ? "large" : "normal")-\(bottom ? "bottom" : "top")"
            capture.lifetime = .keepAlways
            add(capture)
          }
        }
      }
    }
  }

  @MainActor
  func testSettingsSheetFitsSmallScreensBothThemesAndLargeText() throws {
    guard #available(iOS 17.0, *) else { throw XCTSkip("Trait overrides require iOS 17") }
    // 작은 화면과 일반 화면에서 같은 실제 설정 진입 경로를 검사한다.
    for width: CGFloat in [320, 393] {
      // 선택한 앱 테마와 별개로 두 표시 테마의 색상과 배치를 확인한다.
      for style in [UIUserInterfaceStyle.light, .dark] {
        // 외부 광고 없이 실제 더보기 화면에서 설정을 연다.
        let controller = MoreViewController(accountsUseCase: fixture(), presentRewardedAd: { _, _ in XCTFail("Settings must not start an ad") }, loadBannerAd: { _ in })
        // 하단 시트가 작은 화면의 상하 경계를 넘지 않는지 검사한다.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: width == 320 ? 568 : 852))
        window.rootViewController = controller
        window.overrideUserInterfaceStyle = style
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        // 메뉴 버튼의 기존 액션으로 비공개 설정 화면을 표시한다.
        let settingsButton = try XCTUnwrap(find(controller.view, "more.settings") as? UIButton)
        settingsButton.sendActions(for: .touchUpInside)
        waitUntil(timeout: 8) { controller.presentedViewController != nil && controller.presentedViewController?.isBeingPresented == false }
        // 실제 표시한 화면에 글자 크기와 레이아웃 검증을 적용한다.
        let settings = try XCTUnwrap(controller.presentedViewController)
        // 시스템 시트가 표시와 확장·닫기 동작을 담당해야 한다.
        let sheet = try XCTUnwrap(settings.sheetPresentationController)
        XCTAssertEqual(settings.modalPresentationStyle, .pageSheet)
        XCTAssertFalse(sheet.detents.isEmpty)
        XCTAssertTrue(sheet.prefersGrabberVisible)
        XCTAssertFalse(settings.isModalInPresentation)
        // 기본 글씨와 최대 접근성 글씨를 같은 시트에서 차례로 검증한다.
        for large in [false, true] {
          settings.traitOverrides.preferredContentSizeCategory = large ? .accessibilityExtraExtraExtraLarge : .large
          settings.updateTraitsIfNeeded()
          window.layoutIfNeeded()
          settings.view.layoutIfNeeded()
          // 화면 상하를 제한하는 실제 카드다.
          let card = try XCTUnwrap(find(settings.view, "settings.card"))
          // 설정 본문만 스크롤되고 제목과 동작 버튼은 남아야 한다.
          let scroll = try XCTUnwrap(find(settings.view, "settings.scroll") as? UIScrollView)
          // 취소와 적용이 스크롤 바깥에 유지되는 하단 행이다.
          let actions = try XCTUnwrap(find(settings.view, "settings.actions") as? UIStackView)
          // 카드 위치를 설정 화면의 Safe Area와 같은 좌표계에서 비교한다.
          let cardFrame = card.convert(card.bounds, to: settings.view)
          // 홈 표시기와 상태 표시줄을 제외한 사용 가능 영역이다.
          let safeFrame = settings.view.safeAreaLayoutGuide.layoutFrame
          // 본문 아래에 고정 동작 행이 유지되는지 확인한다.
          let scrollFrame = scroll.convert(scroll.bounds, to: settings.view)
          // 적용 버튼을 찾기 위해 본문을 스크롤할 필요가 없어야 한다.
          let actionsFrame = actions.convert(actions.bounds, to: settings.view)
          XCTAssertGreaterThanOrEqual(cardFrame.minX, safeFrame.minX - 1)
          XCTAssertGreaterThanOrEqual(cardFrame.minY, safeFrame.minY - 1)
          XCTAssertLessThanOrEqual(cardFrame.maxX, safeFrame.maxX + 1)
          XCTAssertLessThanOrEqual(cardFrame.maxY, safeFrame.maxY + 1)
          XCTAssertGreaterThan(scroll.bounds.height, 0)
          XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 1)
          // 본문이 모두 들어갈 때 시스템 시트 아래에 불필요한 빈 공간을 남기지 않는다.
          if scroll.contentSize.height <= scroll.bounds.height + 1 {
            XCTAssertEqual(scroll.bounds.height, scroll.contentSize.height, accuracy: 3)
          }
          if large { XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height) }
          XCTAssertLessThanOrEqual(scrollFrame.maxY, actionsFrame.minY + 1)
          XCTAssertLessThanOrEqual(actionsFrame.maxY, cardFrame.maxY + 1)
          XCTAssertFalse(card.hasAmbiguousLayout)
          XCTAssertFalse(scroll.hasAmbiguousLayout)
          XCTAssertFalse(actions.hasAmbiguousLayout)
          // 장식 아이콘 크기와 별개로 실제 누르는 컨트롤은 44pt를 확보한다.
          for identifier in [
            "settings.close", "settings.cancel", "settings.apply",
            "settings.theme.system", "settings.theme.light", "settings.theme.dark",
            "settings.palette.riseRedFallBlue", "settings.palette.riseGreenFallRed"
          ] {
            // 표시 중인 컨트롤을 실제 버튼·옵션 영역으로 검사한다.
            let control = try XCTUnwrap(find(settings.view, identifier) as? UIControl)
            XCTAssertGreaterThanOrEqual(control.bounds.width, 44, identifier)
            XCTAssertGreaterThanOrEqual(control.bounds.height, 44, identifier)
            XCTAssertFalse(control.hasAmbiguousLayout, identifier)
          }
          // 숨긴 보조 문구를 제외하고 본문과 버튼의 실제 텍스트가 잘리지 않아야 한다.
          for label in descendants(card).compactMap({ $0 as? UILabel }).filter({
            !($0.text ?? "").isEmpty && !sequence(first: $0 as UIView, next: { $0.superview }).contains { $0.isHidden || $0.alpha == 0 }
          }) {
            XCTAssertGreaterThan(label.bounds.width, 0, label.text ?? "")
            XCTAssertGreaterThanOrEqual(
              label.bounds.height + 1,
              label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height,
              label.text ?? ""
            )
          }
          // 본문 위와 아래를 남겨 고정 헤더·하단 동작과 긴 글씨를 육안 확인한다.
          for bottom in [false, true] {
            scroll.setContentOffset(CGPoint(x: 0, y: bottom ? max(0, scroll.contentSize.height - scroll.bounds.height) : 0), animated: false)
            // 현재 시트와 뒤의 더보기 화면을 함께 보존한다.
            let capture = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { window.layer.render(in: $0.cgContext) })
            capture.name = "Settings-\(Int(width))-\(style == .dark ? "dark" : "light")-\(large ? "large" : "normal")-\(bottom ? "bottom" : "top")"
            capture.lifetime = .keepAlways
            add(capture)
          }
        }
      }
    }
  }

  @MainActor
  func testSettingsCancelAndCloseDiscardChangesAndApplySavesAllValues() throws {
    // 값이 없던 저장 키도 테스트 뒤 원래 상태로 복구한다.
    let settingsKeys = [UserDataManager.Keys.appTheme, UserDataManager.Keys.marketColorTheme, UserDataManager.Keys.marketCellTintEnabled]
    // 기존 저장 형식과 기본값 유무를 함께 보존한다.
    let savedValues = settingsKeys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
      // 원래 값이 없던 키는 새 기본값을 남기지 않는다.
      for (key, value) in zip(settingsKeys, savedValues) {
        if let value { UserDefaults.standard.set(value, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
      }
    }
    UserDataManager.appTheme = .system
    UserDataManager.marketColorTheme = .riseRedFallBlue
    UserDataManager.marketCellTintEnabled = false
    // 앱 테마 적용이 실제 연결된 창까지 전달되는지 검사한다.
    let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    // 다른 설정과 분리된 실제 더보기 진입 화면이다.
    let controller = MoreViewController(accountsUseCase: fixture(), presentRewardedAd: { _, _ in XCTFail("Settings must not start an ad") }, loadBannerAd: { _ in })
    // 적용 시 connectedScenes의 창 목록에 포함될 테스트 창이다.
    let window = UIWindow(windowScene: windowScene)
    window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    // 적용 버튼이 다른 앱 창의 스타일도 바꾸므로 모두 원복한다.
    let savedWindowStyles = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .map { (window: $0, style: $0.overrideUserInterfaceStyle) }
    defer {
      savedWindowStyles.forEach { $0.window.overrideUserInterfaceStyle = $0.style }
      window.isHidden = true
      window.rootViewController = nil
    }
    window.overrideUserInterfaceStyle = .light
    // 같은 UI 변경 뒤 버튼과 시스템 dismiss의 저장 경계를 확인한다.
    for dismissalIdentifier in ["settings.cancel", "settings.close", "system.dismiss", "settings.apply"] {
      // 매번 새 설정 화면이 저장된 기본값으로 시작해야 한다.
      let settingsButton = try XCTUnwrap(find(controller.view, "more.settings") as? UIButton)
      settingsButton.sendActions(for: .touchUpInside)
      waitUntil(timeout: 8) { controller.presentedViewController != nil && controller.presentedViewController?.isBeingPresented == false }
      // 비공개 타입에 의존하지 않고 실제 UI 컨트롤로 상태를 바꾼다.
      let settings = try XCTUnwrap(controller.presentedViewController)
      // 취소한 선택이 새 설정 화면에 남지 않았는지 검사한다.
      let systemButton = try XCTUnwrap(find(settings.view, "settings.theme.system") as? UIButton)
      XCTAssertTrue(systemButton.isSelected)
      // 저장과 화면 적용은 확인 버튼을 누르기 전까지 발생하면 안 된다.
      let darkButton = try XCTUnwrap(find(settings.view, "settings.theme.dark") as? UIButton)
      darkButton.sendActions(for: .touchUpInside)
      XCTAssertTrue(darkButton.isSelected)
      XCTAssertFalse(systemButton.isSelected)
      // 상승·하락 팔레트도 같은 확인 시점에 저장한다.
      let palette = try XCTUnwrap(find(settings.view, "settings.palette.riseGreenFallRed") as? UIControl)
      palette.sendActions(for: .touchUpInside)
      // 스위치는 변경 이벤트까지 보내 실제 사용자 조작 경로를 사용한다.
      let priceTint = try XCTUnwrap(find(settings.view, "settings.priceTint") as? UISwitch)
      priceTint.setOn(true, animated: false)
      priceTint.sendActions(for: .valueChanged)
      XCTAssertEqual(UserDataManager.appTheme, .system)
      XCTAssertEqual(UserDataManager.marketColorTheme, .riseRedFallBlue)
      XCTAssertFalse(UserDataManager.marketCellTintEnabled)
      XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
      if dismissalIdentifier == "system.dismiss" {
        // 시스템 presentation의 dismiss 경로도 저장 없이 닫혀야 한다.
        settings.dismiss(animated: true)
      } else {
        // 각 종료 버튼의 실제 연결 액션으로 확인·폐기 동작을 실행한다.
        let dismissButton = try XCTUnwrap(find(settings.view, dismissalIdentifier) as? UIButton)
        dismissButton.sendActions(for: .touchUpInside)
      }
      waitUntil(timeout: 8) { controller.presentedViewController == nil }
      if dismissalIdentifier == "settings.apply" {
        XCTAssertEqual(UserDataManager.appTheme, .dark)
        XCTAssertEqual(UserDataManager.marketColorTheme, .riseGreenFallRed)
        XCTAssertTrue(UserDataManager.marketCellTintEnabled)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
      } else {
        XCTAssertEqual(UserDataManager.appTheme, .system)
        XCTAssertEqual(UserDataManager.marketColorTheme, .riseRedFallBlue)
        XCTAssertFalse(UserDataManager.marketCellTintEnabled)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
      }
    }
  }

  @MainActor
  func testEveryChargeButtonKeepsChosenAccountThroughConfirmation() throws {
    // 확인창 표시 중 모드가 달라져도 광고 요청은 원래 행의 계좌를 유지한다.
    let previousExchange = ExchangeSelectionStore.currentExchange
    // 현재 모드는 다른 테스트와 앱 상태에 돌려준다.
    let previousProduct = ExchangeSelectionStore.currentProduct
    defer {
      ExchangeSelectionStore.currentExchange = previousExchange
      ExchangeSelectionStore.currentProduct = previousProduct
    }
    // 광고 SDK 대신 최종 계좌 전달만 검사한다.
    var requested: [TradingAccountID] = []
    // 실제 확인창과 UIButton 액션을 사용한다.
    let controller = MoreViewController(accountsUseCase: fixture(), presentRewardedAd: { _, account in requested.append(account) }, loadBannerAd: { _ in })
    // 확인창을 실제로 표시할 호스트 창이다.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    for (index, account) in MoreAccountsUseCase.accounts.enumerated() {
      // 계좌 행마다 정확히 하나의 확인창을 표시한다.
      let button = try XCTUnwrap(find(controller.view, "more.charge.\(account.exchange.rawValue).\(account.product.rawValue)") as? UIButton)
      button.sendActions(for: .touchUpInside)
      waitUntil { controller.presentedViewController is MobitAlertViewController && controller.presentedViewController?.isBeingPresented == false }
      // 안내 내용도 선택한 거래소·상품·정책 금액을 표시해야 한다.
      let alert = try XCTUnwrap(controller.presentedViewController as? MobitAlertViewController)
      XCTAssertTrue(alert.content.contains(FuturesText.text(account.exchange == .upbit ? "futures_upbit" : "futures_bithumb")))
      XCTAssertTrue(alert.content.contains(FuturesText.text(account.product == .spot ? "futures_spot" : "futures_product")))
      XCTAssertTrue(alert.content.contains("10,000,000"))
      ExchangeSelectionStore.currentExchange = account.exchange == .upbit ? .bithumb : .upbit
      ExchangeSelectionStore.currentProduct = account.product == .spot ? .perpetual : .spot
      alert.confirmButton.sendActions(for: .touchUpInside)
      waitUntil { requested.count == index + 1 }
      XCTAssertEqual(requested.last, account)
    }
  }

  @MainActor
  func testRepeatedChargeTapShowsOneConfirmationAndCancelDoesNotStartAd() throws {
    // 확인창을 취소하면 어떤 계좌도 충전 요청을 받지 않아야 한다.
    var requests = 0
    // 실제 행의 연속 탭을 확인한다.
    let controller = MoreViewController(accountsUseCase: fixture(), presentRewardedAd: { _, _ in requests += 1 }, loadBannerAd: { _ in })
    // 버튼·알럿을 실제 창에 배치한다.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 좁은 화면에서도 충전 대상을 바꾸지 않는 버튼이다.
    let button = try XCTUnwrap(find(controller.view, "more.charge.upbit.spot") as? UIButton)
    button.sendActions(for: .touchUpInside)
    // 첫 탭이 표시 중인 동일한 확인창이다.
    let first = controller.presentedViewController
    button.sendActions(for: .touchUpInside)
    XCTAssertTrue(controller.presentedViewController === first)
    waitUntil { first?.isBeingPresented == false }
    // 알럿의 실제 취소 액션으로 광고 시작을 차단한다.
    let alert = try XCTUnwrap(first as? MobitAlertViewController)
    alert.cancelButton.sendActions(for: .touchUpInside)
    waitUntil { controller.presentedViewController == nil }
    XCTAssertEqual(requests, 0)
  }

  @MainActor
  func testRewardRefreshReadFailureAndRetryDoNotLockTheScreen() throws {
    // 보상 정산 뒤 변하는 저장된 잔고다.
    var cash: Decimal = 123
    // 저장 실패와 복구를 실제 다시 불러오기 버튼으로 검증한다.
    var failed = false
    // 네트워크·광고 없이 실제 화면의 읽기와 재시도 흐름을 연결한다.
    let useCase = MoreAccountsUseCase(
      spotBalance: { _ in
        if failed { throw AdRewardError.invalidStoredData }
        return cash
      },
      futuresSnapshot: { FuturesAccountSnapshot(revision: 0, accounts: []) },
      scheduler: CurrentThreadScheduler.instance
    )
    // 데이터 오류가 거래 기능이나 전체 화면 인디케이터를 만들지 않아야 한다.
    let controller = MoreViewController(accountsUseCase: useCase, presentRewardedAd: { _, _ in }, loadBannerAd: { _ in })
    // 실제 알림을 받을 보이는 창이다.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true; window.rootViewController = nil }
    // 현물 잔고의 렌더링 결과를 읽는다.
    let label = try XCTUnwrap(find(controller.view, "more.balance.upbit.spot") as? UILabel)
    // 읽기 실패 안내가 실제 스택에서 나타나고 사라지는지 확인한다.
    let errorLabel = try XCTUnwrap(find(controller.view, "more.accounts.error") as? UILabel)
    // 오류 문구와 재시도 버튼을 함께 접는 XIB 컨테이너다.
    let errorStack = try XCTUnwrap(errorLabel.superview as? UIStackView)
    // 숨긴 오류 뷰의 잔존 frame 대신 실제 형제 간 배치를 검사한다.
    let contentStack = try XCTUnwrap(errorStack.superview as? UIStackView)
    // 오류 안내 직전의 계좌 목록이 차지하는 실제 영역이다.
    let accountsStack = try XCTUnwrap(contentStack.arrangedSubviews.first)
    // 오류 안내 직후 광고 영역과의 간격으로 접힘 여부를 확인한다.
    let bannerContainer = try XCTUnwrap(find(controller.view, "more.banner.container"))
    // 오류 안내의 실제 다시 불러오기 버튼이다.
    let retry = try XCTUnwrap(find(controller.view, "more.accounts.retry") as? UIButton)
    waitUntil { label.text?.contains("123") == true }
    controller.view.layoutIfNeeded()
    XCTAssertTrue(errorStack.isHidden)
    XCTAssertEqual(bannerContainer.frame.minY - accountsStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
    cash = 10_000_123
    NotificationCenter.default.post(name: .futuresAccountDidChange, object: nil)
    waitUntil { label.text?.contains("10,000,123") == true }
    failed = true
    NotificationCenter.default.post(name: .futuresAccountDidChange, object: nil)
    waitUntil { label.text == "—" }
    controller.view.layoutIfNeeded()
    XCTAssertFalse(errorStack.isHidden)
    XCTAssertEqual(errorStack.frame.minY - accountsStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
    XCTAssertEqual(bannerContainer.frame.minY - errorStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
    XCTAssertGreaterThanOrEqual(retry.bounds.height, 44)
    XCTAssertGreaterThan(errorLabel.bounds.height, 0)
    XCTAssertLessThanOrEqual(errorLabel.frame.maxY, retry.frame.minY)
    for view in [errorStack, errorLabel, retry] {
      XCTAssertFalse(view.hasAmbiguousLayout)
    }
    if #available(iOS 17.0, *) {
      controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      controller.updateTraitsIfNeeded()
      controller.view.layoutIfNeeded()
      XCTAssertEqual(errorStack.frame.minY - accountsStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
      XCTAssertEqual(bannerContainer.frame.minY - errorStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
      XCTAssertGreaterThanOrEqual(retry.bounds.height, 44)
      XCTAssertGreaterThan(errorLabel.bounds.height, 0)
      XCTAssertLessThanOrEqual(errorLabel.frame.maxY, retry.frame.minY)
      for view in [errorStack, errorLabel, retry] {
        XCTAssertFalse(view.hasAmbiguousLayout)
      }
    }
    XCTAssertFalse(MobitBaseViewController.isLoadingIndicatorVisible(in: window))
    failed = false
    retry.sendActions(for: .touchUpInside)
    waitUntil { label.text?.contains("10,000,123") == true }
    controller.view.layoutIfNeeded()
    XCTAssertTrue(errorStack.isHidden)
    XCTAssertEqual(bannerContainer.frame.minY - accountsStack.frame.maxY, contentStack.spacing, accuracy: 0.5)
    XCTAssertNil(controller.presentedViewController)
  }

  private func fixture() -> MoreAccountsUseCase {
    MoreAccountsUseCase(
      spotBalance: { $0 == .upbit ? 10_123_456 : 20_234_567 },
      futuresSnapshot: {
        FuturesAccountSnapshot(revision: 0, accounts: [
          FuturesCashAccount(id: MoreAccountsUseCase.accounts[1], availableBalance: 30_345_678),
          FuturesCashAccount(id: MoreAccountsUseCase.accounts[3], availableBalance: 40_456_789)
        ])
      },
      scheduler: CurrentThreadScheduler.instance
    )
  }

  private func read(_ useCase: MoreAccountsUseCase) throws -> [MoreAccountBalance] {
    // 동기 테스트 스케줄러의 실제 사용 사례 결과만 수집한다.
    var result: [MoreAccountBalance]?
    // 구독 중에는 작업이 해제되지 않도록 유지한다.
    let disposable = useCase.fetchBalances().subscribe(onSuccess: { result = $0 })
    defer { disposable.dispose() }
    return try XCTUnwrap(result)
  }

  @MainActor
  private func waitUntil(
    timeout: TimeInterval = 3,
    _ condition: @escaping () -> Bool
  ) {
    // UIKit 애니메이션·비동기 읽기의 완료 조건을 기다린다.
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
    wait(for: [ready], timeout: timeout)
  }

  @MainActor
  private func find(_ view: UIView, _ identifier: String) -> UIView? {
    descendants(view).first { $0.accessibilityIdentifier == identifier }
  }

  @MainActor
  private func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }
}

private final class HoldingAlertFixtureProtocol: URLProtocol {
  // 이 테스트 세션에만 등록된 네트워크 응답을 반환한다.
  static var reply: ((URLRequest) -> (Int, Data))?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url, let (code, data) = Self.reply?(request),
          let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)
    else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
