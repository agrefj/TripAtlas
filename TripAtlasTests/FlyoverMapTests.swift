import UIKit
import XCTest
@testable import TripAtlas

/// Карта под роликом: закрывает всё, что видит камера, и укладывается в ограничения MapKit.
@MainActor
final class FlyoverMapTests: XCTestCase {

    private let routes: [String: [(Double, Double)]] = [
        "один город": [(41.9, 12.5)],
        "соседние города": [(41.9, 12.5), (43.77, 11.25), (45.44, 12.33)],
        "с севера на юг": [(52.52, 13.4), (41.9, 12.5)],
        "с запада на восток": [(55.75, 37.62), (55.79, 49.1)],
        "по Италии": [(44.41, 8.93), (41.9, 12.5), (39.22, 9.12)],
        "на Канары": [(55.75, 37.62), (28.3, -16.5)],
        "из Мадрида в Дубай": [(40.42, -3.7), (25.2, 55.27)],
        "туда и обратно": [(55.75, 37.62), (43.6, 39.73), (55.75, 37.62)],
        "через океан": [(55.75, 37.62), (40.71, -74.0), (55.75, 37.62)],
        "вокруг света": [(21.3, -157.86), (-36.85, 174.76), (35.68, 139.69), (37.77, -122.42)],
        "у 180-го меридиана": [(-36.85, 174.76), (-18.14, 178.44)],
        "у полюса": [(78.22, 15.65), (-54.8, -68.3)],
    ]

    private func script(_ places: [(Double, Double)], pace: FlyoverPace = .calm) -> FlyoverScript {
        FlyoverScript(cities: places.enumerated().map { i, place in
            let center = Mercator.project(latitude: place.0, longitude: place.1)
            return FlyoverCity(name: "\(i)", subtitle: nil, order: i + 1, center: center, rings: [],
                               circles: [FlyoverCircle(center: center, radius: Mercator.units(km: 6, latitude: place.0))],
                               photoIDs: [], photoDates: [])
        }, pace: pace)
    }

    func testMapIsUnderCameraInEveryFrame() {
        for (name, places) in routes {
            for pace in FlyoverPace.allCases {
                let script = script(places, pace: pace)
                let (base, overview) = FlyoverPreparation.wideMaps(for: script)
                let uncovered = (0..<script.frameCount).filter { !base.contains(script.camera(at: Double($0) / 30).rect) }
                XCTAssertTrue(uncovered.isEmpty, "\(name): карта не закрывает кадры \(uncovered)")
                // Во вступлении и финале видна карта почётче: лишнего вокруг кадра на ней немного.
                XCTAssertTrue(base.contains(overview), name)
                XCTAssertTrue(overview.contains(script.camera(at: 0).rect), name)
                XCTAssertTrue(overview.contains(script.camera(at: script.duration).rect), name)
                XCTAssertLessThan(overview.width, script.overview.rect.width * 1.7, name)
                XCTAssertLessThan(overview.height, script.overview.rect.height * 1.7, name)
            }
        }
    }

    /// Лишние снимки — только там, где без них не обойтись: на стыках режутся названия городов.
    func testOrdinaryTripNeedsOneWideMap() throws {
        for name in ["один город", "с запада на восток", "на Канары", "из Мадрида в Дубай"] {
            let maps = FlyoverPreparation.wideMaps(for: script(try XCTUnwrap(routes[name])))
            XCTAssertEqual(maps.base, maps.overview, name)
            XCTAssertEqual(FlyoverMap.plan(maps.base)?.pieces.count, 1, name)
            XCTAssertEqual(FlyoverMap.plan(maps.base)?.size, FlyoverMap.maxSize, name)
        }
    }

    /// MapKit не создаёт снимок со стороной больше 8192 пикселей (при масштабе экрана ×3) и не показывает больше половины мира.
    func testSnapshotsFitMapKitLimits() throws {
        for (name, places) in routes {
            let maps = FlyoverPreparation.wideMaps(for: script(places))
            for rect in [maps.base, maps.overview] {
                let plan = try XCTUnwrap(FlyoverMap.plan(rect), name)
                for piece in plan.pieces {
                    XCTAssertLessThanOrEqual(max(piece.frame.width, piece.frame.height) * 3, 8192, name)
                    XCTAssertLessThanOrEqual(piece.rect.width, 0.5, name)   // измерено на iOS 26.5
                    XCTAssertLessThanOrEqual(piece.rect.height, 0.536, name)
                    XCTAssertGreaterThanOrEqual(piece.rect.minY, 0, name)
                    XCTAssertLessThanOrEqual(piece.rect.maxY, 1, name)
                }
            }
        }
    }

