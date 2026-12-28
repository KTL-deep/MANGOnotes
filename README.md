<div align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="104" alt="MANGOnotes">
  <h1>MANGOnotes</h1>
  <p>Простые заметки для Windows и Android.<br>Работают офлайн. Данные остаются у вас.</p>

  [![Windows](https://img.shields.io/badge/Windows-x64-64748b?style=flat-square)](#скачать)
  [![Android](https://img.shields.io/badge/Android-9%2B-64748b?style=flat-square)](#скачать)
  [![Stable release](https://img.shields.io/badge/stable-1.11.0-f59e0b?style=flat-square)](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.11.0)

  **[Скачать](#скачать) · [Что умеет Mango](#возможности) · [English](#english)**
</div>

## Тестовая ветка: синхронизация через Google приостановлена

Информация ниже описывает опубликованную 1.11.0. В сборках **из этой ветки** Google-входа и обмена с Google Диском нет на обеих платформах. Заметки остаются на устройстве; синхронизация через Nextcloud работает по-прежнему. [Переход и сохранность данных](archive/google-drive/README.md).

## Возможности

- **Быстрые заметки.** Папки, умные папки, цветные теги, поиск, закрепление и обратные ссылки.
- **Удобный редактор.** Форматирование текста, списки и задачи, таблицы, рисунки, картинки, файлы и ссылки.
- **Голосовые заметки.** Записывайте и воспроизводите аудио прямо внутри заметки; в Windows и Mango Voice текст можно расшифровать офлайн.
- **Быстрый доступ.** Виджеты на Android, плавающее окно Quick Note и многооконность в Windows.
- **Настройка под себя.** Светлая и тёмная темы, свой акцентный цвет, компактный интерфейс.
- **Ваши данные.** Локальное хранение, защищённые заметки, резервные копии, экспорт в PDF, HTML, Markdown и TXT. Облако необязательно.

<p align="center"><img src="docs/screenshots/windows-dark.png" width="720" alt="Реальный интерфейс редактора MANGOnotes в тёмной теме"></p>
<p align="center"><sub>Интерфейс Windows — демонстрационная заметка из тестовой сборки.</sub></p>

## Скачать

Актуальная версия — **[1.11.0](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.11.0)**.

| Платформа | Скачать |
|---|---|
| Windows x64 | [Установщик EXE](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Windows-x64-portable.zip) |
| Android 9+ (ARM64) · Mango | [APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Android-arm64-v8a.apk) |
| Android 9+ (ARM64) · Mango Voice | [APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/Mango-Voice-Android-arm64-v8a.apk) |

## Mango или Mango Voice?

| Возможность | Mango · Android | Mango Voice · Android | Windows |
|---|:---:|:---:|:---:|
| Заметки, редактор, запись и воспроизведение голоса | ✓ | ✓ | ✓ |
| Nextcloud / WebDAV | ✓ | ✓ | ✓ |
| Google Drive | ✓ | — | ✓ |
| Офлайн-расшифровка речи TinyASR | — | ✓ | ✓ |

На Android это два отдельных APK одного приложения. **Mango** для Google Drive и Nextcloud, **Mango Voice** для Nextcloud и офлайн-расшифровки. Одновременно устанавливается один вариант.

Чтобы сменить вариант, установите другой APK поверх текущего; перед переходом сделайте резервную копию. Не удаляйте приложение: заметки, папки, вложения и сохранённые настройки остаются на устройстве. Если Google Drive выбран, Mango Voice приостановит обмен до вашего выбора Nextcloud или локального режима. Данные не переносятся между облаками автоматически.

Для первой расшифровки потребуется скачать около **35 МБ** модели. Далее интернет не нужен. Выберите русский, английский или украинский язык, проверьте текст и вставьте его в заметку.

Обновление на Android через [Obtainium](https://obtainium.imranr.dev/): выберите один точный фильтр APK для своего варианта.

- Mango: `^MANGOnotes-Android-arm64-v8a\.apk$`
- Mango Voice: `^Mango-Voice-Android-arm64-v8a\.apk$`

## Конфиденциальность

Mango не требует облачного аккаунта для локальной работы. Запись и распознавание выполняются на устройстве. Синхронизация подключается только по вашему выбору. Текущие защищённые заметки не синхронизируются; ранее отправленные копии могут остаться в истории облака. Отключение обмена не удаляет облачные файлы. [Политика конфиденциальности](https://ktl-deep.github.io/MANGOnotes/privacy.html).

## Сборка из исходников

Разработчикам: [сборка, подпись и устройство проекта](docs/BUILD.md) · [подробный справочник возможностей](docs/PRODUCT_REFERENCE.md) · [архитектура](ARCHITECTURE.md) · [Nextcloud](WEBDAV_V2.md) · [Google Drive](docs/GOOGLE_DRIVE_SYNC.md) · [TinyASR и лицензии](docs/tinyasr.md) · [тестирование](TEST_PLAN.md) · [изменения версий](CHANGELOG.md).

Исходное приложение: [MIT](LICENSE). Совмещённые сборки с TinyASR: [GPLv3 или более поздняя версия](native/tinyasr/LICENSE), с сохранением исходных уведомлений MIT и лицензий сторонних компонентов. [Соответствующий исходный код релиза](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-corresponding-source.zip) · [Контрольные суммы](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/SHA256SUMS.txt).

## English

**MANGOnotes** is a compact, offline-first note-taking app for Windows and Android: rich-text editing, folders and tags, backlinks, search, checklists, tables, attachments, voice recordings, local backups and optional cloud sync.

Download **v1.11.0**: [Windows installer](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Windows-x64-Setup.exe) · [portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Windows-x64-portable.zip) · [Mango APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/MANGOnotes-Android-arm64-v8a.apk) · [Mango Voice APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.11.0/Mango-Voice-Android-arm64-v8a.apk).

Two Android editions: **Mango** (Nextcloud and Google Drive, no TinyASR) and **Mango Voice** (Nextcloud and offline TinyASR, no Google Drive). Switching editions preserves local notes and saved settings; automatic cloud migration is not performed. Windows retains both sync providers and supports speech transcription. A one-time model download of around 35 MB is needed; afterwards recognition is local. Transcribed text is editable before insertion.

[Source build instructions](docs/BUILD.md) · [Licensing and TinyASR](docs/tinyasr.md) · [Privacy policy](https://ktl-deep.github.io/MANGOnotes/privacy.html)
