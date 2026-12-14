import XCTest

/// Снимки экранов для App Store: `make screenshots` (Scripts/store-screenshots.sh) запускает этот тест на каждом
/// языке приложения. Приложение открывается в демо-режиме (`-UIScreenshots`, только отладочная
/// сборка), каждый снимок — вложение теста с именем «номер-экран».
/// Язык — переменные окружения SCREENSHOT_LANG и SCREENSHOT_LOCALE (в xcodebuild — с приставкой TEST_RUNNER_).
final class StoreScreenshots: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    /// Главный экран: карта всех городов, сводка, итоги года.
    @MainActor
    func test1Home() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["home.trip"].firstMatch.waitForExistence(timeout: 30))
        settle(10)   // карта и обложки
        snap("1-home")
    }

    /// Страница поездки: обложка, цифры, карта с настоящей границей города.
    @MainActor
    func test2Trip() throws {
        let app = launch()
        let trip = app.buttons["home.trip"].firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 30))
        settle(3)
        trip.tap()
        settle(10)   // граница города с сервера
        snap("2-trip")
    }

    /// Страница страны: несколько городов с границами на одной карте.
    @MainActor
    func test3Country() throws {
        let app = launch()
        let italy = app.buttons["home.country.IT"].firstMatch
        XCTAssertTrue(italy.waitForExistence(timeout: 30))
        settle(3)
        italy.tap()
        settle(12)
        snap("3-country")
    }

    /// Атлас стран: «N из 195», части света.
    @MainActor
    func test4Countries() throws {
        let app = launch()
        let countries = app.buttons["home.countries"].firstMatch
        XCTAssertTrue(countries.waitForExistence(timeout: 30))
        settle(3)
        countries.tap()
        settle(6)
        snap("4-countries")
    }

    /// Карточка поездки для сторис.
    @MainActor
    func test5Card() throws {
        let app = launch()
        let trip = app.buttons["home.trip"].firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 30))
        settle(3)
        trip.tap()
        let share = app.buttons["trip.share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 30))
        settle(3)
        share.tap()
        settle(10)   // карточка рисуется вместе со снимком карты
        snap("5-card")
    }

    /// Итоги года.
    @MainActor
    func test6Year() throws {
        let app = launch()
        let recap = app.buttons["home.yearRecap"].firstMatch
        XCTAssertTrue(recap.waitForExistence(timeout: 30))
        settle(3)
        recap.tap()
        settle(10)
        snap("6-year")
    }

    // MARK: - Помощники

    @MainActor
    private func launch() -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        let language = environment["SCREENSHOT_LANG"] ?? "ru"
        let locale = environment["SCREENSHOT_LOCALE"] ?? "ru_RU"
        let app = XCUIApplication()
        app.launchArguments = ["-UIScreenshots", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()
        return app
    }

    private func settle(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    @MainActor
    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
