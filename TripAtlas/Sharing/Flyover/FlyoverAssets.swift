import UIKit

/// Всё, что нужно для отрисовки кадров. Загружается один раз до рендера.
struct FlyoverAssets {
    /// От широких карт к детальным: сначала нижняя, она видна всегда.
    var layers: [MapLayer]
    var photos: [String: UIImage]
    var logo: UIImage?
    var plane: UIImage?
    var home: UIImage?
}

/// Текстовая часть ролика.
struct FlyoverInfo {
    let title: String
    let subtitle: String
    let flags: String
    let stats: [ShareStat]
}

@MainActor
enum FlyoverPreparation {

    /// Остановки ролика в хронологическом порядке. Если их слишком много —
    /// оставляем те, где больше всего фото.
    /// Остановки для итогов года с домом: дом → поездка → дом → … → дом.
    static func stops(for subject: ShareSubject, home: Coordinate?) async -> [FlyoverCity] {
        let visits = await stops(for: subject)
        guard case .year = subject.kind, let home else { return visits }

        let place = await GeocodingService.shared.place(latitude: home.latitude, longitude: home.longitude)
        let center = Mercator.project(home)
        let homeStop = FlyoverCity(
            name: place.city ?? L("Дом"),
            subtitle: L("🏠 Дом"),
            order: 0,
            center: center,
            rings: [],
            circles: [FlyoverCircle(center: center, radius: Mercator.units(km: 8, latitude: home.latitude))],
            photoIDs: [],
            photoDates: [],
            isHome: true
        )
        var result = [homeStop]
        for visit in visits {
            result.append(visit)
            result.append(homeStop)
        }
        return result
    }

    static func stops(for subject: ShareSubject) async -> [FlyoverCity] {
        let limit = subject.kind == .trip ? FlyoverScript.maxCities : FlyoverScript.maxTrips
        var stops = subject.stops.filter { !$0.places.isEmpty }
        if stops.count > limit {
            let ranked = stops.enumerated().sorted { $0.element.photoIDs.count > $1.element.photoIDs.count }
            let keep = Set(ranked.prefix(limit).map(\.offset))
            stops = stops.enumerated().filter { keep.contains($0.offset) }.map(\.element)
        }

        // Все границы разом: запросы идут по нескольку.
        let found = BoundaryStore.isEnabled
            ? await CityBoundaryService.boundaries(for: stops.flatMap(\.places).map {
                CityBoundaryService.Lookup(key: $0.id, latitude: $0.latitude, longitude: $0.longitude)
            })
            : [:]

        var result: [FlyoverCity] = []
        for (index, stop) in stops.enumerated() {
            var rings: [[CGPoint]] = []
            var circles: [FlyoverCircle] = []
            var weightedX = 0.0, weightedY = 0.0, weight = 0.0

            for place in stop.places {
                let center = Mercator.project(latitude: place.latitude, longitude: place.longitude)
                let w = Double(max(place.assetIDs?.count ?? place.photoCount ?? 1, 1))
                weightedX += Double(center.x) * w
                weightedY += Double(center.y) * w
                weight += w

                if case .found(let boundary) = found[place.id] {
                    for polygon in boundary.polygons {
                        rings.append(polygon.outer.map { Mercator.project($0) })
                        rings.append(contentsOf: polygon.holes.map { ring in ring.map { Mercator.project($0) } })
                    }
                } else {
                    circles.append(FlyoverCircle(center: center,
                                                 radius: Mercator.units(km: place.radiusKm ?? 3, latitude: place.latitude)))
                }
            }

            // Фото остановки: обложка города (или поездки) + равномерно по остальным.
            let first = stop.places.count == 1 ? stop.places[0].coverAssetID : nil
            let ids = ShareComposerModel.pickBest(stop.photoIDs, count: 3, scores: subject.scores, first: first)
            result.append(FlyoverCity(
                name: stop.name,
                subtitle: stop.subtitle,
                order: index + 1,
                center: CGPoint(x: weightedX / weight, y: weightedY / weight),
                rings: rings,
                circles: circles,
                photoIDs: ids,
                photoDates: ids.map { subject.assetDates[$0] }
            ))
        }
        return result
    }

    static func info(for subject: ShareSubject) -> FlyoverInfo {
        FlyoverInfo(title: subject.title, subtitle: subject.subtitle, flags: subject.flags, stats: subject.stats)
    }

