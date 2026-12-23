import SwiftUI

struct UserGuideView: View {
    @ObservedObject private var l10n = L10n.shared
    @State private var searchText = ""

    private var isRussian: Bool { l10n.language == .ru }

    private struct GuideItem: Identifiable {
        let id = UUID()
        let icon: String
        let title: String
        let detail: String
    }

    private struct GuideSection: Identifiable {
        let id = UUID()
        let header: String
        let items: [GuideItem]
    }

    private var sections: [GuideSection] {
        isRussian ? russianSections : englishSections
    }

    private var filteredSections: [GuideSection] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return sections }
        return sections.compactMap { sec in
            let matched = sec.items.filter {
                $0.title.lowercased().contains(q) || $0.detail.lowercased().contains(q)
            }
            return matched.isEmpty ? nil : GuideSection(header: sec.header, items: matched)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Quick search field
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.noirStone)
                    TextField(isRussian ? "Поиск функции (например: LUT, Анаморф, 180°)" : "Search feature (e.g. LUT, Anamorphic, 180°)", text: $searchText)
                        .font(.system(size: 14))
                        .foregroundColor(.noirPaper)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.noirPaper.opacity(0.5))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.bmPanel)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.bmBorder, lineWidth: 0.8))

                ForEach(filteredSections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.header)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.6)
                            .foregroundColor(.noirStone)

                        VStack(spacing: 10) {
                            ForEach(section.items) { item in
                                HStack(alignment: .top, spacing: 11) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundColor(.noirStone)
                                        .frame(width: 28, height: 28)
                                        .background(Color.noirStone.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(.noirPaper)
                                        Text(item.detail)
                                            .font(.system(size: 12.5))
                                            .foregroundColor(.noirPaper.opacity(0.72))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(Color.bmElevated.opacity(0.65))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.bmPanel)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.bmBorder, lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
        }
        .background(Color.bmBackground)
        .navigationTitle(l10n.t("guide_title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Russian Complete Manual

    private var russianSections: [GuideSection] {
        [
            GuideSection(header: "1. БЫСТРЫЙ СТАРТ И ЖЕСТЫ НА ЭКРАНЕ", items: [
                GuideItem(icon: "hand.tap", title: "Тап по экрану — Фокус и экспозиция", detail: "Нажмите в любую точку кадра, чтобы навести резкость и замерить яркость именно по этому объекту."),
                GuideItem(icon: "sun.max", title: "Свайп вверх / вниз — Яркость (EV)", detail: "Проведите одним пальцем вертикально по видоискателю, чтобы быстро сделать кадр светлее или темнее (-2.0…+2.0 EV) без открытия меню."),
                GuideItem(icon: "arrow.up.left.and.arrow.down.right", title: "Щипок (Pinch) и панель Зума", detail: "Сводите/разводите пальцы для плавного зума. Нажмите на активный объектив (0.5× / 1× / 2× / 5×), чтобы открыть выдвижную панель плавного зума."),
                GuideItem(icon: "hand.point.up.left", title: "Тап двумя пальцами — Чистый экран", detail: "Скрывает весь интерфейс, оставляя только картинку. Повторный тап или иконка глаза возвращают кнопки."),
                GuideItem(icon: "camera.circle", title: "Стоп-кадр во время записи", detail: "Во время съёмки 4K-видео в верхней панели появляется иконка фотоаппарата — она сохраняет готовый кадр с LUT и эффектами прямо в «Фото» (удобно для обложек Reels/YouTube)."),
                GuideItem(icon: "lock.fill", title: "Блокировка экрана при записи (Touch Lock)", detail: "Нажмите на замочек во время записи, чтобы случайно не сбить фокус или не остановить съёмку. Для разблокировки удерживайте кнопку внизу 0.5 секунды.")
            ]),
            GuideSection(header: "2. ВЕРХНЯЯ ПАНЕЛЬ (ЭКСПОЗИЦИЯ И ЦВЕТ)", items: [
                GuideItem(icon: "film", title: "FPS — Частота кадров", detail: "24 fps — классическая киношная плавность; 30 fps — универсальный стандарт для Reels и блогов; 60 fps — максимальная плавность и замедление (Slow-Mo) при монтаже."),
                GuideItem(icon: "timer", title: "SHUTTER — Выдержка и правило 180°", detail: "AUTO — камера сама подбирает свет. Режим 180° фиксирует выдержку вдвое короче FPS (например 1/48 для 24 fps), создавая естественное киношное размытие движения."),
                GuideItem(icon: "dial.medium", title: "ISO — Светочувствительность", detail: "Чем ниже ISO (50–200), тем чище картинка без шума. Повышайте ISO только в темноте."),
                GuideItem(icon: "thermometer.sun", title: "WB и TINT — Баланс белого и оттенок", detail: "WB отвечает за тепло/холод (3200K лампа — 5600K день — 6500K тень). TINT убирает лишний зелёный или пурпурный оттенок (есть кнопка AUTO).")
            ]),
            GuideSection(header: "3. 10-BIT APPLE LOG 2 И КИНОПРЕСЕТЫ (LUT)", items: [
                GuideItem(icon: "cube", title: "Зачем нужен 10-bit Apple Log 2", detail: "Захватывает максимум динамического диапазона: небо не выгорает в белое, а тени сохраняют детали. Кнопка «LOG 2» слева вверху временно выключает LUT, чтобы сравнить сырой Log с покрашенным кадром."),
                GuideItem(icon: "slider.horizontal.3", title: "Базовый True Neutral и скруббер LUT", detail: "По умолчанию включён чистый кино-нейтральный пресет True Neutral. Во вкладке «Пресеты» можно одним движением пальца по нижней шкале быстро листать все 21 пресет, менять силу (25%–100%) и включать/выключать кнопками OFF | ON. Цветная точка рядом с названием подсказывает характер оттенка."),
                GuideItem(icon: "square.and.arrow.down", title: "Свои .cube LUT и «Запись с LUT»", detail: "В Настройках можно импортировать любые файлы .cube. Если «Запись с LUT» включена — видео сохраняется сразу красивым и готовым к публикации; если выключена — в файл пишется чистый 10-bit Log 2 для покраски на компьютере.")
            ]),
            GuideSection(header: "4. КИНОЭФФЕКТЫ (FX): ОПТИКА, ПЛЁНКА И ПЕЧАТЬ", items: [
                GuideItem(icon: "rays", title: "Анаморф, Блики и Порог", detail: "Ползунок «Анаморф» (0%–100%) даёт живую геометрию цилиндрической кино-линзы с плавным растяжением углов и краёв без чёрных полос. Отдельные ползунки «Блики» и «Порог» рисуют мягкие оптические лучи на реальных источниках света в 4K 60 fps."),
                GuideItem(icon: "sparkles", title: "Bloom — Оптическое свечение", detail: "Имитирует стеклянный диффузионный фильтр: мягко окутывает лампы, окна и блики тёплым киношным ореолом. При запуске всегда выключен."),
                GuideItem(icon: "sun.max.fill", title: "Halation — 35mm плёночный ореол", detail: "Добавляет благородное красно-оранжевое свечение вокруг ярких контрастных границ, как на настоящей 35-мм киноплёнке."),
                GuideItem(icon: "film.stack", title: "Grain — Настоящее 35mm зерно", detail: "Накладывает органическую текстуру 35-мм плёнки в реальном времени (одинаковый размер в превью и в 4K-записи)."),
                GuideItem(icon: "photo.artframe", title: "Печать 2383 и Film Compression", detail: "Печать добавляет плотность и глубокий цвет киноплёнки Kodak 2383. Film Compression мягко сжимает пересветы без изменения оттенков кожи и теней."),
                GuideItem(icon: "paintpalette", title: "Вкладка COLOR (Тени / Света / Цвет / Виньетка)", detail: "Тонкая подстройка картинки прямо поверх выбранного LUT в реальном времени.")
            ]),
            GuideSection(header: "5. ФОКУС И ИНСТРУМЕНТЫ ОПЕРАТОРА", items: [
                GuideItem(icon: "viewfinder", title: "2× Punch-In (Лупа резкости)", detail: "В шторке «Фокус» приближает центр кадра в 2 раза только на экране (не попадает в запись), чтобы идеально поймать резкость по глазам."),
                GuideItem(icon: "arrow.left.and.right", title: "Rack Focus A → B", detail: "Задайте точку фокуса A (например, ближний предмет) и точку B (человек на фоне) — камера плавно переведёт фокус между ними с выбранной скоростью."),
                GuideItem(icon: "rectangle.split.2x1", title: "Режим «До / После» (Split View)", detail: "Делит экран пополам: слева чистый сигнал камеры, справа — с LUT, эффектами и ретушью. В саму запись полоса не попадает."),
                GuideItem(icon: "waveform.path.ecg", title: "Waveform, Гистограмма, False Color и Зебра", detail: "Профессиональный контроль света: Зебра штрихует пересветы, False Color красит кадр по зонам яркости (розовый — идеальная кожа, красный — пересвет), Waveform показывает яркость по всей ширине кадра."),
                GuideItem(icon: "aspectratio", title: "Анаморфот (1.33× / 1.55×) и Рамки кадра", detail: "Растягивает картинку от анаморфотных линз до правильных пропорций с чёрными кино-полосами. Рамка 9:16 показывает безопасные зоны Reels/TikTok.")
            ]),
            GuideSection(header: "6. ПРОФИЛИ C1–C3, ТЕЛЕСУФЛЁР И ХРАНИЛИЩЕ", items: [
                GuideItem(icon: "square.stack.3d.up", title: "Профили съёмки C1 / C2 / C3", detail: "В Настройках удерживайте кнопку C1, C2 или C3, чтобы сохранить текущий набор (FPS, разрешение, LUT, эффекты, ретушь). Обычный тап мгновенно загружает сохранённый профиль."),
                GuideItem(icon: "text.alignleft", title: "Встроенный Телесуфлёр", detail: "Иконка текста в верхней панели открывает бегущую строку прямо под камерой. Можно менять скорость, размер шрифта (A- / A+) и редактировать текст."),
                GuideItem(icon: "externaldrive", title: "Внешний USB-C SSD, Медиа и Слейт", detail: "Можно писать 4K-видео напрямую на внешний SSD. В «Медиа» у каждого ролика виден паспорт (4K · FPS · размер), а в плеере есть кнопка «Стоп-кадр» для сохранения фото из любого момента видео.")
            ]),
            GuideSection(header: "7. ЗВУК PRO И ПРО-АССИСТЕНТЫ", items: [
                GuideItem(icon: "mic", title: "Микрофон, Gain, Лимитер и Low-Cut 80 Гц", detail: "Выбирайте встроенный, Bluetooth или USB-C микрофон. «Лимитер» защищает от хрипа на громких звуках, а «Фильтр ветра 80 Гц» убирает гул улицы и кондиционера. Аудиометр удерживает пик (Peak Hold) при перегрузе."),
                GuideItem(icon: "gearshape.2", title: "Про-ассистенты (выключены при старте)", detail: "Блокировка WB/Фокуса при старте записи, запись кнопкой громкости, переворот 180° (Rig Mode для клеток/стабилизаторов), Эко-режим 30fps для снижения нагрева и звуковой сигнал REC.")
            ])
        ]
    }

    // MARK: - English Complete Manual (for EN / ES / DE / JA / ZH)

    private var englishSections: [GuideSection] {
        [
            GuideSection(header: "1. QUICK START & VIEWFINDER GESTURES", items: [
                GuideItem(icon: "hand.tap", title: "Tap to Focus & Meter", detail: "Tap anywhere on the viewfinder to focus and meter exposure on that exact sensor point (works in Portrait, Landscape, Front & Rig Flip)."),
                GuideItem(icon: "sun.max", title: "Vertical Swipe — Quick EV Brightness", detail: "Drag up or down with one finger on the viewfinder to smoothly adjust exposure bias (-2.0…+2.0 EV) without opening any drawer."),
                GuideItem(icon: "arrow.up.left.and.arrow.down.right", title: "Pinch & Pull-Out Zoom Panel", detail: "Pinch to zoom smoothly. Tap the active lens pill (0.5× / 1× / 2× / 5×) to open the smooth zoom slider panel."),
                GuideItem(icon: "hand.point.up.left", title: "Two-Finger Tap — Clean View", detail: "Hides all HUD overlays for a clean full-screen viewfinder. Tap with two fingers again or tap the eye button to restore."),
                GuideItem(icon: "camera.circle", title: "Live Still Frame Grab", detail: "While recording 4K video, tap the camera icon in the top bar to save a full-resolution graded photo (with LUT & FX) straight to Photos."),
                GuideItem(icon: "lock.fill", title: "Touch Lock During Recording", detail: "Tap the lock icon while recording to prevent accidental taps. Hold the unlock pill for 0.5s to unlock.")
            ]),
            GuideSection(header: "2. TOP EXPOSURE & COLOR BAR", items: [
                GuideItem(icon: "film", title: "FPS — Frame Rate", detail: "24 fps for cinema motion, 30 fps for standard social/YouTube, 60 fps for smooth action or slow-motion playback."),
                GuideItem(icon: "timer", title: "SHUTTER & 180° Rule", detail: "AUTO adapts automatically. 180° locks shutter speed to 2× FPS (e.g. 1/48 at 24 fps) for natural cinematic motion blur."),
                GuideItem(icon: "dial.medium", title: "ISO Sensitivity", detail: "Keep ISO low (50–200) for cleanest shadows; raise only in low-light environments."),
                GuideItem(icon: "thermometer.sun", title: "WB & TINT", detail: "WB sets color temperature (3200K–6500K). TINT balances green/magenta shift with an instant AUTO toggle.")
            ]),
            GuideSection(header: "3. 10-BIT APPLE LOG 2 & LUT PRESETS", items: [
                GuideItem(icon: "cube", title: "10-bit Apple Log 2", detail: "Captures maximum highlight and shadow latitude. Tap the top-left LOG 2 badge anytime to toggle RAW Log vs Graded preview."),
                GuideItem(icon: "slider.horizontal.3", title: "True Neutral Default & Scrubber", detail: "Starts on studio-calibrated True Neutral. Open Presets to scrub all 21 LUTs in one thumb stroke, cycle strength (25%–100%), or toggle OFF | ON. Color dots indicate each LUT's tonal cast."),
                GuideItem(icon: "square.and.arrow.down", title: "Custom .cube Import & Record with LUT", detail: "Import any .cube 3D LUT in Settings. Turn 'Record with LUT' ON for ready-to-post footage, or OFF to record pure 10-bit Log 2 for desktop grading.")
            ]),
            GuideSection(header: "4. CINEMA FX: OPTICS, FILM & PRINT", items: [
                GuideItem(icon: "rays", title: "Anamorphic Optics, Flares & Threshold", detail: "Anamorphic slider (0%–100%) adds cylindrical cinema lens corner/edge curvature with zero black bars, while independent Flares and Threshold sliders render fast 60 fps optical streaks on true light sources in Gold, Blue, or Neutral."),
                GuideItem(icon: "sparkles", title: "Optical Bloom & 35mm Halation", detail: "Bloom adds soft diffusion glow to highlights; Halation adds authentic 35mm amber-crimson edge scatter. Both start OFF."),
                GuideItem(icon: "film.stack", title: "Real 35mm Film Grain", detail: "2048×2048 organic celluloid grain atlas matched 1:1 between viewfinder and 4K recording."),
                GuideItem(icon: "photo.artframe", title: "Kodak 2383 Print & Film Compression", detail: "Print adds rich Kodak 2383 dye density and contrast; Film Compression smoothly rolls off bright highlights without shifting skin tones.")
            ]),
            GuideSection(header: "5. FOCUS, MONITORING & ANAMORPHIC", items: [
                GuideItem(icon: "viewfinder", title: "2× Focus Punch-In & Rack Focus A→B", detail: "Punch-In magnifies the center 2× in preview only for critical focus. Rack Focus smoothly pulls focus between saved points A and B."),
                GuideItem(icon: "rectangle.split.2x1", title: "Split View (Before / After)", detail: "Splits the viewfinder to compare raw camera vs graded + retouched output in real time (preview only)."),
                GuideItem(icon: "waveform.path.ecg", title: "Waveform, False Color, Zebras & Anamorphic", detail: "Pro exposure scopes plus 1.33× / 1.55× letterboxed anamorphic desqueeze and Reels safe-zone guides.")
            ]),
            GuideSection(header: "6. CUSTOM PROFILES C1–C3, TELEPROMPTER & AUDIO", items: [
                GuideItem(icon: "square.stack.3d.up", title: "Custom Profiles C1 / C2 / C3", detail: "Long-press C1, C2, or C3 in Settings to save your entire camera + LUT + FX setup. Tap to recall instantly."),
                GuideItem(icon: "text.alignleft", title: "Built-In Teleprompter", detail: "Tap the script icon in the top bar for scrolling text right below the lens with adjustable speed and A- / A+ font size."),
                GuideItem(icon: "mic", title: "Pro Audio (Low-Cut 80 Hz, Limiter & Peak Hold)", detail: "Choose any built-in, Bluetooth, or USB-C mic. Low-Cut 80 Hz removes wind/rumble; Limiter prevents clipping; VU meter holds peaks.")
            ])
        ]
    }
}
