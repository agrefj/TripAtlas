import Foundation
import Photos
import UIKit
import SwiftData
import Observation

/// Сканирует медиатеку, предлагает новые поездки и создаёт из них страницы.
@Observable
@MainActor
final class TripImporter {

    enum Phase: Equatable {
        case idle, scanning, ready, denied
    }

    private(set) var phase: Phase = .idle
    private(set) var candidates: [TripDetector.Candidate] = []
    private(set) var creatingIDs: Set<String> = []
    /// Поездки в очереди на создание, включая те, что создаются сейчас.
    private var queuedIDs: Set<String> = []
    /// Прогресс текущей очереди: «3 из 14». Обнуляется, когда очередь опустела.
    private(set) var creationTotal = 0
    private(set) var creationDone = 0
    /// Запущено «Создать все». Хранится здесь, а не в окне: окно можно закрыть и открыть снова.
    private(set) var isCreatingAll = false
    /// Созданные за этот запуск: сканирование, начатое до создания, не предложит их повторно.
    private var createdIDs: Set<String> = []
    private let pending = PendingCreation()
    /// Проверка городов в уже созданных поездках: «3 из 14».
    private(set) var placesProgress: (current: Int, total: Int)?

    var isCreating: Bool { creationTotal > 0 }
    /// Номер поездки, которая создаётся сейчас.
    var creationCurrent: Int { min(creationDone + 1, creationTotal) }
    /// Поездки, в которых сейчас ищутся служебные фото.
    private(set) var cleaningIDs: Set<String> = []
    private(set) var lastScan: Date?
    /// Отчёт о последнем сканировании (экран «Диагностика»).
    private(set) var lastReport: ScanReport?
    /// Приложению дан доступ только к выбранным фото.
    private(set) var accessLimited = false
    /// Демо-режим: медиатека не читается, поездки — примеры.
    let isDemo: Bool

    init(demo: Bool = false) {
        isDemo = demo
        if demo {
            phase = .ready
            lastScan = .now
        }
    }

    // MARK: - Сканирование

    func scan(existing: [Trip], dismissed: Set<String>) async {
        guard phase != .scanning, !isDemo else { return }
        let started = Date()

        var status = PhotoLibraryService.status
        if status == .notDetermined { status = await PhotoLibraryService.requestAccess() }
        accessLimited = status == .limited

        var report = ScanReport()
        report.appVersion = Diagnostics.appVersion
        report.device = Diagnostics.deviceModel
        report.system = UIDevice.current.systemVersion
        report.access = Self.accessName(status)
        report.existingTrips = existing.count
        report.photosWithoutPlace = existing.reduce(0) { sum, trip in
            let placed = Set(trip.places.flatMap { $0.assetIDs ?? [] })
            return sum + trip.assetIdentifiers.filter { !placed.contains($0) }.count
        }

        guard status == .authorized || status == .limited else {
            phase = .denied
            Diagnostics.save(report)
            lastReport = report
            return
        }

        phase = .scanning
        let config = TripDetector.Config.fromDefaults()
        report.homeRadiusKm = config.homeRadiusKm
        report.maxGapHours = config.maxGapHours
        report.minPhotos = config.minPhotos

        let (found, library, detection) = await Task.detached(priority: .userInitiated) {
            let (samples, stats) = PhotoLibraryService.fetchGeotaggedSamplesWithStats()
            HomeStore.save(from: samples, config: config)
            let (candidates, detection) = TripDetector(config: config).detectWithReport(samples)
            return (candidates, stats, detection)
        }.value

        let existingRanges = existing.map { ($0.startDate, $0.endDate) }
        let existingSignatures = Set(existing.map(\.signature))

        var fresh: [TripDetector.Candidate] = []
        for candidate in found {
            if dismissed.contains(candidate.id) {
                report.skippedDismissed += 1
            } else if existingSignatures.contains(candidate.id) || createdIDs.contains(candidate.id) {
                report.skippedExisting += 1
            } else if existingRanges.contains(where: { candidate.start <= $0.1 && candidate.end >= $0.0 }) {
                report.skippedOverlap += 1
            } else {
                fresh.append(candidate)
            }
        }
        candidates = fresh.sorted { $0.start > $1.start }

        lastScan = .now
        phase = .ready

        report.library = library
        report.detection = detection
        report.found = found.count
        report.suggested = fresh.count
        report.duration = Date().timeIntervalSince(started)
        await finishReport(report)
    }

