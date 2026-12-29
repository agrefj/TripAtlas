import XCTest
@testable import TripAtlas

final class PlacePlannerTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func photo(_ id: String, _ lat: Double, _ lon: Double, hour: Double) -> PhotoSample {
        PhotoSample(id: id, date: base.addingTimeInterval(hour * 3600), latitude: lat, longitude: lon)
    }

    /// Дорога на запад: 60 фото через ~20 км, потом 20 фото в Монако, до которого последняя точка — рядом.
    private var roadTrip: [PhotoSample] {
        let road = (0..<60).map { photo("road\($0)", 50, 30 - Double($0) * 0.28, hour: Double($0)) }
        let turbie = photo("turbie", 43.745, 7.400, hour: 70)          // трасса над Монако, ~2,5 км
        let menton = photo("menton", 43.775, 7.500, hour: 71)
        let monaco = (0..<20).map { photo("mc\($0)", 43.7345, 7.4205, hour: 72 + Double($0) * 0.1) }
        return road + [turbie, menton] + monaco
    }

    func testLongRoadTripKeepsItsFarEnd() {
        let old = PlacePlanner.legacyAnchors(roadTrip)
        XCTAssertFalse(old.contains { $0.id.hasPrefix("mc") })         // так терялось раньше
        let new = PlacePlanner.anchors(roadTrip)
        XCTAssertTrue(new.first?.photo.id.hasPrefix("mc") == true)     // где больше фото — первым
        for sample in roadTrip {
            XCTAssertTrue(new.contains { $0.photo.distanceKm(to: sample) <= ZoneBuilder.maxAssignKm }, sample.id)
        }
    }

    func testMissedPlaceIsAddedToOldTrip() {
        let photos = roadTrip
        let legacy = PlacePlanner.legacyAnchors(photos)
        let missed = PlacePlanner.missedAnchors(photos, legacy: legacy)
        XCTAssertTrue(missed.contains { $0.id.hasPrefix("mc") })

        var kyiv = Place(city: "Киев", country: "Украина", countryCode: "UA", latitude: 50, longitude: 30)
        kyiv.assetIDs = ["road0"]
        kyiv.firstVisit = base
        let monaco = Place(city: "Монако", country: "Монако", countryCode: "MC", latitude: 43.73, longitude: 7.42)
        let found = missed.map { (anchor: $0, place: $0.id.hasPrefix("mc") ? monaco : nil) }

        let result = PlacePlanner.absorb(photos: photos, places: [kyiv], legacy: legacy, missed: found, excluded: ["mc0"])
        XCTAssertEqual(result.compactMap(\.city), ["Киев", "Монако"])
        XCTAssertEqual(result[0], kyiv)
        XCTAssertGreaterThanOrEqual(result[1].assetIDs?.count ?? 0, 19)
        XCTAssertFalse(result[1].assetIDs?.contains("mc0") ?? true)    // убранное пользователем не возвращается
    }

    func testPlaceRemovedInOldVersionStaysRemoved() {
        // Одно место, точка там бралась, но города нет: значит, его убрали вручную.
        let photos = (0..<20).map { photo("p\($0)", 52.2, 21.0, hour: Double($0)) }
        let legacy = PlacePlanner.legacyAnchors(photos)
        XCTAssertTrue(PlacePlanner.missedAnchors(photos, legacy: legacy).isEmpty)
    }

    func testInterruptedCreationResumes() {
        let defaults = UserDefaults(suiteName: "PlacePlannerTests")!
        defaults.removePersistentDomain(forName: "PlacePlannerTests")
        let queue = PendingCreation(defaults: defaults)
        ["a", "b", "c", "gone"].forEach(queue.add)
        queue.finished("a")
        for _ in 0..<PendingCreation.maxAttempts { queue.started("c") }
        XCTAssertEqual(queue.resumable(among: ["a", "b", "c"]), ["b"])
    }
}
