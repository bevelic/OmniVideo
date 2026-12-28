import XCTest

final class UserFlow: XCTestCase {
  @MainActor func testLoginErrorRoutesToFailedSiteAndExplicitRetry() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let field = app.textFields["mediaURL"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("http://127.0.0.1:39671/members.mp4?take=" + String(UUID().uuidString.prefix(8)))
    app.buttons["addDownload"].tap()
    let configure = app.buttons["configureAuthentication"].firstMatch
    XCTAssertTrue(configure.waitForExistence(timeout: 15))
    configure.tap()
    let site = app.textFields.matching(
      NSPredicate(format: "placeholderValue == %@", "media.example.org")
    ).firstMatch
    XCTAssertTrue(site.waitForExistence(timeout: 5))
    XCTAssertEqual(site.value as? String, "127.0.0.1")
    app.buttons["siteLogin"].tap()
    XCTAssertTrue(app.buttons["saveSiteLogin"].waitForExistence(timeout: 8))
    app.buttons["取消"].firstMatch.tap()
    XCTAssertTrue(site.waitForExistence(timeout: 5))
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(configure.waitForExistence(timeout: 5))
    configure.tap()
    let retry = app.buttons["重试此任务"].firstMatch
    XCTAssertTrue(retry.waitForExistence(timeout: 5))
    retry.tap()
    let saved = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已保存"))
      .firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 15))
    XCTAssertFalse(configure.exists)
  }

  @MainActor func testNetworkSettings() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let settings = app.buttons["设置"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 10))
    settings.tap()
    let network = app.buttons["networkSettings"].firstMatch
    XCTAssertTrue(network.waitForExistence(timeout: 5))
    network.tap()
    XCTAssertTrue(app.staticTexts["www.youtube.com"].waitForExistence(timeout: 5))
    app.segmentedControls.buttons["网络代理"].tap()
    XCTAssertTrue(app.buttons["应用代理设置"].waitForExistence(timeout: 5))
    app.segmentedControls.buttons["站点认证"].tap()
    XCTAssertTrue(app.staticTexts["www.youtube.com"].waitForExistence(timeout: 5))
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(network.waitForExistence(timeout: 5))
  }

  @MainActor func testCustomizeHome() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let allSites = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "全部平台")).firstMatch
    XCTAssertTrue(allSites.waitForExistence(timeout: 10))
    allSites.tap()
    let unpin = app.buttons["从首页移除YouTube"]
    XCTAssertTrue(unpin.waitForExistence(timeout: 5))
    unpin.tap()
    XCTAssertTrue(app.buttons["固定到首页YouTube"].waitForExistence(timeout: 5))
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(allSites.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["YouTube"].exists)
    app.terminate()
    app.launch()
    app.tabBars.buttons["下载"].tap()
    XCTAssertTrue(allSites.waitForExistence(timeout: 10))
    allSites.tap()
    let pin = app.buttons["固定到首页YouTube"]
    XCTAssertTrue(pin.waitForExistence(timeout: 5))
    pin.tap()
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(app.buttons["YouTube"].waitForExistence(timeout: 5))
  }

  @MainActor func testDestinationAndTabs() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let destination = app.buttons["destinationPicker"].firstMatch
    XCTAssertTrue(destination.waitForExistence(timeout: 10))
    destination.tap()
    XCTAssertTrue(app.buttons["addWebDAV"].waitForExistence(timeout: 5))
    app.buttons["keepLocal"].tap()
    let field = app.textFields["mediaURL"]
    field.tap()
    field.typeText("http://127.0.0.1:39671/lesson.html")
    app.buttons["addDownload"].tap()
    let tabs = app.buttons["webTabs"]
    XCTAssertTrue(tabs.waitForExistence(timeout: 8))
    tabs.tap()
    app.buttons["newWebTab"].tap()
    XCTAssertTrue(tabs.waitForExistence(timeout: 5))
    tabs.tap()
    let close = app.buttons.matching(identifier: "closeWebTab")
    XCTAssertTrue(close.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(close.count, 2)
    close.firstMatch.tap()
    XCTAssertEqual(close.count, 1)
  }

  @MainActor func testBrowserDownload() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let field = app.textFields["mediaURL"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("http://127.0.0.1:39671/lesson.html")
    app.buttons["addDownload"].tap()
    let action = app.buttons["inspectWeb"]
    XCTAssertTrue(action.waitForExistence(timeout: 10))
    let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: action)
    wait(for: [ready], timeout: 15)
    action.tap()
    let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "clip.mp4")).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 10))
    item.tap()
    XCTAssertTrue(app.staticTexts["摄影教程"].firstMatch.waitForExistence(timeout: 5))
    let start = app.buttons["开始下载"]
    XCTAssertTrue(start.waitForExistence(timeout: 8))
    start.tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已保存")).firstMatch
        .waitForExistence(timeout: 20))
  }
  @MainActor func testSubscriptionKeywordsApplyOnSaveAndRelaunch() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["订阅"].tap()
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "添加订阅")).firstMatch.tap()
    let source = app.textFields["feedURL"]
    source.tap()
    source.typeText("http://127.0.0.1:39671/music.xml\n")
    let exclusion = app.textFields["excludeKeywords"]
    exclusion.tap()
    exclusion.typeText("VLOG/Backstage\n")
    app.buttons["保存"].firstMatch.tap()
    let concert = app.staticTexts["Official Concert"].firstMatch
    let vlog = app.staticTexts["Official Vlog"].firstMatch
    let studio = app.staticTexts["Official Backstage"].firstMatch
    XCTAssertTrue(concert.waitForExistence(timeout: 8))
    XCTAssertFalse(vlog.exists)
    XCTAssertFalse(studio.exists)
    app.buttons["toggleRules"].tap()
    XCTAssertTrue(vlog.waitForExistence(timeout: 5))
    XCTAssertTrue(studio.exists)
    app.terminate()
    app.launch()
    app.tabBars.buttons["订阅"].tap()
    XCTAssertTrue(concert.waitForExistence(timeout: 8))
    XCTAssertFalse(vlog.exists)
    XCTAssertFalse(studio.exists)
  }

  @MainActor func testDownloadAndReopen() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["OV_UI_TEST"] = UUID().uuidString
    app.launch()
    app.tabBars.buttons["下载"].tap()
    let field = app.textFields["mediaURL"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    take("Start")
    field.tap()
    field.typeText("http://127.0.0.1:39671/clip.mp4")
    app.buttons["addDownload"].tap()
    let saved = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已保存"))
      .firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 20))
    app.terminate()
    app.launch()
    app.tabBars.buttons["队列"].tap()
    XCTAssertTrue(saved.waitForExistence(timeout: 10))
    app.tabBars.buttons["媒体库"].tap()
    app.staticTexts["clip"].firstMatch.tap()
    XCTAssertTrue(app.buttons["导出副本"].waitForExistence(timeout: 5))
    take("Studio")
    if !app.buttons["导出副本"].isHittable { app.swipeUp() }
    app.buttons["导出副本"].tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已导出")).firstMatch
        .waitForExistence(timeout: 15))
    app.buttons["完成"].firstMatch.tap()
    app.tabBars.buttons["订阅"].tap()
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "添加订阅")).firstMatch.tap()
    let source = app.textFields["feedURL"]
    XCTAssertTrue(source.waitForExistence(timeout: 5))
    take("Subscriptions")
    source.tap()
    source.typeText("http://127.0.0.1:39671/feed.xml\n")
    let history = app.switches["包含当前列表的历史条目"].firstMatch
    history.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertEqual(history.value as? String, "1")
    app.swipeUp()
    let preview = app.buttons["预演规则"]
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    preview.tap()
    app.swipeUp()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "摄影工作室")).firstMatch
        .waitForExistence(timeout: 5))
    take("Preview")
    app.buttons["保存"].firstMatch.tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "摄影工作室")).firstMatch
        .waitForExistence(timeout: 5))
  }
  @MainActor private func take(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.lifetime = .keepAlways
    shot.name = name
    add(shot)
  }
}