    /// Дописывает в отчёт города «дома» и сохраняет его.
    private func finishReport(_ report: ScanReport) async {
        var report = report
        if let global = report.detection.homes.global?.coordinate {
            report.homeCities["all"] = await Self.cityName(global)
        }
        for (year, entry) in report.detection.homes.byYear where entry.ownForYear {
            if let coordinate = entry.coordinate {
                report.homeCities[String(year)] = await Self.cityName(coordinate)
            }
        }
        Diagnostics.save(report)
        lastReport = report
    }

    private static func cityName(_ c: Coordinate) async -> String {
        let place = await GeocodingService.shared.place(latitude: c.latitude, longitude: c.longitude)
        return place.city ?? place.country ?? "?"
    }

    private static func accessName(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: "full"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }

    // MARK: - Действия с предложениями

    func createTrip(from candidate: TripDetector.Candidate, in context: ModelContext) async {
        // Поездку могли уже создать или скрыть, пока она ждала очереди.
        guard !creatingIDs.contains(candidate.id),
              candidates.contains(where: { $0.id == candidate.id }) else { return }
        enqueue(candidate.id)
        creatingIDs.insert(candidate.id)
        defer {
            creatingIDs.remove(candidate.id)
            finish(candidate.id)
        }

        pending.started(candidate.id)

        let (places, failed) = await findPlaces(candidate.photos)

        let trip = Trip(
            signature: candidate.id,
            title: TripTitleBuilder.title(for: places, start: candidate.start),
            startDate: candidate.start,
            endDate: candidate.end,
            assetIdentifiers: candidate.photos.map(\.id),
            assetDates: candidate.photos.map(\.date),
            coverAssetIdentifier: candidate.cover.id,
            route: candidate.route.map {
                RoutePoint(latitude: $0.latitude, longitude: $0.longitude, date: $0.date, assetID: $0.id)
            },
            places: places
        )
        trip.placesState = failed == 0 ? PlacesState.complete : PlacesState.incomplete
        context.insert(trip)
        do {
            try context.save()
        } catch {
            // Не сохранилось — оставляем в «Новых поездках», а не теряем молча.
            Diagnostics.logger.error("Поездка не сохранилась: \(error.localizedDescription, privacy: .public)")
            context.delete(trip)
            return
        }
        createdIDs.insert(candidate.id)
        candidates.removeAll { $0.id == candidate.id }
        BoundaryStore.prefetch(places)
        Task { await cleanUp(trip, in: context) }
    }

    func createAll(in context: ModelContext) async {
        await create(candidates, in: context)
    }

    /// Продолжает создание, прерванное закрытием приложения. Вызывать после сканирования.
    func resumeCreation(in context: ModelContext) async {
        guard !isDemo, !isCreating, phase == .ready else { return }
        let ids = pending.resumable(among: candidates.map(\.id))
        let batch = candidates.filter { ids.contains($0.id) }
        guard !batch.isEmpty else { return }
        await create(batch, in: context)
    }

    private func create(_ batch: [TripDetector.Candidate], in context: ModelContext) async {
        guard !isCreatingAll else { return }
        isCreatingAll = true
        defer { isCreatingAll = false }

        for candidate in batch { enqueue(candidate.id) }
        for candidate in batch where !creatingIDs.contains(candidate.id) {
            await createTrip(from: candidate, in: context)
            finish(candidate.id)
        }
    }

    private func enqueue(_ id: String) {
        if queuedIDs.insert(id).inserted { creationTotal += 1 }
        pending.add(id)
    }

    /// Повторный вызов для той же поездки ничего не меняет.
    private func finish(_ id: String) {
        pending.finished(id)
        guard queuedIDs.remove(id) != nil else { return }
        creationDone += 1
        if queuedIDs.isEmpty {
            creationTotal = 0
            creationDone = 0
        }
    }

    func dismiss(_ candidate: TripDetector.Candidate, in context: ModelContext) {
        context.insert(DismissedSuggestion(signature: candidate.id))
        try? context.save()
        candidates.removeAll { $0.id == candidate.id }
        finish(candidate.id)
    }

