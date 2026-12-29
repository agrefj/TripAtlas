import Foundation

/// Очередь «Создать все», которая переживает перезапуск: если iOS закрыла приложение
/// посреди обработки, при следующем открытии она продолжится сама.
struct PendingCreation {
    /// Поездку, на которой приложение раз за разом закрывается, больше не продолжаем автоматически.
    static let maxAttempts = 3
    private static let key = "pendingTripCreation"

    var defaults: UserDefaults = .standard

    /// Поездка → сколько раз её начинали создавать.
    private var attempts: [String: Int] {
        get { defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }

    func add(_ id: String) { if attempts[id] == nil { attempts[id] = 0 } }
    func started(_ id: String) { attempts[id, default: 0] += 1 }
    func finished(_ id: String) { attempts[id] = nil }

    /// Что продолжить из найденных сейчас поездок. Остальное из очереди убирается.
    func resumable(among ids: [String]) -> Set<String> {
        let known = Set(ids)
        let kept = attempts.filter { known.contains($0.key) && $0.value < Self.maxAttempts }
        attempts = kept
        return Set(kept.keys)
    }
}
