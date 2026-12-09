# ARCHITECTURE — Архитектура Folio

### Сохранение версий вложений (Windows, Unreleased)

Изменённые байты получают новый локальный ID; уже сохранённая версия не перезаписывается. Создание новых файлов вложений и запись заметки, метаданных вложений и путей на удаление выполняются строго внутри одной транзакции SQLite (`BEGIN IMMEDIATE`). Таблица `attachment_cleanup` содержит пути выведенных из оборота версий: файлы удаляются после COMMIT, а при открытии библиотеки под `BEGIN IMMEDIATE` очередь доочищается и одновременно удаляются все незарегистрированные управляемые файлы `*.bin` и временные `*.bin.tmp`, оставшиеся после принудительного завершения процесса до COMMIT. Исключительная блокировка записи SQLite не даёт очистке затронуть файл, который в этот момент записывает другое окно или процесс. При исключении до COMMIT новые файлы текущей операции удаляются после ROLLBACK.

Импорт не наследует локальные пути и ID отправителя. Открытые файловые блоки должны содержать байты, включая пустую строку base64 для пустого файла. При обновлении существующей БД Windows используется `VACUUM INTO`; ошибка создания резервной копии останавливает миграцию.

## 1. Обзор текущего состояния (Baseline v1.0.0+1)

Приложение **Folio** построено как нативное Flutter-приложение с локальной БД SQLite и тонким платформенным хостом.

```text
app/
├── lib/
│   ├── main.dart       (1957 строк) — App shell, тема, 3-панельный UI, список заметок, настройки
│   ├── editor.dart     (1212 строк) — MarkController, NoteEditor, блоки text/check/table/drawing/file
│   ├── library.dart    (423 строки) — Library (ChangeNotifier), очередь сохранения, фильтры, бэкап, WebDAV
│   ├── drawing.dart    (212 строк)  — InkSheet, InkPainter (рукописный холст)
│   ├── database.dart   (153 строки) — FFI-обёртка над winsqlite3.dll (Windows) / bridge (Android)
│   ├── models.dart     (131 строка) — Модели Note и Folder, uid(), tagSet, matchesRule()
│   └── platform.dart   (54 строки)  — BasicMessageChannel 'folio/native'
├── windows/
│   ├── Program.cs      — .NET 10 WinForms/Win32 хост flutter_windows.dll + нативные сервисы
│   ├── Hello.cs        — WinRT IUserConsentVerifierInterop (Windows Hello, привязан к HWND)
│   ├── launcher.rs     — #![no_std] портативный лаунчер с встроенным .NET runtime
│   ├── Folio.csproj    — Сборка Win32-хоста
│   └── app.manifest    — asInvoker + longPathAware
├── android/            — Каркас Android FlutterActivity + SQLite + BiometricPrompt/Keystore (отложено)
├── test/
│   └── native_checks.dart — 58 E2E-проверок внутри реального Flutter Windows Engine
├── toolchain/flutter/  — Локальный SDK Flutter 3.44.1 / Dart 3.12.1 (без .git)
├── Folio.csproj        — Корневая MSBuild-точка входа (вызывает build-windows.ps1)
├── build-windows.ps1   — Прямая AOT-компиляция Dart + сборка Win32-хоста
├── test-windows.ps1    — Сборка и запуск test/native_checks.dart в реальном движке
└── package-windows.ps1 — Сборка portable-пакета packages/Folio-Windows-x64.zip
```

### Подтверждённые факты окружения (Этап 0)
- **ОС:** Windows 11 (`Microsoft Windows NT 10.0.26300.0`, x64).
- **Flutter / Dart:** `3.44.1` (stable) / `3.12.1` (в `app/toolchain/flutter`).
- **SQLite:** системная `C:\Windows\System32\winsqlite3.dll` версии **3.53.4** с нативно включённым **FTS5** (`CREATE VIRTUAL TABLE t USING fts5(x)` -> `SQLITE_OK (0)`).
- **.NET SDK:** `10.0.401` (WinForms/Win32 хост, Per-Monitor V2 DPI).
- **Rust:** `rustc 1.99.1` (для сборки portable-лаунчера).
- **Статический анализ:** `dart analyze lib test` -> 0 ошибок и 0 предупреждений.

