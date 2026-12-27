# MANGOnotes

> Быстрые, приватные и полностью автономные нативные заметки для **Windows** и **Android**.

[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Android-f59e0b?style=flat-square)](#установка)
[![Flutter](https://img.shields.io/badge/Flutter-3.44.1-02569B?style=flat-square&logo=flutter&logoColor=white)](#сборка-из-исходников)
[![Storage](https://img.shields.io/badge/storage-SQLite%20WAL%20%28Offline--First%29-16a34a?style=flat-square)](#архитектура-и-структура-проекта)
[![License](https://img.shields.io/badge/license-MIT-64748b?style=flat-square)](LICENSE)

**MANGOnotes** создан на **Flutter / Dart** с локальной базой **SQLite** и собственным легковесным нативным хостом **Win32 / .NET 10** на Windows и **Android Native** на мобильных устройствах.

Без браузерного движка (Electron/WebView), без обязательных аккаунтов, подписок и телеметрии — все заметки, вложения и настройки хранятся локально на вашем устройстве.

---

## Основные возможности

### Организация и хранение
- **Офлайн-хранилище SQLite (WAL):** транзакционные миграции схемы, автоматический бэкап БД перед обновлением, надёжное локальное хранилище вложений с SHA-256 и защитой от обрыва записи.
- **Папки и умные папки:** вложенные папки, перетаскивание папок и заметок, индивидуальная сортировка, умные папки с конструктором правил (`И` / `ИЛИ`, отрицание, даты, теги, задачи, вложения).
- **Теги:** цветные `#теги` (кириллица, дефисы, подчёркивания), автодополнение прямо в тексте, мульти-фильтрация (`И` / `ИЛИ`), переименование, объединение и массовое удаление.
- **Организация списка:** единый компактный вид, закреплённые заметки и группы по дате создания, дате изменения, названию, тегу или папке с выбранным направлением сортировки. Поиск подсвечивает совпадения в списке и открытой заметке.
- **Настройка оформления:** светлая, тёмная и системная темы, готовые акцентные цвета и свой HEX (#RRGGBB). Компактные панели параметров сохраняют размеры текста и доступные области нажатия.
- **Портативный режим на Windows:** запуск с `--portable` или файлом-маркером `portable.mode` хранит все данные в `./portable-data` без прав администратора.

### Редактор
- **Rich Text:** заголовки и подзаголовки со сворачиваемыми разделами, основной и моноширинный стили, блочные цитаты, разделительные линии, 5 цветов выделения, выравнивание и LTR/RTL.
- **Списки и задачи:** маркированные, нумерованные (с многоуровневой нумерацией) и списки с тире; автоактивация `1. `, `- `, `* `; вложенные чек-листы с опциональной автосортировкой выполненных.
- **Интерактивные таблицы:** выделение ячеек, диапазонов, строк и столбцов, навигация `Tab` с автодобавлением строки, изменение ширины, вставка TSV из Excel и конвертация текст ↔ таблица.
- **Ссылки и вложения:** единые встроенные в текст ссылки на URL, приложения, заметки и разделы (`Ctrl+K`, `>>`). При явной вставке URL сайта безопасно подставляется название страницы, иначе остаётся кликабельный адрес. Один щелчок редактирует ссылку; Ctrl+ЛКМ на Windows или двойное касание Android открывает её. История навигации `Alt+←` / `Alt+→`, вставка картинок и векторное рисование сохранены.
- **Обратные ссылки:** в панели структуры и тегов видно, где находится каждое настоящее упоминание текущей заметки; переход открывает источник и подсвечивает соответствующий блок. Защищённые и удалённые заметки не раскрываются.
- **Экспорт заметок:** автономный адаптивный HTML с оформлением, изображениями и блоками заметки; PDF A4 с выделяемым текстом, кириллицей и активными внешними ссылками, без преобразования всей страницы в изображение. Markdown, TXT и отправка копии через буфер обмена также доступны.
- **Системные сервисы Windows:** системная проверка орфографии с языками и словарями Windows (в том числе RU/EN при наличии), предложения исправлений по правому клику на подчёркнутом слове, типографские автозамены, пикер эмодзи, системная диктовка (`Win+H`).

### Продуктивность и приватность
- **Quick Note (Windows):** компактное плавающее окно по глобальной клавише `Ctrl+Alt+Q`, системный трей, режим «Поверх всех окон», активный угол экрана, протокол `folio://` и букмарклет для браузеров.
- **Виджеты Android:** быстрые действия, выбранная заметка с датой и превью и интерактивный чек-лист. Если процесс Mango выгружен первый тап чек-листа открывает Mango для надёжного сохранения. Защищённые и удалённые заметки не показываются на домашнем экране. Подробнее: [настройка и ограничения виджетов](ANDROID_WIDGETS.md).
- **Многооконность (Windows):** открытие заметок в отдельных окнах с живой синхронизацией, сохранением геометрии, поддержкой нескольких мониторов и Per-Monitor V2 DPI.
- **Защита заметок:** шифрование на уровне устройства — **Windows Hello + DPAPI** на Windows и **BiometricPrompt + Android Keystore (AES-256-GCM)** на Android.
- **Голосовые заметки:** запись микрофона и компактное встроенное воспроизведение аудиовложений на Windows и Android; запись хранится в заметке и синхронизируется как обычное вложение.
- **Резервные копии и облачная синхронизация:** экспорт/импорт `.folio`; два альтернативных способа — **Nextcloud / WebDAV** (как и прежде) или **Google Drive** (вход через Google, автоматическое создание/поиск собственной папки `MANGOnotes`). Активен только выбранный способ. При обновлении существующая настройка Nextcloud остаётся активной; Google Drive не включается самостоятельно. Переход на другой провайдер только после подтверждения.
- **Конфиденциальность синхронизации:** текущие защищённые заметки не передаются в облако. Ранее загруженные версии могут остаться в истории облачного хранилища; отключение синхронизации не удаляет облачные копии. [Политика конфиденциальности](https://ktl-deep.github.io/MANGOnotes/privacy.html).

---

## Установка

Готовые сборки публикуются после автоматических проверок в разделе **[GitHub Releases — последняя стабильная версия](https://github.com/KTL-deep/MANGOnotes/releases/latest)**:

| Платформа | Артефакт | Описание |
|---|---|---|
| **Windows x64 (Установщик)** | [Скачать Setup.exe](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-Setup.exe) | Стандартная установка с ярлыками и деинсталлятором |
| **Windows x64 (Portable)** | [Скачать Portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-portable.zip) | Портативная сборка со встроенным .NET 10 Desktop Runtime |
| **Android (ARM64)** | [Скачать APK](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Android-arm64-v8a.apk) | Нативный APK для смартфонов и планшетов Android 9+ |

### Установка и автообновления Android через Obtainium

Устанавливать Mango и отслеживать новые версии можно через **[Obtainium](https://obtainium.imranr.dev/)**:

1. Откройте **Obtainium → Добавить приложение**.
2. Вставьте URL репозитория: `https://github.com/KTL-deep/MANGOnotes`.
3. Включите фильтрацию по архитектуре (или RegEx `.*arm64-v8a\.apk`).
4. Нажмите **Добавить** — Obtainium будет автоматически отслеживать новые стабильные релизы и предлагать обновление поверх установленной версии с той же подписью. Автоматическая установка зависит от настроек Obtainium и Android.

<details>
<summary>Готовый JSON для быстрого импорта в Obtainium</summary>

```json
{
  "id": "studio.folio.app",
  "url": "https://github.com/KTL-deep/MANGOnotes",
  "author": "KTL-deep",
  "name": "MANGOnotes",
  "additionalSettings": "{\"includePrereleases\":false,\"fallbackToOlderReleases\":true,\"filterReleaseTitlesByRegEx\":\"\",\"filterReleaseNotesByRegEx\":\"\",\"verifyLatestTag\":false,\"dontSortReleasesList\":false,\"useLatestAssetDateAsReleaseDate\":false,\"releaseTitleAsVersion\":false,\"trackOnly\":false,\"versionExtractionRegEx\":\"\",\"matchGroupToUse\":\"\",\"versionDetection\":true,\"apkFilterRegEx\":\".*arm64-v8a\\\\.apk\",\"autoApkFilterByArch\":true}"
}
```

</details>

> **Для разработчиков, собирающих собственный APK (не требуется для официального релиза):**
> Сгенерируйте постоянный keystore локально командой `.\android\create-release-keystore.ps1` и добавьте 4 секрета в GitHub Actions (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`). После однократной установки подписанного APK все последующие релизы будут ставиться поверх с сохранением всех данных.

---

## Архитектура и структура проекта

```text
app/
├── lib/
│   ├── main.dart                  # Оболочка приложения, навигация, список, настройки
│   ├── editor.dart                # Rich Text редактор, MarkController, блоки документа
│   ├── library.dart               # Состояние библиотеки, SQLite-операции, фильтры, синхронизация
│   ├── models.dart                # Модели Note, Folder, SystemFolders
│   ├── database.dart              # FFI winsqlite3.dll (Windows) / bridge (Android)
│   ├── platform.dart              # Платформенный канал folio/native
│   ├── drawing.dart               # Векторный холст рисования
│   ├── data/                      # Хранилище вложений, миграции, кэш, шорткаты, смарт-папки
│   ├── editor/                    # Таблицы, списки, ссылки, орфография, эмодзи, rich text
│   └── ui/                        # Тема, иконки, окна заметок/Quick Note, диалоги, тулбар
├── windows/                       # Нативный Win32 / .NET 10 хост, трей, Quick Note, SpellCheck, Hello
├── android/                       # Нативный Android-хост (SQLite, BiometricPrompt, Keystore)
├── test/                          # Flutter widget/regression и нативные E2E-проверки
├── .agents/skills/                # Проектные скиллы дизайна (UI, анимации, иконография)
├── .github/workflows/release.yml  # CI/CD сборки Windows (EXE + ZIP) и Android (APK)
├── build-windows.ps1              # Сборка Windows x64 Release
├── package-windows.ps1            # Упаковка Windows Portable ZIP
├── test-windows.ps1               # Запуск нативных Windows QA-проверок
└── build-android.ps1              # Сборка Android ARM64 Release APK
```

---

## Сборка из исходников

### Windows
**Требования:** Flutter `3.44.1+`, .NET SDK `10.0+` (для portable-лаунчера — Rust).

```powershell
# 1. Зависимости и проверки
flutter pub get
dart analyze lib test
flutter test --no-pub

# 2. Сборка Windows x64 Release
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-windows.ps1

# 3. Запуск (обычный или portable)
.\build\windows\x64\runner\Release\MANGOnotes.exe
.\build\windows\x64\runner\Release\MANGOnotes.exe --portable

# 4. Упаковка Portable ZIP
powershell -NoProfile -ExecutionPolicy Bypass -File .\package-windows.ps1

# 5. Нативные Windows QA-тесты
powershell -NoProfile -ExecutionPolicy Bypass -File .\test-windows.ps1 -RunName local-qa
```

### Android
**Требования:** Flutter `3.44.1+`, JDK `17`, Android SDK (`ANDROID_HOME`).

```powershell
flutter pub get
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-android.ps1
# Результат: build\app\outputs\flutter-apk\app-release.apk
```

---

## Документация

- [ROADMAP.md](ROADMAP.md) — поэтапный план развития.
- [ARCHITECTURE.md](ARCHITECTURE.md) — архитектура слоёв, модель данных и транзакционные миграции SQLite.
- [FEATURES.md](FEATURES.md) — матрица функций и статусов тестирования.
- [TEST_PLAN.md](TEST_PLAN.md) — план автоматического, ручного и нагрузочного тестирования.
- [WEBDAV_V2.md](WEBDAV_V2.md) — Nextcloud / WebDAV, режимы синхронизации, ограничения и переход на V2.
- [Google Drive](docs/GOOGLE_DRIVE_SYNC.md) — модель обмена, конфликтов и истории; [OAuth и сборка](docs/GOOGLE_DRIVE_OAUTH.md) — настройка проекта для разработчиков (официальный релиз не требует ручной конфигурации).
- [Голосовые заметки](docs/voice-notes.md) — запись и воспроизведение.
- [CHANGELOG.md](CHANGELOG.md) — история версий и изменений.