    /// Для поездок из прошлой версии: раскладывает фото по городам, если это ещё не сделано.
    func backfillAssignments(_ trip: Trip, in context: ModelContext) async {
        guard !trip.places.isEmpty, trip.places.contains(where: { $0.assetIDs == nil }) else { return }
        let ids = trip.assetIdentifiers
        let samples = await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.samples(for: ids)
        }.value
        trip.places = ZoneBuilder.assign(photos: samples, to: trip.places)
        try? context.save()
    }

    // MARK: - Города

    /// Города по фото. `failed` — сколько точек геокодер не смог определить.
    private func findPlaces(_ photos: [PhotoSample]) async -> (places: [Place], failed: Int) {
        let inFlight = ZoneBuilder.inFlightIDs(photos)
        let anchors = PlacePlanner.anchors(photos.filter { !inFlight.contains($0.id) }).map(\.photo)
        let (found, failed) = await resolve(anchors)
        return (ZoneBuilder.zones(photos: photos, anchors: anchors, places: found), failed)
    }

    /// Города точек по порядку; `nil` — ни города, ни страны (море) или геокодер не ответил.
    private func resolve(_ anchors: [PhotoSample]) async -> (places: [Place?], failed: Int) {
        var places: [Place?] = []
        var failed = 0
        for anchor in anchors {
            let place = await GeocodingService.shared.resolve(latitude: anchor.latitude, longitude: anchor.longitude)
            if place == nil { failed += 1 }
            places.append(place.flatMap { $0.city != nil || $0.country != nil ? $0 : nil })
        }
        return (places, failed)
    }

    /// Дополняет города в поездках из прошлых версий и там, где геокодер ответил не на всё.
    /// Идёт в фоне по одной поездке; новые поездки важнее, поэтому им уступает.
    func repairPlaces(_ trips: [Trip], in context: ModelContext) async {
        guard !isDemo, placesProgress == nil, !isCreating else { return }
        let todo = trips.filter { $0.placesState != PlacesState.complete }
        guard !todo.isEmpty else { return }
        placesProgress = (1, todo.count)
        defer { placesProgress = nil }

        for (index, trip) in todo.enumerated() {
            guard !isCreating else { return }
            placesProgress = (index + 1, todo.count)
            guard trip.modelContext != nil else { continue }
            if trip.placesState == PlacesState.legacy {
                await addMissedPlaces(to: trip, in: context)
            } else {
                await rebuildPlaces(of: trip, keepExcluded: true, in: context)
            }
        }
    }

    /// Определяет города во всех поездках с нуля — по просьбе пользователя.
    func rebuildAllPlaces(_ trips: [Trip], in context: ModelContext) async {
        guard !isDemo, placesProgress == nil, !trips.isEmpty else { return }
        placesProgress = (1, trips.count)
        defer { placesProgress = nil }
        for (index, trip) in trips.enumerated() {
            placesProgress = (index + 1, trips.count)
            guard trip.modelContext != nil else { continue }
            await rebuildPlaces(of: trip, keepExcluded: false, in: context)
        }
    }

    private func addMissedPlaces(to trip: Trip, in context: ModelContext) async {
        await backfillAssignments(trip, in: context)
        guard trip.modelContext != nil else { return }
        let samples = await self.samples(of: trip)
        guard !samples.isEmpty else { return }   // нет доступа к фото — проверим в другой раз
        let inFlight = ZoneBuilder.inFlightIDs(samples)
        let legacy = PlacePlanner.legacyAnchors(samples)
        let missed = PlacePlanner.missedAnchors(samples.filter { !inFlight.contains($0.id) }, legacy: legacy)
        let (found, failed) = await resolve(missed)
        guard trip.modelContext != nil else { return }   // поездку успели удалить

        let hidden = Set(trip.hiddenAssets.map(\.id))
        apply(PlacePlanner.absorb(photos: samples.filter { !hidden.contains($0.id) }, places: trip.places,
                                  legacy: legacy, missed: Array(zip(missed, found)).map { (anchor: $0.0, place: $0.1) },
                                  excluded: Set(trip.excludedAssets)), to: trip)
        if failed == 0 { trip.placesState = PlacesState.complete }
        try? context.save()
    }

    private func rebuildPlaces(of trip: Trip, keepExcluded: Bool, in context: ModelContext) async {
        let samples = await self.samples(of: trip)
        guard !samples.isEmpty else { return }
        let (all, failed) = await findPlaces(samples)
        guard trip.modelContext != nil else { return }
        // Геокодер ответил не на всё: полные данные неполными не заменяем.
        guard failed == 0 || trip.placesState == PlacesState.incomplete, !all.isEmpty else { return }

        if !keepExcluded { trip.excludedAssets = [] }
        let skipped = Set(trip.hiddenAssets.map(\.id)).union(trip.excludedAssets)
        let byID = Dictionary(samples.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let places = all.compactMap { place -> Place? in
            let ids = (place.assetIDs ?? []).filter { !skipped.contains($0) }
            guard !ids.isEmpty else { return nil }
            return ZoneBuilder.makeZone(base: place, photos: ids.compactMap { byID[$0] })
        }
        apply(places, to: trip)
        trip.placesState = failed == 0 ? PlacesState.complete : PlacesState.incomplete
        try? context.save()
    }

    /// Все фото поездки, включая скрытые, по времени.
    private func samples(of trip: Trip) async -> [PhotoSample] {
        let ids = trip.assetIdentifiers + trip.hiddenAssets.map(\.id)
        return await Task.detached(priority: .utility) {
            PhotoLibraryService.samples(for: ids).sorted { $0.date < $1.date }
        }.value
    }

    private func apply(_ places: [Place], to trip: Trip) {
        guard places != trip.places else { return }
        trip.replacePlaces(places.map { place in
            var p = place
            if let ids = p.assetIDs, !ids.isEmpty { p.coverAssetID = trip.bestPhoto(in: ids) }
            return p
        })
        BoundaryStore.prefetch(trip.places)
    }

    /// Убирает страну из всех поездок (например, если фото из самолёта определились неверно).
    func removeCountryEverywhere(_ code: String, trips: [Trip], in context: ModelContext) {
        for trip in trips where trip.countryCodes.contains(code) {
            trip.removeCountry(code)
        }
        try? context.save()
    }

    // MARK: - Служебные фото

    static var hidesUtilityPhotos: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.hideUtilityPhotos) as? Bool ?? true
    }

    /// Оценивает фото поездки: прячет чеки, документы и прочие служебные снимки,
    /// запоминает оценки красоты и делает обложкой лучшее фото.
    func cleanUp(_ trip: Trip, in context: ModelContext) async {
        guard !isDemo, !trip.photosAnalyzed, !cleaningIDs.contains(trip.signature) else { return }
        cleaningIDs.insert(trip.signature)
        defer { cleaningIDs.remove(trip.signature) }

        let assessments = await PhotoQualityService.shared.assess(trip.assetIdentifiers)
        guard trip.modelContext != nil else { return }   // поездку успели удалить

        trip.photoScores = assessments.mapValues(\.score)
        if Self.hidesUtilityPhotos {
            let utility = Set(assessments.filter { $0.value.isUtility }.keys)
            // Если служебные — вообще все фото, ничего не прячем: значит, Vision ошибся.
            if utility.count < trip.assetIdentifiers.count { trip.hide(utility) }
        }
        trip.coverAssetIdentifier = trip.bestPhoto(in: trip.assetIdentifiers) ?? trip.coverAssetIdentifier
        trip.places = trip.places.map { place in
            var p = place
            if let ids = p.assetIDs, !ids.isEmpty { p.coverAssetID = trip.bestPhoto(in: ids) }
            return p
        }
        trip.photosAnalyzed = true
        try? context.save()
    }

    /// Проверяет поездки, созданные до появления фильтра. По одной, в фоне.
    func cleanUpAll(_ trips: [Trip], in context: ModelContext) async {
        for trip in trips where !trip.photosAnalyzed {
            await cleanUp(trip, in: context)
        }
    }

    /// Удаляет поездку и запоминает её подпись, чтобы она не предлагалась снова.
    func delete(_ trip: Trip, in context: ModelContext) {
        context.insert(DismissedSuggestion(signature: trip.signature))
        createdIDs.remove(trip.signature)
        context.delete(trip)
        try? context.save()
    }
}