---

## 2. Выявленные архитектурные ограничения

1. **Монолитность UI-слоя:** `lib/main.dart` (1957 строк) и `lib/editor.dart` (1212 строк) совмещают навигацию, состояние, диалоги и отрисовку. При добавлении многооконности, галереи, браузера вложений, Quick Note и настроек файлы станут неподдерживаемыми.
2. **Ключ-значение в SQLite без миграций и FTS5:**
   - Сейчас все записи хранятся в одной таблице `records(id, kind, payload JSON)`, а все заметки загружаются в память целиком при старте (`Library.open`).
   - Отсутствует `PRAGMA user_version` / журнал миграций.
   - Поиск выполняется линейным перебором `n.plain.toLowerCase().contains(...)` в RAM.
3. **Inline base64-вложения:** файлы хранятся в JSON внутри `records.payload`. Для 1000–10 000 заметок, PDF, аудиозаписей и сканов это приведёт к деградации памяти и скорости автосохранения.
4. **Блочная модель редактора:** каждый текстовый блок — отдельный `TextField`, поэтому нет сквозного выделения текста между блоками, сворачиваемых разделов, inline-ссылок `>>` и сложных таблиц.
5. **Однооконный Win32-хост:** `windows/Program.cs` управляет одним `FlutterWindow` без сохранения геометрии, многооконности, системного трея, глобальных хоткеев, drag-and-drop из Проводника, Windows OCR/SpellCheck/Audio API.
6. **Ограничения сборки в рабочей среде:**
   - `flutter` не находится в `PATH`, а копия `toolchain/flutter` не содержит `.git`, поэтому стандартный `flutter.bat` не запускается.
   - При открытом `Folio.exe` скрипт `build-windows.ps1` падает на `Copy-Item flutter_windows.dll` из-за блокировки DLL запущенным процессом.

---

## 3. Целевая слоистая архитектура (инкрементальный переход)

Переход выполняется без «большой переписки», пошагово начиная с Этапа 1 и Этапа 2:

```text
lib/
├── core/               # Общие утилиты, ID, ошибки, локализация (l10n), тема и токены дизайн-системы
├── domain/             # Независимые модели, интерфейсы репозиториев, правила умных папок, математический движок
├── data/               # SQLite-движок (FFI), миграции, FTS5-индекс, файловое хранилище вложений, криптография
├── platform/           # Контракты и адаптеры ОС (WindowsChannel / AndroidChannel / заглушки для тестов)
├── features/           # Функциональные модули:
│   ├── workspace/      # Главное окно, разделители, многооконность, шорткаты
│   ├── folders/        # Дерево папок, системные папки, умные папки, теги
│   ├── notes_list/     # Список, галерея, группировка, сортировка, массовые действия
│   ├── editor/         # Rich Text, сворачиваемые разделы, списки, чек-листы, таблицы, ссылки, математика
│   ├── attachments/    # Менеджер файлов, браузер вложений, PDF-просмотрщик, сканер
│   ├── drawing/        # Векторное рисование, Windows Ink, Markup
│   ├── audio/          # Диктофон, плеер, локальная транскрипция
│   ├── search/         # FTS5-поиск, фильтры, интеллектуальные запросы, OCR-очередь
│   ├── quick_note/     # Быстрая заметка и трей
│   ├── security/       # Пароль (AES-256-GCM + KDF), Windows Hello, автоблокировка
│   ├── io/             # Импорт (TXT/RTF/HTML/MD/ENEX) и экспорт (PDF/MD/печать)
│   ├── ai/             # Опциональные Writing Tools (Ollama / OpenAI-compatible)
│   └── settings/       # Все категории настроек, portable-режим, диагностика
└── main.dart           # Точка входа (главное окно / вторичное окно / Quick Note)
```

