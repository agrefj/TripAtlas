import Foundation

/// Выбирает точки поездки, по которым спрашиваем город у геокодера.
///
/// Запросов можно делать меньше одного в секунду, поэтому на каждое фото их не хватит.
/// Раньше брались первые 30 точек по времени, не ближе 10 км друг к другу. На длинном
/// автопутешествии они кончались ещё по дороге, и дальние страны терялись, а маленькие
/// места рядом с маршрутом (Монако) поглощало первое же фото с трассы.
/// Теперь точки выбираются по числу фото: сначала места, где снимали много.
enum PlacePlanner {
    /// В таком месте (~1×1 км) снимали много: соседний город за 10 км его не поглотит.
    static let densePhotos = 10
    static let denseSpacingKm = 4.0
    static let spacingKm = 10.0
    /// Предел запросов на поездку; сверх него — только чтобы ни один район не остался без точки.
    static let limit = 60
    static let coverageKm = 40.0

    struct Anchor: Equatable {
        let photo: PhotoSample
        /// Сколько фото снято в той же ячейке.
        let weight: Int
    }

    static func anchors(_ photos: [PhotoSample]) -> [Anchor] {
        struct Cell: Hashable { let x: Int; let y: Int }
        // 0,01° — как в кэше геокодера.
        let cells = Dictionary(grouping: photos) {
            Cell(x: Int(($0.latitude * 100).rounded(.down)), y: Int(($0.longitude * 100).rounded(.down)))
        }
        let all = cells.values
            .map { (cell: [PhotoSample]) -> Anchor in
                let sorted = cell.sorted { $0.date < $1.date }
                return Anchor(photo: sorted[sorted.count / 2], weight: cell.count)
            }
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.photo.date < $1.photo.date }

        var kept: [Anchor] = []
        func add(_ anchor: Anchor, spacing: Double) {
            if !kept.contains(where: { $0.photo.distanceKm(to: anchor.photo) < spacing }) { kept.append(anchor) }
        }
        for anchor in all where anchor.weight >= densePhotos && kept.count < limit { add(anchor, spacing: denseSpacingKm) }
        for anchor in all where kept.count < limit { add(anchor, spacing: spacingKm) }
        for anchor in all { add(anchor, spacing: coverageKm) }
        return kept
    }

    // MARK: - Поездки из прошлых версий

    /// Точки, которые брали прошлые версии.
    static func legacyAnchors(_ photos: [PhotoSample]) -> [PhotoSample] {
        TripDetector.placeAnchors(photos, minSpacingKm: 10, limit: 30)
    }

    /// Места, которые прошлые версии пропустили: только их и нужно спросить у геокодера.
    static func missedAnchors(_ photos: [PhotoSample], legacy: [PhotoSample]) -> [PhotoSample] {
        anchors(photos).filter { anchor in
            let nearest = legacy.map { $0.distanceKm(to: anchor.photo) }.min() ?? .infinity
            return nearest > spacingKm || (anchor.weight >= densePhotos && nearest > denseSpacingKm)
        }.map(\.photo)
    }

    /// Добавляет в поездку пропущенные места и переносит в них ближайшие фото.
    ///
    /// Фото без города, рядом с которым прошлая версия точку брала, не трогаем: скорее всего,
    /// пользователь сам убрал это место («Я здесь не был»). `excluded` — убранные точно.
    static func absorb(photos: [PhotoSample], places: [Place], legacy: [PhotoSample],
                       missed: [(anchor: PhotoSample, place: Place?)], excluded: Set<String>) -> [Place] {
        let assigned = Set(places.flatMap { $0.assetIDs ?? [] })
        let inFlight = ZoneBuilder.inFlightIDs(photos)
        var moved: [String: (base: Place, ids: Set<String>)] = [:]

        for photo in photos where !inFlight.contains(photo.id) && !excluded.contains(photo.id) {
            let toLegacy = legacy.map { photo.distanceKm(to: $0) }.min() ?? .infinity
            guard let best = missed.min(by: { photo.distanceKm(to: $0.anchor) < photo.distanceKm(to: $1.anchor) }),
                  let place = best.place else { continue }
            let distance = photo.distanceKm(to: best.anchor)
            guard distance < toLegacy, distance <= ZoneBuilder.maxAssignKm else { continue }
            if !assigned.contains(photo.id) && toLegacy <= ZoneBuilder.maxAssignKm { continue }
            moved[place.id, default: (base: place, ids: [])].ids.insert(photo.id)
        }
        guard !moved.isEmpty else { return places }

        let samples = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let allMoved = moved.values.reduce(into: Set<String>()) { $0.formUnion($1.ids) }

        func zone(_ base: Place, _ ids: [String]) -> Place {
            ZoneBuilder.makeZone(base: base, photos: ids.compactMap { samples[$0] }.sorted { $0.date < $1.date })
        }

        var result: [Place] = []
        for place in places {
            let old = place.assetIDs ?? []
            let incoming = moved.removeValue(forKey: place.id)?.ids ?? []
            let ids = old.filter { !allMoved.contains($0) } + incoming
            if Set(ids) == Set(old) {
                result.append(place)
            } else if !ids.isEmpty {
                result.append(zone(place, ids))
            }
        }
        result += moved.values.map { zone($0.base, Array($0.ids)) }
        return result.sorted { ($0.firstVisit ?? .distantFuture) < ($1.firstVisit ?? .distantFuture) }
    }
}
