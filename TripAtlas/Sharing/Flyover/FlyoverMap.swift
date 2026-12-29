import MapKit
import OSLog
import UIKit

/// Снимки карты для ролика.
///
/// У `MKMapSnapshotter` есть два ограничения, которых нет в документации:
/// — Снимок не создаётся, если его сторона в пикселях больше 8192. Мы просим масштаб 1, но пока iOS
///   не загрузила для него ресурсы карты (первый ролик на телефоне), молча берётся масштаб экрана, то есть ×3.
/// — Карта отдаляется примерно до половины мира. Если попросить больше, придёт только середина.
enum FlyoverMap {
    /// Наибольший снимок: 2688 × 3 < 8192.
    static let maxSize = CGSize(width: 1512, height: 2688)
    /// Какую часть мира просим на одном снимке. На iOS 26.5 предел — 0,5 в ширину и 0,536 в высоту.
    /// Высоту берём почти до предела: чем меньше стыков, тем реже на них режутся названия городов.
    static let maxSpan = CGSize(width: 0.45, height: 0.52)
    /// Насколько кусок широкой карты заходит на соседей. Больше логотипа «Maps» в углу снимка.
    static let overlap = CGSize(width: 80, height: 32)
    /// Где карта есть по вертикали: дальше — полюса.
    static let world: ClosedRange<CGFloat> = 0.005...0.995

    /// Кусок карты: что снять (в Меркаторе) и куда положить (в точках общей карты).
    struct Piece: Sendable {
        let rect: CGRect
        let frame: CGRect
    }

    /// Размер карты в точках, её куски и доля высоты, которую они занимают (меньше 0…1, если карта заходит за полюс).
    struct Plan: Sendable {
        let size: CGSize
        let pieces: [Piece]
        let filled: ClosedRange<CGFloat>
    }

    /// Карта под всем `rect`. Если не загрузился хотя бы один кусок, карты нет.
    @MainActor
    static func layer(_ rect: CGRect, limit: CGSize = maxSize, scale: CGFloat, span: CGSize = maxSpan) async -> MapLayer? {
        guard let plan = plan(rect, limit: limit, span: span), let shots = await shoot(plan) else { return nil }

        // Предел отдаления не описан и на другой версии iOS может быть меньше: пришло не всё — один раз режем мельче.
        let isShort = zip(plan.pieces, shots).contains { piece, shot in
            !shot.rect.insetBy(dx: -piece.rect.width * 0.01, dy: -piece.rect.height * 0.01).contains(piece.rect)
        }
        if isShort, span.width >= maxSpan.width {
            return await layer(rect, limit: limit, scale: scale, span: CGSize(width: span.width / 2, height: span.height / 2))
        }

        // Кладём туда, где снимок оказался на самом деле: MapKit мог слегка подогнать регион.
        let whole = shots.count == 1 && plan.filled == 0...1 ? shots[0].rect : rect
        let parts = shots.map { shot in
            (image: shot.image, place: CGRect(x: (shot.rect.minX - whole.minX) / whole.width, y: (shot.rect.minY - whole.minY) / whole.height,
                                              width: shot.rect.width / whole.width, height: shot.rect.height / whole.height))
        }
        let pixels = CGSize(width: (plan.size.width * scale).rounded(), height: (plan.size.height * scale).rounded())
        // Сжимаем не на главном потоке, чтобы интерфейс не подтормаживал.
        let data = await Task.detached(priority: .userInitiated) {
            FlyoverImages.encodeMap(parts, filled: plan.filled, pixelSize: pixels)
        }.value
        return data.map { MapLayer(data: $0, rect: whole) }
    }

    /// Снимки всех кусков, не больше трёх одновременно.
    @MainActor
    private static func shoot(_ plan: Plan) async -> [Shot]? {
        await withTaskGroup(of: (Int, Shot?).self) { group in
            var next = 0
            func startNext() {
                guard next < plan.pieces.count else { return }
                let index = next, piece = plan.pieces[next]
                group.addTask { (index, await retrying { await shoot(piece.rect, size: piece.frame.size) }) }
                next += 1
            }
            for _ in 0..<3 { startNext() }

            var shots: [Int: Shot] = [:]
            for await (index, shot) in group {
                guard let shot, !Task.isCancelled else {
                    group.cancelAll()
                    return nil
                }
                shots[index] = shot
                startNext()
            }
            return plan.pieces.indices.compactMap { shots[$0] }
        }
    }

