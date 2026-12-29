import Foundation
import OSLog
import UIKit

/// Отчёт о сканировании медиатеки: что приложение увидело и почему нашло столько поездок.
/// Без координат и фото — только числа, настройки и названия «домашних» городов.
struct ScanReport: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var duration: Double = 0

    var appVersion = ""
    var device = ""
    var system = ""

    /// full / limited / denied / restricted / notDetermined
    var access = ""
    var homeRadiusKm: Double = 0
    var maxGapHours: Double = 0
    var minPhotos = 0

    var library = LibraryStats()
    var detection = DetectionReport()
    /// Год → город дома (строковые ключи — для JSON).
    var homeCities: [String: String] = [:]

    var found = 0
    var existingTrips = 0
    var skippedExisting = 0
    var skippedOverlap = 0
    var skippedDismissed = 0
    var suggested = 0
    /// Фото в созданных поездках, для которых не определён город. Нет в отчётах прошлых версий.
    var photosWithoutPlace: Int?
}

// MARK: - Подсказки

extension ScanReport {
    /// Вероятные причины, почему поездок мало, — первым делом смотреть сюда.
    var hints: [String] {
        var result: [String] = []
        let lib = library

        if suggested > 0 && existingTrips > 0 {
            result.append(L("Найдено, но ещё не добавлено поездок: %@. Откройте «Новые поездки» на главном экране и нажмите «Создать все».", "\(suggested)"))
        }
        if access == "limited" {
            result.append(L("Доступ только к выбранным фото (%@ шт.) — поездки ищутся только среди них. Нужен полный доступ: Настройки → Путешествия → Фото → «Полный доступ».", "\(lib.total)"))
        }
        if lib.total > 0 {
            let share = Double(lib.withLocation) / Double(lib.total)
            if share < 0.3 {
                result.append(L("Геометка есть только у %@%% снимков. Проверьте Настройки → Конфиденциальность → Службы геолокации → Камера. Фото из мессенджеров и с других камер обычно без геометки.", "\(Int(share * 100))"))
            }
        } else {
            result.append(L("Приложение не видит ни одного снимка."))
        }
        if detection.homes.global == nil && lib.withLocation > 0 {
            result.append(L("Не удалось определить дом."))
        }
        let suspiciousHome = detection.years.values.contains {
            $0.samples >= 50 && Double($0.away) / Double($0.samples) > 0.6
        }
        if detection.homes.manual != true && (suspiciousHome || detection.homes.global == nil) && lib.withLocation > 0 {
            result.append(L("Дом можно указать вручную: Настройки → Дом."))
        }
        for (year, stats) in detection.years.sorted(by: { $0.key < $1.key }) where stats.samples >= 50 {
            let awayShare = Double(stats.away) / Double(stats.samples)
            if awayShare > 0.6 {
                result.append(L("В %@ году %@%% фото — «вдали от дома». Возможно, дом определился неверно (переезд, жизнь на два города).", "\(year)", "\(Int(awayShare * 100))"))
            }
        }
        if detection.longTrips > 0 {
            result.append(L("%@ поездок длиннее 3 недель (самая длинная — %@ дн.). Возможно, несколько поездок склеились, потому что между ними не было фото дома. Помогает уменьшить «Разрыв в поездке» в настройках.", "\(detection.longTrips)", "\(detection.longestTripDays)"))
        }
        let dropped = detection.years.values.reduce(0) { $0 + $1.droppedSmall }
        let trips = detection.years.values.reduce(0) { $0 + $1.trips }
        if dropped > max(3, trips) {
            result.append(L("%@ коротких выездов отброшено: в них меньше %@ фото. Можно уменьшить «Минимум фото».", "\(dropped)", "\(minPhotos)"))
        }
        if skippedOverlap > 0 {
            result.append(L("%@ найденных поездок пересекаются по датам с уже созданными и не предложены.", "\(skippedOverlap)"))
        }
        if skippedDismissed > 0 {
            result.append(L("%@ поездок скрыты ранее («Вернуть скрытые» в настройках).", "\(skippedDismissed)"))
        }
        if result.isEmpty {
            result.append(L("Явных проблем не видно."))
        }
        return result
    }
}

// MARK: - Текст для отправки