    func testPiecesCoverWholeMapAndHideLogos() throws {
        let rect = CGRect(x: -0.3, y: -0.9, width: 1.6, height: 2.8)
        let plan = try XCTUnwrap(FlyoverMap.plan(rect))
        XCTAssertGreaterThan(plan.pieces.count, 4)
        // Карта есть только между полюсами.
        let top = plan.filled.lowerBound * plan.size.height, bottom = plan.filled.upperBound * plan.size.height
        XCTAssertEqual(plan.filled.lowerBound, 0.905 / 2.8, accuracy: 0.001)
        XCTAssertEqual(plan.filled.upperBound, 1.895 / 2.8, accuracy: 0.001)
        for x in stride(from: 0.5, to: plan.size.width, by: 7) {
            for y in stride(from: top + 0.5, to: bottom, by: 7) {
                XCTAssertTrue(plan.pieces.contains { $0.frame.contains(CGPoint(x: x, y: y)) }, "дыра в \(x), \(y)")
            }
        }
        // Место куска на карте соответствует тому, что на нём снято.
        let k = plan.size.width / rect.width
        for piece in plan.pieces {
            XCTAssertEqual((piece.rect.minX - rect.minX) * k, piece.frame.minX, accuracy: 1)
            XCTAssertEqual((piece.rect.minY - rect.minY) * k, piece.frame.minY, accuracy: 1)
        }
        // Логотип в левом нижнем углу куска закрывают следующие; остаётся один — в углу всей карты.
        let visible = plan.pieces.indices.filter { i in
            let frame = plan.pieces[i].frame
            let logo = CGRect(x: frame.minX, y: frame.maxY - 30, width: 70, height: 30)
            return !plan.pieces[(i + 1)...].contains { $0.frame.contains(logo) }
        }
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(plan.pieces[visible[0]].frame.minX, 0)
        XCTAssertEqual(plan.pieces[visible[0]].frame.maxY, bottom, accuracy: 0.001)
    }

    func testMapIsPlannedAtThePoles() throws {
        for latitude in [90.0, 78, -89] {
            let maps = FlyoverPreparation.wideMaps(for: script([(latitude, 15)]))
            XCTAssertFalse(try XCTUnwrap(FlyoverMap.plan(maps.base), "\(latitude)").pieces.isEmpty)
        }
    }

    /// За полюсом продолжаются крайние цвета карты: сверху и снизу нет чёрных полос.
    func testColorsContinuePastPoles() throws {
        let map = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40), format: FlyoverImages.format(opaque: true)).image {
            UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
            UIColor.white.setFill(); $0.fill(CGRect(x: 0, y: 20, width: 40, height: 20))
        }
        let data = try XCTUnwrap(FlyoverImages.encodeMap([(map, CGRect(x: 0, y: 0.25, width: 1, height: 0.5))], filled: 0.25...0.75,
                                                         pixelSize: CGSize(width: 40, height: 80)))
        let image = try XCTUnwrap(FlyoverImages.decodeMap(data)?.cgImage)
        func color(y: Int) throws -> (red: Int, blue: Int) {
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data   // BGRX
            let i = y * image.bytesPerRow + 20 * 4
            return (Int(bytes[i + 2]), Int(bytes[i]))
        }
        for y in [1, 10, 25] {
            XCTAssertLessThan(try color(y: y).red, 40, "строка \(y)")
            XCTAssertGreaterThan(try color(y: y).blue, 180, "строка \(y)")
        }
        for y in [55, 70, 78] { XCTAssertGreaterThan(try color(y: y).red, 180, "строка \(y)") }
    }

    func testRetryStopsAtFirstSuccess() async {
        var attempts = 0
        let result = await FlyoverMap.retrying(pauses: [.zero, .zero, .zero]) { () -> Int? in
            attempts += 1
            return attempts == 3 ? attempts : nil
        }
        XCTAssertEqual(result, 3)
        XCTAssertEqual(attempts, 3)
    }

    func testRetryGivesUp() async {
        var attempts = 0
        let result = await FlyoverMap.retrying(pauses: [.zero, .zero]) { () -> Int? in
            attempts += 1
            return nil
        }
        XCTAssertNil(result)
        XCTAssertEqual(attempts, 3)
    }

    func testNoRetryAfterLongWait() async {
        var attempts = 0
        let result = await FlyoverMap.retrying(pauses: [.zero, .zero], patience: .milliseconds(20)) { () -> Int? in
            attempts += 1
            try? await Task.sleep(for: .milliseconds(500))
            return nil
        }
        XCTAssertNil(result)
        XCTAssertEqual(attempts, 1)
    }

    func testCancelledRetryDoesNotWait() async {
        let started = Date()
        let task = Task { await FlyoverMap.retrying(pauses: [.seconds(60)]) { () -> Int? in nil } }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }
}
