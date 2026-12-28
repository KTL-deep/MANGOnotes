<div align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="104" alt="MANGOnotes">
  <h1>MANGOnotes</h1>
  <p>Простые заметки для Windows и Android.<br>Работают офлайн. Данные остаются у вас.</p>

  [![Windows](https://img.shields.io/badge/Windows-x64-64748b?style=flat-square)](#установка)
  [![Android](https://img.shields.io/badge/Android-9%2B-64748b?style=flat-square)](#установка)
  [![Stable release](https://img.shields.io/badge/stable-1.10.0-f59e0b?style=flat-square)](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.10.0)

  **[Скачать](#установка) · [Что умеет Mango](#возможности) · [English](#english)**
</div>

## Возможности

- **Быстрые заметки.** Папки, умные папки, цветные теги, поиск, закрепление и обратные ссылки.
- **Удобный редактор.** Форматирование текста, списки и задачи, таблицы, рисунки, картинки, файлы и ссылки.
- **Голосовые заметки.** Записывайте и воспроизводите аудио прямо внутри заметки.
- **Быстрый доступ.** Виджеты на Android, плавающее окно Quick Note и многооконность в Windows.
- **Персонализация.** Светлая и тёмная темы, свой акцентный цвет, компактный интерфейс.
- **Ваши данные.** Локальное хранение, защищённые заметки, резервные копии, экспорт в PDF, HTML, Markdown и TXT. Облако необязательно: активен только выбранный вами способ синхронизации.

## Установка

Последняя опубликованная стабильная версия: **[1.10.0](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.10.0)**.

| Платформа | Скачать |
|---|---|
| Windows x64 | [Установщик EXE](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-portable.zip) |
| Android 9+ (ARM64) | [APK](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Android-arm64-v8a.apk) |

Официальный APK можно обновлять через [Obtainium](https://obtainium.imranr.dev/). Добавьте URL этого репозитория и укажите точный фильтр имени файла: `^MANGOnotes-Android-arm64-v8a\.apk$`. Этот фильтр предназначен для обычной версии и не должен автоматически выбирать другой вариант приложения. После публикации Mango Voice для него используйте отдельный точный фильтр `^Mango-Voice-Android-arm64-v8a\.apk$`; не оставляйте оба варианта в одном правиле автообновления. [Инструкция по импорту](docs/BUILD.md#obtainium).

## Mango и Mango Voice

> **В разработке.** Mango Voice и локальная расшифровка ещё не входят в опубликованный релиз 1.10.0. Таблица отражает запланированные варианты после успешной проверки; новых ссылок на загрузку пока нет.

| Возможность | Mango · Android | Mango Voice · Android | Mango · Windows |
|---|:---:|:---:|:---:|
| Заметки, редактор, запись и воспроизведение голоса | ✓ | ✓ | ✓ |
| Nextcloud / WebDAV | ✓ | ✓ | ✓ |
| Google Drive | ✓ | — | ✓ |
| Расшифровка речи TinyASR | — | Планируется | Планируется |

На Android это два отдельных APK одного приложения: обычный **Mango** с Google Drive и **Mango Voice** с офлайн-расшифровкой речи. Одновременно используется один вариант. Цель обновления поверх установленного приложения — сохранить заметки, папки, вложения и настройки синхронизации. Перед переходом сделайте резервную копию и не удаляйте приложение. Поддержка перехода будет объявлена после проверки совместимости.

Если ранее был выбран Google Drive, в Mango Voice он недоступен: пользователь сам выбирает Nextcloud или локальное хранение. Программа не переносит данные в другое облако самостоятельно.

Для распознавания записи потребуется один раз скачать около **35 МБ** модели TinyASR. Дальше распознавание выполняется на устройстве без интернета. Текст можно проверить и исправить перед вставкой в заметку. Планируются русский, английский и украинский языки.

Windows сохраняет оба способа синхронизации; добавление распознавания зависит от успешного тестирования.

## Конфиденциальность

Mango не требует облачного аккаунта для локальной работы. Текущие защищённые заметки не синхронизируются; ранее отправленные копии могут остаться в истории облака. Отключение синхронизации не удаляет облачные копии. [Политика конфиденциальности](https://ktl-deep.github.io/MANGOnotes/privacy.html).

## Сборка из исходников

Разработчикам: [сборка, подпись и устройство проекта](docs/BUILD.md) · [подробный справочник возможностей](docs/PRODUCT_REFERENCE.md) · [архитектура](ARCHITECTURE.md) · [Nextcloud](WEBDAV_V2.md) · [Google Drive](docs/GOOGLE_DRIVE_SYNC.md) · [TinyASR и лицензии](docs/tinyasr.md) · [тестирование](TEST_PLAN.md) · [изменения версий](CHANGELOG.md).

Исходное приложение: [MIT](LICENSE). Экспериментальная сборка с TinyASR: [GPLv3 или более поздняя версия](native/tinyasr/LICENSE), с сохранением исходных уведомлений MIT и лицензий сторонних компонентов.

## English

**MANGOnotes** is a compact, offline-first note-taking app for Windows and Android: rich-text editing, folders and tags, backlinks, search, checklists, tables, attachments, voice recordings, local backups and optional cloud sync.

The stable **v1.10.0** supports Nextcloud/WebDAV and Google Drive. Download the [Windows installer](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-Setup.exe), [portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Windows-x64-portable.zip) or [Android APK](https://github.com/KTL-deep/MANGOnotes/releases/latest/download/MANGOnotes-Android-arm64-v8a.apk).

Two Android editions are planned after testing: **Mango** (Nextcloud and Google Drive, no TinyASR) and **Mango Voice** (Nextcloud and offline TinyASR, no Google Drive). Switching editions is intended to preserve local notes and saved settings; automatic cloud migration is not performed. Windows is planned to retain both sync providers and add transcription upon successful verification. The local model requires a one-time download of around 35 MB. Transcribed text is editable before insertion.

[Source build instructions](docs/BUILD.md) · [Licensing and TinyASR](docs/tinyasr.md) · [Privacy policy](https://ktl-deep.github.io/MANGOnotes/privacy.html)
