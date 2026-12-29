import Foundation
import SwiftData

/// Примеры поездок для демо-режима: всё, что умеет приложение, без доступа к фото.
/// Фото — иллюстрации из каталога ресурсов (`Demo/`), id вида `demo:<картинка>#<номер>`.
@MainActor
enum DemoData {
    nonisolated private static let prefix = "demo:"

    /// Имя картинки для демо-фото или `nil`, если это настоящее фото.
    nonisolated static func imageName(for id: String) -> String? {
        guard id.hasPrefix(prefix) else { return nil }
        return String(id.dropFirst(prefix.count).split(separator: "#").first ?? "")
    }

    /// Отдельное хранилище в памяти — настоящие поездки пользователя не трогаются.
    static let container: ModelContainer = {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: Trip.self, DismissedSuggestion.self, configurations: configuration)
        populate(container.mainContext)
        return container
    }()

    // MARK: - Поездки

    private struct City {
        let name: String
        let country: String
        let code: String
        let latitude: Double
        let longitude: Double
        let images: [String]
    }

    private static func populate(_ context: ModelContext) {
        let calendar = Calendar.current
        let year = calendar.component(.year, from: .now)
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 10)) ?? .now
        }

        let italy = [
            City(name: L("Рим"), country: L("Италия"), code: "IT", latitude: 41.9009, longitude: 12.4833,
                 images: ["demo-rome-1", "demo-rome-2", "demo-hills"]),
            City(name: L("Флоренция"), country: L("Италия"), code: "IT", latitude: 43.7710, longitude: 11.2486,
                 images: ["demo-florence-1", "demo-hills"]),
        ]
        let paris = [
            City(name: L("Париж"), country: L("Франция"), code: "FR", latitude: 48.8589, longitude: 2.3470,
                 images: ["demo-paris-1", "demo-paris-2", "demo-sea"]),
        ]
        let japan = [
            City(name: L("Токио"), country: L("Япония"), code: "JP", latitude: 35.6812, longitude: 139.7671,
                 images: ["demo-tokyo-1", "demo-tokyo-2"]),
            City(name: L("Киото"), country: L("Япония"), code: "JP", latitude: 35.0037, longitude: 135.7788,
                 images: ["demo-kyoto-1", "demo-tokyo-2"]),
        ]

        let trips = [
            makeTrip(signature: "demo-italy", cities: italy, start: date(year, 5, 3), daysPerCity: 3),
            makeTrip(signature: "demo-paris", cities: paris, start: date(year, 9, 18), daysPerCity: 4),
            makeTrip(signature: "demo-japan", cities: japan, start: date(year - 1, 4, 2), daysPerCity: 4),
        ]
        for trip in trips { context.insert(trip) }
        try? context.save()
    }

    private static func makeTrip(signature: String, cities: [City], start: Date, daysPerCity: Int) -> Trip {
        var ids: [String] = []
        var dates: [Date] = []
        var places: [Place] = []
        var route: [RoutePoint] = []
        var scores: [String: Double] = [:]
        var day = 0

        for city in cities {
            var cityIDs: [String] = []
            let first = start.addingTimeInterval(Double(day) * 86_400)
            for d in 0..<daysPerCity {
                for (k, image) in city.images.enumerated() {
                    let id = "\(prefix)\(image)#\(signature)-\(day + d)-\(k)"
                    let time = start.addingTimeInterval(Double(day + d) * 86_400 + Double(k) * 3 * 3600)
                    ids.append(id)
                    dates.append(time)
                    cityIDs.append(id)
                    scores[id] = k == 0 ? 0.8 : 0.3
                    route.append(RoutePoint(latitude: city.latitude + Double(k) * 0.004,
                                            longitude: city.longitude + Double(d) * 0.004,
                                            date: time, assetID: id))
                }
            }
            day += daysPerCity
            var place = Place(city: city.name, country: city.country, countryCode: city.code,
                              latitude: city.latitude, longitude: city.longitude)
            place.radiusKm = 5
            place.photoCount = cityIDs.count
            place.firstVisit = first
            place.lastVisit = start.addingTimeInterval(Double(day) * 86_400 - 3600)
            place.coverAssetID = cityIDs.first
            place.assetIDs = cityIDs
            places.append(place)
        }

        let trip = Trip(signature: signature,
                        title: TripTitleBuilder.title(for: places, start: start),
                        startDate: start,
                        endDate: dates.last ?? start,
                        assetIdentifiers: ids,
                        assetDates: dates,
                        coverAssetIdentifier: ids.first,
                        route: route,
                        places: places)
        trip.photoScores = scores
        trip.photosAnalyzed = true
        return trip
    }
}

/// Состояние запуска: показан ли экран приветствия и включён ли демо-режим.
@Observable
@MainActor
final class AppSession {
    private static let onboardingKey = "onboardingDone"

    /// Снимки для App Store: UI-тест TripAtlasScreenshots запускает отладочную сборку с `-UIScreenshots` —
    /// сразу демо-режим, без плашек «Это пример» и «Демо-режим». В релизной сборке всегда `false`.
    static let isScreenshotMode: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-UIScreenshots")
        #else
        false
        #endif
    }()

    var isDemo = AppSession.isScreenshotMode
    private(set) var onboardingDone = UserDefaults.standard.bool(forKey: AppSession.onboardingKey)

    /// Экран приветствия нужен, пока пользователь его не прошёл и не смотрит демо.
    var needsOnboarding: Bool { !onboardingDone && !isDemo }

    func finishOnboarding() {
        onboardingDone = true
        UserDefaults.standard.set(true, forKey: Self.onboardingKey)
    }

    func startDemo() { isDemo = true }

    /// Выход из демо всегда возвращает на экран приветствия: оттуда пользователь
    /// осознанно даёт доступ к фото (или снова смотрит пример). Если доступ уже был,
    /// кнопка «Разрешить доступ» сразу пропустит дальше.
    func exitDemo() {
        onboardingDone = false
        UserDefaults.standard.set(false, forKey: Self.onboardingKey)
        isDemo = false
    }
}