    /// Снимки карты и фото. `progress` — от 0 до 1. Без нижней карты ролик был бы чёрным, поэтому тогда — `nil`.
    static func assets(for script: FlyoverScript, loadPhotos: Bool, quality: FlyoverQuality,
                       progress: @escaping (Double) -> Void) async -> FlyoverAssets? {
        let (base, overview) = wideMaps(for: script)
        var plans: [(CGRect, CGSize)] = [(base, FlyoverMap.maxSize)]
        if overview != base { plans.append((overview, FlyoverMap.maxSize)) }
        // Дом повторяется много раз, а перелёты «туда» и «обратно» совпадают — снимаем каждый один раз.
        var seen = Set<String>()
        func key(_ c: FlyoverCity) -> String { "\(c.center.x),\(c.center.y)" }
        for (i, city) in script.cities.enumerated() {
            if seen.insert(key(city)).inserted {
                plans.append((expand(city.camera.rect, by: 1.45), FlyoverMap.maxSize))
            }
            if i > 0 {
                let previous = script.cities[i - 1]
                let pairKey = [key(previous), key(city)].sorted().joined(separator: "|")
                if seen.insert(pairKey).inserted {
                    let pair = previous.camera.rect.union(city.camera.rect)
                    let rect = fit(pair, scale: 1.3)
                    // На дальнем перелёте снимок почти не чётче обзора — обходимся без него.
                    let sharper = (1080 / rect.width) / (FlyoverMap.maxSize.width / overview.width)
                    if sharper > 1.2 { plans.append((rect, CGSize(width: 1080, height: 1920))) }
                }
            }
        }

        let photoIDs: [String] = loadPhotos ? script.cities.flatMap(\.photoIDs).uniqued() : []
        guard let loaded = await load(plans: plans, photoIDs: photoIDs, quality: quality, progress: progress) else { return nil }

        let plane = UIImage(systemName: "airplane",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .bold))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let home = UIImage(systemName: "house.fill",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold))?
            .withTintColor(UIColor(Theme.rose), renderingMode: .alwaysOriginal)
        return FlyoverAssets(layers: loaded.layers, photos: loaded.photos, logo: UIImage(named: "ShareLogo"), plane: plane, home: home)
    }

    /// Нижняя карта — под всем, что увидит камера, — и обзор почётче для вступления и финала.
    /// Если одной карты хватает на весь ролик, это одна и та же карта.
    static func wideMaps(for script: FlyoverScript) -> (base: CGRect, overview: CGRect) {
        let frame = script.overview.rect, seen = expand(script.visibleRect, by: 1.02)
        // Запас вокруг обзора — такой, чтобы карта по возможности поместилась в один снимок, без стыков.
        let single = expand(frame, by: min(1.6, FlyoverMap.maxSpan.height / frame.height))
        guard !single.contains(seen) else { return (single, single) }
        let overview = expand(frame, by: 1.6)
        let base = overview.union(seen)
        // Во сколько раз нижняя карта менее подробна, чем обзор.
        let softer = max(base.width / overview.width, base.height / overview.height)
        return (base, softer > 1.05 ? overview : base)
    }

    // MARK: - Загрузка

    private enum Loaded: Sendable {
        case layer(Int, MapLayer?)
        case photo(String, UIImage?)
    }

    /// Снимки карты — по нескольку сразу. Фото — все разом: они маленькие, и ожидание iCloud
    /// тогда ограничено одним таймаутом на все, а не на каждое. Первый план — нижняя карта: без неё — `nil`,
    /// а без детального снимка ролик обойдётся.
    private static func load(plans: [(CGRect, CGSize)], photoIDs: [String], quality: FlyoverQuality,
                             progress: @escaping (Double) -> Void) async -> (layers: [MapLayer], photos: [String: UIImage])? {
        let total = Double(plans.count + photoIDs.count)
        let scale = quality.scale
        let side: CGFloat = 420 * scale
        var base: MapLayer?
        var details: [MapLayer] = []
        var photos: [String: UIImage] = [:]
        var done = 0.0

        return await withTaskGroup(of: Loaded.self) { group in
            for id in photoIDs {
                group.addTask { .photo(id, await photo(id, side: side)) }
            }
            var next = 0
            func startNext() {
                guard next < plans.count, !Task.isCancelled else { return }
                let index = next, (rect, limit) = plans[next]
                group.addTask { .layer(index, await FlyoverMap.layer(rect, limit: limit, scale: scale)) }
                next += 1
            }
            for _ in 0..<quality.parallelLoads { startNext() }
            while let item = await group.next() {
                switch item {
                case .photo(let id, let image):
                    photos[id] = image
                case .layer(0, let layer):
                    guard let layer else {
                        group.cancelAll()
                        return nil
                    }
                    base = layer
                    startNext()
                case .layer(_, let layer):
                    if let layer { details.append(layer) }
                    startNext()
                }
                done += 1
                progress(done / total)
            }
            // От широких карт к детальным.
            return base.map { ([$0] + details.sorted { $0.rect.width > $1.rect.width }, photos) }
        }
    }

    /// Фото из iCloud ждём недолго: лучше взять превью с телефона, чем держать весь ролик.
    private static func photo(_ id: String, side: CGFloat) async -> UIImage? {
        guard let image = await ImageLoader.shared.quickImage(for: id, targetSize: CGSize(width: side, height: side),
                                                              timeout: 6) else { return nil }
        return await Task.detached(priority: .userInitiated) { FlyoverImages.square(image, side: side) }.value
    }

    // MARK: - Прямоугольники

    private static func expand(_ rect: CGRect, by k: Double) -> CGRect {
        let w = Double(rect.width) * k, h = Double(rect.height) * k
        return CGRect(x: Double(rect.midX) - w / 2, y: Double(rect.midY) - h / 2, width: w, height: h)
    }

    /// Прямоугольник 9:16, в который `rect` помещается с запасом.
    private static func fit(_ rect: CGRect, scale: Double) -> CGRect {
        let w = max(Double(rect.width), Double(rect.height) / FlyCamera.aspect) * scale
        let h = w * FlyCamera.aspect
        return CGRect(x: Double(rect.midX) - w / 2, y: Double(rect.midY) - h / 2, width: w, height: h)
    }
}
