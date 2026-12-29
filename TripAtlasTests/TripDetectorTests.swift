import XCTest
@testable import TripAtlas

final class TripDetectorTests: XCTestCase {

    private let moscow = (55.7558, 37.6173)
    private let paris = (48.8566, 2.3522)
    private let rome = (41.9028, 12.4964)
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func sample(_ id: String, _ place: (Double, Double), dayOffset: Double, jitter: Double = 0) -> PhotoSample {
        PhotoSample(id: id, date: base.addingTimeInterval(dayOffset * 86_400),
                    latitude: place.0 + jitter, longitude: place.1 + jitter)
    }

    /// 40 дней дома с фото каждый день.
    private func homeDays(_ range: ClosedRange<Int>) -> [PhotoSample] {
        range.map { sample("home-\($0)", moscow, dayOffset: Double($0), jitter: Double($0 % 3) * 0.001) }
    }

    func testDetectsSingleTrip() {
        var photos = homeDays(0...19)
        photos += (0..<10).map { sample("paris-\($0)", paris, dayOffset: 20 + Double($0) * 0.4, jitter: Double($0) * 0.002) }
        photos += homeDays(25...40)

        let trips = TripDetector().detect(photos)
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips.first?.photos.count, 10)
        XCTAssertEqual(trips.first?.id, "paris-0")
    }

    func testManualHomeOverridesDetected() {
        // По фото дом — Москва, но пользователь указал Париж: Москва становится поездкой, Париж — нет.
        var photos = homeDays(0...19)
        photos += (0..<10).map { sample("paris-\($0)", paris, dayOffset: 20 + Double($0) * 0.4, jitter: Double($0) * 0.002) }

        var config = TripDetector.Config()
        config.manualHome = Coordinate(latitude: paris.0, longitude: paris.1)
        let (trips, report) = TripDetector(config: config).detectWithReport(photos)
        XCTAssertEqual(trips.map(\.id), ["home-0"])
        XCTAssertEqual(report.homes.manual, true)
    }

    func testSplitsTripsSeparatedByHome() {
        var photos = homeDays(0...19)
        photos += (0..<6).map { sample("paris-\($0)", paris, dayOffset: 20 + Double($0) * 0.3) }
        photos += [sample("home-x", moscow, dayOffset: 22.5)]
        photos += (0..<6).map { sample("rome-\($0)", rome, dayOffset: 23.5 + Double($0) * 0.3) }
        photos += homeDays(26...40)

        let trips = TripDetector().detect(photos)
        XCTAssertEqual(trips.map(\.id), ["paris-0", "rome-0"])
    }

    func testIgnoresTooSmallTrips() {
        var photos = homeDays(0...19)
        photos += (0..<3).map { sample("paris-\($0)", paris, dayOffset: 20 + Double($0) * 0.1) }
        photos += homeDays(21...40)

        XCTAssertTrue(TripDetector().detect(photos).isEmpty)
    }

    func testPlaceAnchorsAreSpaced() {
        let photos = (0..<20).map { sample("p\($0)", paris, dayOffset: Double($0) * 0.01, jitter: Double($0) * 0.0005) }
        XCTAssertEqual(TripDetector.placeAnchors(photos).count, 1)
    }

    func testDetectionReportExplainsWhatHappened() {
        var photos = homeDays(0...19)
        photos += (0..<10).map { sample("paris-\($0)", paris, dayOffset: 20 + Double($0) * 0.4, jitter: Double($0) * 0.002) }
        photos += homeDays(25...30)
        photos += (0..<2).map { sample("rome-\($0)", rome, dayOffset: 31 + Double($0) * 0.1) }   // мало фото
        photos += homeDays(33...40)

        let (trips, report) = TripDetector().detectWithReport(photos)
        let year = Calendar.current.component(.year, from: base)
        let stats = report.years.values.reduce(into: DetectionReport.Year()) {
            $0.samples += $1.samples; $0.away += $1.away; $0.trips += $1.trips; $0.droppedSmall += $1.droppedSmall
        }

        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(stats.samples, photos.count)
        XCTAssertEqual(stats.away, 12)
        XCTAssertEqual(stats.trips, 1)
        XCTAssertEqual(stats.droppedSmall, 1)
        XCTAssertNotNil(report.homes.global)
        XCTAssertGreaterThanOrEqual(report.homes.global?.days ?? 0, 20)
        XCTAssertNotNil(report.years[year])
    }

    func testHintsPointAtLimitedAccessAndMissingLocations() {
        var report = ScanReport()
        report.access = "limited"
        report.library.total = 100
        report.library.withLocation = 10
        // Ограниченный доступ, мало геометок, дом не найден (и совет указать его вручную) —
        // тексты зависят от языка, проверяем суть.
        XCTAssertEqual(report.hints.count, 4)
        XCTAssertTrue(report.hints[0].contains("100"))
        XCTAssertTrue(report.hints[1].contains("10"))
    }
}