extension ScanReport {
    var text: String {
        let df = DateFormatter()
        df.locale = .current
        df.dateFormat = "d MMM yyyy, HH:mm"
        let day = DateFormatter()
        day.locale = .current
        day.dateFormat = "d MMM yyyy"

        var lines: [String] = []
        lines.append(L("TripAtlas — диагностика распознавания"))
        lines.append(L("%@ · %@ с", df.string(from: date), String(format: "%.1f", duration)))
        lines.append(L("Приложение %@ · %@ · iOS %@", appVersion, device, system))
        lines.append("")
        lines.append(L("ВЕРОЯТНЫЕ ПРИЧИНЫ"))
        lines += hints.map { "• \($0)" }
        lines.append("")
        lines.append(L("МЕДИАТЕКА"))
        lines.append(L("Доступ: %@", accessTitle))
        lines.append(L("Снимков: %@ (видео %@, скриншотов %@)", "\(library.total)", "\(library.videos)", "\(library.screenshots)"))
        lines.append(L("С геометкой: %@, без геометки: %@, с битой: %@", "\(library.withLocation)", "\(library.noLocation)", "\(library.invalidLocation)"))
        if let first = library.first, let last = library.last {
            lines.append(L("Фото с геометкой: %@ — %@", day.string(from: first), day.string(from: last)))
        }
        lines.append("")
        lines.append(L("НАСТРОЙКИ"))
        lines.append(L("Радиус дома %@ км · разрыв %@ ч · минимум %@ фото", "\(Int(homeRadiusKm))", "\(Int(maxGapHours))", "\(minPhotos)"))
        lines.append("")
        lines.append(L("ДОМ"))
        if detection.homes.manual == true {
            lines.append(L("Указан вручную: %@", homeCities["all"] ?? "?"))
        } else if let global = detection.homes.global {
            lines.append(L("Общий: %@ (%@ дн. со съёмкой)", homeCities["all"] ?? "?", "\(global.days)"))
        } else {
            lines.append(L("Не определён"))
        }
        lines.append("")
        lines.append(L("ПО ГОДАМ"))
        lines.append(L("год | снимков | с геометкой | вдали | отрезков | поездок | мало фото | дом"))
        let years = Set(library.byYear.keys).union(detection.years.keys).sorted(by: >)
        for year in years {
            let lib = library.byYear[year] ?? .init()
            let det = detection.years[year] ?? .init()
            var home = "—"
            if let entry = detection.homes.byYear[year] {
                let city = homeCities[String(year)] ?? "?"
                home = entry.ownForYear ? L("%@ (%@ дн.)", city, "\(entry.days)") : L("общий (своих %@ дн.)", "\(entry.days)")
            }
            let yearTitle = year == 0 ? L("без даты") : String(year)
            lines.append("\(yearTitle) | \(lib.total) | \(lib.withLocation) | \(det.away) | \(det.segments) | \(det.trips) | \(det.droppedSmall) | \(home)")
        }
        lines.append("")
        lines.append(L("РАЗБИЕНИЕ"))
        lines.append(L("Разрывов по времени: %@ · возвращений домой: %@", "\(detection.splitsByGap)", "\(detection.splitsByReturn)"))
        lines.append(L("Самая длинная поездка: %@ дн. · длиннее 3 недель: %@", "\(detection.longestTripDays)", "\(detection.longTrips)"))
        lines.append(L("Фото без дома: %@", "\(detection.samplesWithoutHome)"))
        lines.append("")
        lines.append(L("ИТОГ"))
        lines.append(L("Найдено поездок: %@ · уже создано: %@", "\(found)", "\(existingTrips)"))
        lines.append(L("Пропущено: уже созданы %@, пересекаются по датам %@, скрыты %@", "\(skippedExisting)", "\(skippedOverlap)", "\(skippedDismissed)"))
        lines.append(L("Предложено новых: %@", "\(suggested)"))
        if let photosWithoutPlace {
            lines.append(L("Фото в поездках без города: %@", "\(photosWithoutPlace)"))
        }
        return lines.joined(separator: "\n")
    }

    var accessTitle: String {
        switch access {
        case "full": L("полный")
        case "limited": L("только выбранные фото ⚠️")
        case "denied": L("запрещён")
        case "restricted": L("ограничен системой")
        default: access
        }
    }
}

// MARK: - Хранение и системный лог

enum Diagnostics {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TripAtlas", category: "scan")
    private static let maxReports = 10

    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("scan-reports.json")
    }

    /// Последние отчёты, новые первыми.
    static func reports() -> [ScanReport] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ScanReport].self, from: data)) ?? []
    }

    static func save(_ report: ScanReport) {
        var all = reports()
        all.insert(report, at: 0)
        if all.count > maxReports { all.removeLast(all.count - maxReports) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(all) { try? data.write(to: url, options: .atomic) }

        logger.notice("""
            Скан: доступ \(report.access, privacy: .public), снимков \(report.library.total), \
            с геометкой \(report.library.withLocation), найдено \(report.found), предложено \(report.suggested), \
            \(String(format: "%.1f", report.duration), privacy: .public) с
            """)
        for hint in report.hints {
            logger.notice("Подсказка: \(hint, privacy: .public)")
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Устройство

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// Модель вида «iPhone16,2».
    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
