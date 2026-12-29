import SwiftUI
import Observation

/// Сборка видео-облёта: подготовка карты и фото, рендер, готовый файл.
@Observable
@MainActor
final class FlyoverModel {
    enum State: Equatable {
        case idle
        case preparing(Double)
        case rendering(Double)
        case ready(URL)
        case failed(String)
    }

    let subject: ShareSubject
    private(set) var state: State = .idle
    /// Последний отрисованный кадр — живое превью во время сборки.
    private(set) var preview: UIImage?
    private(set) var duration: Double = 0

    var pace: FlyoverPace = .calm
    var showPhotos = true
    /// Начинать и заканчивать каждую поездку дома (только для итогов года).
    var showHome = true
    /// Настройки, с которыми собран текущий ролик.
    private var builtWith: (FlyoverPace, Bool, Bool)?

    var isYear: Bool {
        if case .year = subject.kind { return true }
        return false
    }

    private var task: Task<Void, Never>?
    private var exportTask: Task<Void, Error>?
    /// Сколько роликов собирается сейчас: пока хоть один — экран не гаснет.
    private static var activeBuilds = 0

    init(subject: ShareSubject) {
        self.subject = subject
    }

    var isBusy: Bool {
        switch state {
        case .preparing, .rendering: true
        default: false
        }
    }

    var videoURL: URL? {
        if case .ready(let url) = state { return url }
        return nil
    }

    /// Настройки поменялись после сборки — нужна пересборка.
    var isOutdated: Bool {
        guard let builtWith, videoURL != nil else { return false }
        return builtWith.0 != pace || builtWith.1 != showPhotos || builtWith.2 != showHome
    }

    func build() {
        cancel()
        task = Task { await run() }
    }

    func cancel() {
        task?.cancel()
        exportTask?.cancel()
        task = nil
        exportTask = nil
    }

    private func run() async {
        let pace = self.pace, showPhotos = self.showPhotos, showHome = self.showHome
        state = .preparing(0)
        preview = nil

        // Экран погаснет — iOS остановит приложение вместе со сборкой.
        Self.activeBuilds += 1
        UIApplication.shared.isIdleTimerDisabled = true
        // Оценка сотен фото новых поездок идёт в фоне и отбирает процессор — пусть подождёт.
        await PhotoQualityService.shared.pause()
        defer {
            Self.activeBuilds -= 1
            UIApplication.shared.isIdleTimerDisabled = Self.activeBuilds > 0
            Task { await PhotoQualityService.shared.resume() }
        }

        var home: Coordinate?
        if case .year(let year) = subject.kind, showHome {
            home = await HomeStore.resolve(year: year)
        }
        let cities = await FlyoverPreparation.stops(for: subject, home: home)
        guard !cities.isEmpty else {
            state = .failed(L("Нет городов — нечего показать на карте"))
            return
        }
        let script = FlyoverScript(cities: cities, pace: pace)
        duration = script.duration

        let quality = FlyoverQuality.current
        let assets = await FlyoverPreparation.assets(for: script, loadPhotos: showPhotos, quality: quality) { [weak self] fraction in
            self?.state = .preparing(fraction)
        }
        guard !Task.isCancelled else { return }
        guard let assets else {
            state = .failed(L("Не удалось загрузить карту. Проверьте подключение к интернету."))
            return
        }

        let renderer = FlyoverRenderer(script: script, assets: assets,
                                       info: FlyoverPreparation.info(for: subject), showPhotos: showPhotos,
                                       quality: quality)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(ShareConfig.brandName) — \(Self.safeName(subject.shareTitle)).mp4")
        state = .rendering(0)

        do {
            let export = Task.detached(priority: .userInitiated) {
                try await FlyoverExporter.export(renderer: renderer, to: url) { [weak self] fraction, image in
                    self?.state = .rendering(fraction)
                    if let image { self?.preview = image }
                }
            }
            exportTask = export
            try await export.value
            builtWith = (pace, showPhotos, showHome)
            state = .ready(url)
        } catch {
            if !Task.isCancelled { state = .failed(L("Не удалось собрать видео")) }
        }
    }

    private static func safeName(_ title: String) -> String {
        title.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined()
    }
}
