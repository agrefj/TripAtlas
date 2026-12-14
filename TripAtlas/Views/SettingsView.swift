import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @AppStorage(SettingsKeys.homeRadiusKm) private var homeRadiusKm: Double = 80
    @AppStorage(SettingsKeys.maxGapHours) private var maxGapHours: Double = 72
    @AppStorage(SettingsKeys.minPhotos) private var minPhotos: Int = 5
    @AppStorage(SettingsKeys.cityBoundaries) private var useBoundaries = true
    @AppStorage(SettingsKeys.hideUtilityPhotos) private var hideUtility = true

    @Environment(BoundaryStore.self) private var boundaryStore
    @State private var clearing = false
    @State private var manualHome: ManualHome?

    @Query private var dismissed: [DismissedSuggestion]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        HomePickerView()
                    } label: {
                        LabeledContent(L("Дом"), value: manualHome?.name ?? L("Автоматически"))
                    }
                } footer: {
                    Text(L("Обычно дом определяется по месту, где снято больше всего дней. Укажите его вручную, если распознавание ошиблось. Ручной дом действует для всех лет."))
                }

                Section {
                    Stepper(L("Радиус дома: %@ км", "\(Int(homeRadiusKm))"), value: $homeRadiusKm, in: 20...500, step: 10)
                    Stepper(L("Разрыв в поездке: %@ ч", "\(Int(maxGapHours))"), value: $maxGapHours, in: 24...240, step: 12)
                    Stepper(L("Минимум фото: %@", "\(minPhotos)"), value: $minPhotos, in: 1...50)
                } header: {
                    Text(L("Распознавание поездок"))
                } footer: {
                    Text(L("Поездкой считаются фото, снятые дальше радиуса от дома. Если между фото прошло больше указанного разрыва — это разные поездки. Изменения применяются при следующем сканировании."))
                }

                Section {
                    Toggle(L("Скрывать служебные фото"), isOn: $hideUtility)
                } header: {
                    Text(L("Фото"))
                } footer: {
                    Text(L("Чеки, документы, фото экранов и досок не попадают в поездки, карточки и видео. Распознаются на устройстве (Vision), скрытые фото можно вернуть на странице поездки. Скриншоты не учитываются никогда. Действует для новых поездок."))
                }

                Section {
                    Toggle(L("Границы городов"), isOn: $useBoundaries)
                    if useBoundaries {
                        Button {
                            clearing = true
                            Task {
                                await boundaryStore.clear()
                                clearing = false
                            }
                        } label: {
                            HStack {
                                Text(L("Обновить границы"))
                                Spacer()
                                if clearing { ProgressView() }
                            }
                        }
                        .disabled(clearing)
                    }
                } header: {
                    Text(L("Карта"))
                } footer: {
                    Text(L("Настоящие границы городов загружаются с сервера TripAtlas (данные © участники OpenStreetMap) и сохраняются на устройстве. Для этого на сервер отправляются только координаты — средняя точка ваших фото в каждом городе. Если границу найти не удалось, город показывается пунктирным кругом."))
                }

                Section {
                    Button(L("Вернуть скрытые (%@)", "\(dismissed.count)")) {
                        try? context.delete(model: DismissedSuggestion.self)
                        try? context.save()
                    }
                    .disabled(dismissed.isEmpty)
                } footer: {
                    Text(L("Скрытые и удалённые поездки снова начнут предлагаться."))
                }

                Section {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label(L("Диагностика распознавания"), systemImage: "stethoscope")
                    }
                } footer: {
                    Text(L("Если поездок нашлось меньше, чем было, — здесь видно почему. Отчёт можно отправить разработчику."))
                }

                Section {
                    Link(destination: Self.privacyPolicyURL) {
                        Label(L("Политика конфиденциальности"), systemImage: "hand.raised")
                    }
                    Link(destination: Self.supportURL) {
                        Label(L("Поддержка"), systemImage: "questionmark.circle")
                    }
                }

                Section {
                    Label(L("Фото анализируются только на устройстве. Для названий городов (Apple) и их границ (сервер TripAtlas на данных OpenStreetMap) отправляются лишь координаты."), systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            // Срабатывает и при возврате с экрана выбора дома.
            .onAppear { manualHome = HomeStore.manual }
            .navigationTitle(L("Настройки"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Готово")) { dismiss() }
                }
            }
        }
    }

    /// Страницы на сервере границ (Server/geo/site): те же адреса указаны в App Store Connect.
    static let privacyPolicyURL = URL(string: "https://geo.agstatus.online/privacy")!
    static let supportURL = URL(string: "https://geo.agstatus.online/support")!
}