---

## 4. Схема данных и стратегия миграций (Этап 2+)

### Принципы сохранности данных
- Перед выполнением любой миграции БД создаётся автоматическая резервная копия `folio.sqlite.bak-v<N>`.
- Все миграции выполняются внутри транзакции (`BEGIN IMMEDIATE ... COMMIT`) с обновлением `PRAGMA user_version`.
- Миграция v1 → v2 читает существующую таблицу `records`, переносит папки и заметки в нормализованные таблицы, извлекает inline `file`-блоки в `<data-dir>/attachments/<attachment_id>.bin` (для защищённых заметок — в зашифрованном виде `.enc`), и сохраняет совместимость ID.

### Целевые таблицы SQLite (поэтапно)
- `folders`: `id`, `name`, `parent_id`, `sort_order`, `is_smart`, `smart_rules_json`, `sort_by`, `sort_dir`, `view_mode`, `updated_at`, `removed`.
- `notes`: `id`, `folder_id`, `title`, `preview`, `pinned`, `locked`, `lock_mode`, `cipher_blob`, `is_quick_note`, `is_math_note`, `created_at`, `updated_at`, `opened_at`, `deleted_at`, `purged`.
- `note_tags`: `note_id`, `tag` (индекс по `tag` для мгновенного подсчёта и фильтрации).
- `note_links`: `source_note_id`, `target_note_id`, `target_section_id` (обратные ссылки и автообновление названий).
- `attachments`: `id`, `note_id`, `kind`, `name`, `mime`, `size_bytes`, `storage_rel_path`, `thumb_rel_path`, `encrypted`, `ocr_text`, `transcript_json`, `created_at`.
- `notes_fts` (`USING fts5`, Этап 8): индекс незащищённых заметок (`title`, `body`, `tags`, `attachment_names`, `ocr_text`, `transcript_text`) с BM25-ранжированием.
- `settings`: `key`, `value` (тема, акцент, геометрия окон, ширины панелей, хоткеи, политика корзины, пути).

---

## 5. Платформенный слой Windows (`windows/`)

Хост `windows/Program.cs` (C# / .NET 10) остаётся тонкой нативной обвязкой вокруг `flutter_windows.dll` и расширяется модульно по этапам:
- `WindowManager.cs` и `WindowState.cs` (**реализовано на Этапе 1**): `ApplicationContext` для нескольких окон, `window-state.json`, `ClampToScreens` для мультимониторности, полноэкранный режим (`F11`), `DwmSetWindowAttribute` для тёмной рамки, живая синхронизация `BroadcastLibraryChanged`.
- `TrayAndHotkeys.cs` (Этап 6 / 14): системный трей, `RegisterHotKey`, Quick Note окно, активный угол, автозапуск, URI `folio://`.
- `ShellIntegration.cs` (Этап 3 / 7 / 14): Drag-and-Drop из Проводника, расширенный буфер обмена, печать, Windows SpellChecker.
- `MediaAndOcr.cs` (Этап 7 / 8 / 10): WinRT `Windows.Data.Pdf`, `Windows.Media.Ocr`, WIA/камера, WASAPI-запись и воспроизведение.
- `Security.cs` (Этап 12): расширение `Hello.cs` + Windows CNG / AES-256-GCM + безопасная очистка временных файлов.

---

## 6. Готовность к будущим расширениям
- **WebDAV / Nextcloud:** существующая модель `updated_at` + tombstones (`purged`, `removed`) сохраняется в новых таблицах, чтобы будущая синхронизация оставалась совместимой.
- **Android (Этап 17):** вся бизнес-логика, парсеры (Markdown, ENEX, математика, умные папки), модели и формат БД остаются кроссплатформенными на чистом Dart, изолированными от `windows/`.
