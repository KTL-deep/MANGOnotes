# Сборка, подпись и устройство MANGOnotes

Ниже — команды для стабильной ветки версии 1.11.0. Для сборок с распознаванием смотрите [TinyASR](tinyasr.md). Это документация разработчика, а не действия, необходимые для обычной установки.

> **Для разработчиков, собирающих собственный APK (не требуется для официального релиза):**
> Сгенерируйте постоянный keystore локально командой `.\android\create-release-keystore.ps1` и добавьте 4 секрета в GitHub Actions (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`). Обновление поверх установленного приложения требует того же application ID и сертификата подписи, а также совместимого versionCode. Не удаляйте приложение для перехода на обновление.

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
Для сборки с TinyASR установите Rust и MSVC, затем включите `$env:MANGO_TINYASR_ENABLED = 'true'` как описано в [инструкции TinyASR](tinyasr.md).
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
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-android.ps1 -Edition Standard
# Mango: build\app\outputs\flutter-apk\app-release.apk
# Mango Voice: после установки NDK и Rust (см. TinyASR)
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-android.ps1 -Edition Voice
# Mango Voice: build\app\outputs\flutter-apk\app-speech-release.apk
```

## Obtainium

Для обычной Android-версии добавьте репозиторий `https://github.com/KTL-deep/MANGOnotes` в [Obtainium](https://obtainium.imranr.dev/) и укажите точный фильтр APK. Он исключает случайный выбор другого варианта приложения. Для Mango Voice используйте фильтр `^Mango-Voice-Android-arm64-v8a\.apk# Сборка, подпись и устройство MANGOnotes

Ниже — команды для стабильной ветки версии 1.11.0. Для сборок с распознаванием смотрите [TinyASR](tinyasr.md). Это документация разработчика, а не действия, необходимые для обычной установки.

> **Для разработчиков, собирающих собственный APK (не требуется для официального релиза):**
> Сгенерируйте постоянный keystore локально командой `.\android\create-release-keystore.ps1` и добавьте 4 секрета в GitHub Actions (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`). Обновление поверх установленного приложения требует того же application ID и сертификата подписи, а также совместимого versionCode. Не удаляйте приложение для перехода на обновление.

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
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-android.ps1 -Edition Standard
# Mango: build\app\outputs\flutter-apk\app-release.apk
# Mango Voice: после установки NDK и Rust (см. TinyASR)
powershell -NoProfile -ExecutionPolicy Bypass -File .\build-android.ps1 -Edition Voice
# Mango Voice: build\app\outputs\flutter-apk\app-speech-release.apk
```

## Obtainium

Для обычной Android-версии добавьте репозиторий `https://github.com/KTL-deep/MANGOnotes` в [Obtainium](https://obtainium.imranr.dev/) и укажите точный фильтр APK. Он исключает случайный выбор другого варианта приложения. . Автоматическая установка зависит от настроек Obtainium и Android.

<details>
<summary>JSON для импорта обычной версии</summary>

```json
{
  "id": "studio.folio.app",
  "url": "https://github.com/KTL-deep/MANGOnotes",
  "author": "KTL-deep",
  "name": "MANGOnotes",
  "additionalSettings": "{\"includePrereleases\":false,\"fallbackToOlderReleases\":true,\"filterReleaseTitlesByRegEx\":\"\",\"filterReleaseNotesByRegEx\":\"\",\"verifyLatestTag\":false,\"dontSortReleasesList\":false,\"useLatestAssetDateAsReleaseDate\":false,\"releaseTitleAsVersion\":false,\"trackOnly\":false,\"versionExtractionRegEx\":\"\",\"matchGroupToUse\":\"\",\"versionDetection\":true,\"apkFilterRegEx\":\"^MANGOnotes-Android-arm64-v8a\\\\.apk$\",\"autoApkFilterByArch\":true}"
}
```

</details>

## Дополнительная документация

- [План развития](../ROADMAP.md)
- [Матрица функций и статусов](../FEATURES.md)
- [План QA](../TEST_PLAN.md) и [проверки релиза](../RELEASE_QA.md)
- [Виджеты Android: настройка и ограничения](../ANDROID_WIDGETS.md)
- [Голосовые заметки](voice-notes.md)
- [Google Drive: модель синхронизации](GOOGLE_DRIVE_SYNC.md) и [OAuth для разработчиков](GOOGLE_DRIVE_OAUTH.md)
- [Nextcloud / WebDAV](../WEBDAV_V2.md)
- [Журнал изменений](../CHANGELOG.md)