    /// Куски заходят на соседей справа и снизу, а порядок — сверху вниз и справа налево: следующий кусок
    /// закрывает стык и логотип предыдущего. Остаётся один логотип, внизу слева, как на обычном снимке.
    static func plan(_ rect: CGRect, limit: CGSize = maxSize, span: CGSize = maxSpan) -> Plan? {
        // За полюсами карты нет, а по горизонтали мир повторяется.
        let top = max(rect.minY, world.lowerBound), bottom = min(rect.maxY, world.upperBound)
        guard rect.width > 0, bottom > top else { return nil }
        let density = min(limit.width / rect.width, limit.height / rect.height)   // точек на единицу Меркатора

        func cuts(from start: CGFloat, to end: CGFloat, span: CGFloat, overlap: CGFloat) -> [ClosedRange<CGFloat>] {
            let length = end - start, most = span * density
            // Пиксель запаса, чтобы округление не добавляло лишний кусок.
            guard length > most + 1 else { return [start...end] }
            let count = (length / max(most - overlap, 1)).rounded(.up)
            return (0..<Int(count)).map { i in
                let from = (length * CGFloat(i) / count).rounded(), to = (length * CGFloat(i + 1) / count).rounded()
                return (start + from)...(start + min(to + overlap, length))
            }
        }
        let size = CGSize(width: (rect.width * density).rounded(), height: (rect.height * density).rounded())
        let columns = cuts(from: 0, to: size.width, span: span.width, overlap: overlap.width)
        let rows = cuts(from: ((top - rect.minY) * density).rounded(), to: ((bottom - rect.minY) * density).rounded(),
                        span: span.height, overlap: overlap.height)
        let pieces = rows.flatMap { y in
            columns.reversed().map { x in
                let frame = CGRect(x: x.lowerBound, y: y.lowerBound,
                                   width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
                return Piece(rect: CGRect(x: rect.minX + frame.minX / density, y: rect.minY + frame.minY / density,
                                          width: frame.width / density, height: frame.height / density),
                             frame: frame)
            }
        }
        guard let first = rows.first, let last = rows.last, last.upperBound > first.lowerBound else { return nil }
        return Plan(size: size, pieces: pieces, filled: (first.lowerBound / size.height)...(last.upperBound / size.height))
    }

    /// Повторяет попытку после сбоя сети. Без связи MapKit может ждать больше минуты,
    /// поэтому после `patience` новых попыток нет: лучше показать ошибку. Отмена прерывает ожидание.
    static func retrying<T>(pauses: [Duration] = [.seconds(0.5), .seconds(1.5), .seconds(3)],
                            patience: Duration = .seconds(20), _ attempt: () async -> T?) async -> T? {
        let isPatient = OSAllocatedUnfairLock(initialState: true)
        let limit = Task {
            try await working(for: patience)
            isPatient.withLock { $0 = false }
        }
        defer { limit.cancel() }
        if let result = await attempt() { return result }
        for pause in pauses where isPatient.withLock({ $0 }) {
            try? await Task.sleep(for: pause)
            if Task.isCancelled { return nil }
            if let result = await attempt() { return result }
        }
        return nil
    }

    /// Ждёт, пока приложение проработает `time`. По часам считать нельзя: свёрнутое приложение iOS останавливает,
    /// а после возвращения MapKit начинает снимки заново. Отлучка съедает не больше одного шага из двадцати.
    private static func working(for time: Duration) async throws {
        for _ in 0..<20 { try await Task.sleep(for: time / 20) }
    }

    // MARK: - Один снимок

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TripAtlas", category: "flyover")

    /// Снимок и прямоугольник, который он показывает на самом деле.
    private struct Shot: Sendable {
        let image: UIImage
        let rect: CGRect
    }

    /// Снимок, ожидание которого можно прервать. `start()` отмену задачи не замечает, а после `cancel()`
    /// MapKit не отвечает совсем. Обычно он сам сдаётся через 70 секунд, но мелкие снимки делает по очереди,
    /// поэтому ждём с запасом: предел — только на случай, если ответа не будет вовсе.
    @MainActor
    private static func take(_ options: MKMapSnapshotter.Options) async -> MKMapSnapshotter.Snapshot? {
        let snapshotter = MKMapSnapshotter(options: options)
        let answers = AsyncStream<MKMapSnapshotter.Snapshot> { answer in
            snapshotter.start { snapshot, error in
                if let snapshot { answer.yield(snapshot) }
                if let error = error as NSError? {
                    logger.error("Снимок карты не вышел: \(error.domain, privacy: .public) \(error.code)")
                }
                answer.finish()
            }
            let limit = Task {
                try await working(for: .seconds(180))
                answer.finish()
            }
            answer.onTermination = { _ in limit.cancel() }
        }
        for await snapshot in answers { return snapshot }
        snapshotter.cancel()
        return nil
    }

    @MainActor
    private static func shoot(_ rect: CGRect, size: CGSize) async -> Shot? {
        let world = MKMapSize.world.width
        // Начало снимка — внутри мира 0…1. Переходить через 180-й меридиан можно.
        let turn = rect.minX.rounded(.down)
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: (rect.minX - turn) * world, y: rect.minY * world,
                                    width: rect.width * world, height: rect.height * world)
        options.size = size
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = .dark
            traits.displayScale = 1
        }
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration

        guard let snapshot = await take(options) else { return nil }

        // MapKit может подогнать регион — восстанавливаем точное соответствие «Меркатор → точки снимка»
        // по двум точкам на средней долготе.
        func point(_ y: CGFloat) -> CGPoint {
            let c = Mercator.unproject(CGPoint(x: rect.midX - rect.midX.rounded(.down), y: y))
            return snapshot.point(for: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude))
        }
        let y1 = rect.minY + rect.height * 0.25, y2 = rect.maxY - rect.height * 0.25
        let p1 = point(y1), p2 = point(y2)
        let density = (p2.y - p1.y) / (y2 - y1)
        guard density.isFinite, density > 0, p1.x.isFinite else { return nil }
        return Shot(image: snapshot.image,
                    rect: CGRect(x: rect.midX - p1.x / density, y: y1 - p1.y / density,
                                 width: size.width / density, height: size.height / density))
    }
}
