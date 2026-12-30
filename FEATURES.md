# FEATURES — Матрица функций Folio

## Актуально для 1.13.0

| Возможность | Статус |
|---|---|
| Внутренние ссылки `[[Заметка]]` / `[[Заметка\|подпись]]` и подсказки | TESTED — Windows/Android, визуальный ввод без сохранения завершённых маркеров |
| Inter и компактные таблицы, ширина по редактору, высота по содержимому, вертикальное выравнивание | TESTED — Windows/Android |
| HTML: семантические вложенные списки и интерактивные чекбоксы | TESTED — изменение галочки только в экспортированном HTML, не в исходной заметке |
| Проверка релиза через 5 с при каждом запуске | TESTED — одна проверка, центральное уведомление; загрузка только после нажатия «Обновить» |
| Установка подписанного обновления | Windows Portable/Setup текущего пользователя после обычного выхода; Android — подтверждение ОС; одноразовое согласие на версию, без постоянного автообновления |
| Визуальные Markdown-сокращения: списки, задачи, цитаты, заголовки H1–H3, основные inline-стили | TESTED — Windows/Android, видимый результат и быстрый ввод |
| Наследуемое зачёркивание текста вложенных пунктов; неизменные собственные состояния и стили | TESTED — Windows/Android, Undo/Redo, повторное открытие, сортировка смешанных потомков |
| Nextcloud/WebDAV | Поддерживаемый способ синхронизации, локальная работа без аккаунта |
| TinyASR: локальная расшифровка записей | Windows и единый Android Mango |
| Google Drive | ARCHIVED — в 1.12.0 отключён без удаления данных, [порядок перехода](archive/google-drive/README.md) |

Остальная матрица ниже отражает исторические этапы разработки; текущие варианты установки и возможности описаны в [README](README.md).

Статусы функций согласно ТЗ:
- `TODO` — не реализовано;
- `IN PROGRESS` — в разработке / частично реализовано;
- `IMPLEMENTED` — реализовано в коде, требуется доп. проверка/тестирование;
- `TESTED` — реализовано и подтверждено автоматическими проверками (`test/native_checks.dart`);
- `BLOCKED` — заблокировано внешними ограничениями окружения;
- `DEFERRED` — отложено по ТЗ (синхронизация, совместная работа, Android).

> Текущая функциональная веха Windows: этап 6 и предрелизная стабилизация. Последний прогон хранилища и интерфейса: [185 проверок](shots/crash-release-verify-3/results.json) (код выхода 0). Дополнительно проверен распакованный portable ZIP (`packages/MANGOnotes-Windows-x64.zip`) с очищенным `PATH` и встроенным `runtime\dotnet.exe` (отдельная чистая ВМ Windows без установленного `.NET` на этой машине не запускалась).

| Сценарий хранилища Windows | Статус | Подтверждение |
|---|---|---|
| Ошибка SQLite при защите или замене вложения сохраняет исходные байты | TESTED | Повторное открытие изолированной библиотеки в `test/native_checks.dart` |
| Замена файла той же длины сохраняет новые байты | TESTED | Проверка содержимого файла после повтора записи |
| Импорт без вложенных байтов не читает локальный файл | TESTED | Отказ импорта ссылки на чужое вложение |
| Очистка после фиксации шифротекста и повтор при открытии | TESTED | Нативная проверка DPAPI и восстановление очереди очистки |
| Восстановление предмиграционной копии | TESTED | Отдельная БД, `integrity_check`, сверка исходного вложения |
| Очистка незафиксированного файла после принудительного завершения процесса до COMMIT | TESTED | Реальный `Process.kill(sigkill)` до COMMIT + проверка конкурентной записи под `BEGIN IMMEDIATE` в `test/native_checks.dart` |

---

## Архитектурные требования

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Локальная БД SQLite (Windows `winsqlite3.dll` 3.53.4) | `TESTED` | `lib/database.dart`, WAL + `secure_delete=ON` |
| Полнотекстовый поиск SQLite FTS5 | `TODO` | `winsqlite3.dll` поддерживает FTS5 (`fts5_rc=0`), таблицы FTS5 ещё не созданы |
| Структурированный Rich Text редактор | `IN PROGRESS` | `lib/editor.dart` (`MarkController` + блочный документ) |
| Управляемое локальное хранилище вложений | `TESTED` | `lib/data/attachment_store.dart`, `<data-dir>/attachments/<id>.bin` + таблица SQLite `attachments` с SHA-256 |
| Автоматические миграции БД | `TESTED` | `lib/data/migrations.dart`, `PRAGMA user_version` (`v2`), `schema_migrations`, автобэкап `folio.sqlite.bak-v0` |
| Независимые слои UI / бизнес-логика / хранение | `IN PROGRESS` | Выделены `lib/data/` и `lib/ui/`; дальнейшая декомпозиция по этапам |
| Платформозависимые адаптеры Windows / Android | `IMPLEMENTED` | `lib/platform.dart`, `windows/Program.cs`, `windows/WindowManager.cs`, `windows/WindowState.cs`, `windows/Hello.cs`, `android/` |
| Возможность будущего подключения WebDAV / Nextcloud | `IMPLEMENTED` | `lib/library.dart` (`sync`, `merge`); живая проверка сети не проводилась; дальнейшее развитие отложено по ТЗ |
| Полностью автономная работа без интернета | `TESTED` | `lib/main.dart`, `lib/database.dart` |
| Отсутствие регистрации и подписки | `TESTED` | Локальный запуск без аккаунтов |
| Portable-запуск без прав администратора | `IMPLEMENTED` | `--portable` или маркер `portable.mode` рядом с `Folio.exe` → `<exeDir>/portable-data`, `windows/app.manifest` (`asInvoker`) |

---

## Этап 1. Интерфейс Windows

| Функция | Статус | Детали / Файлы |
|---|---|---|
| 3-панельный интерфейс (папки/теги, список, редактор) | `TESTED` | `lib/main.dart` (`wide >= 1000`, `medium >= 700`, `phone < 700`) |
| Навигация: системные, пользовательские, вложенные, умные папки, теги, счётчики | `TESTED` | `lib/main.dart` (`sidebar`, `folderRow`, `nav`) |
| Список заметок: название, дата, превью, миниатюра, пин, замок, группировка по датам | `TESTED` | `lib/main.dart` (`noteList`, `noteCard`, `dateGroup`) |
| Редактор: название, дата, содержимое, панель инструментов | `TESTED` | `lib/editor.dart` (`NoteEditor`) |
| Изменение ширины панелей | `TESTED` | `lib/ui/split_divider.dart`, `lib/main.dart`, сохранение в `settings` (`sidebarWidth`, `listWidth`), двойной клик — сброс |
| Скрытие боковой панели | `TESTED` | `lib/main.dart` (`toggleSidebar`, `Ctrl+\`), сохранение `showFolders` в SQLite |
| Сохранение положения и размеров окна | `TESTED` | `windows/WindowState.cs` (`window-state.json`, `Normal` / `Maximized`) |
| Открытие заметок в отдельных окнах | `TESTED` | `windows/WindowManager.cs`, `lib/ui/note_window.dart`, контекстное меню / двойной клик / кнопка в шапке |
| Работа с несколькими окнами | `TESTED` | `windows/WindowManager.cs` (`ApplicationContext` + `BroadcastLibraryChanged` + `PRAGMA busy_timeout=5000`, `Ctrl+0`, `Ctrl+W`) |
| Полноэкранный режим (`F11`) | `TESTED` | `windows/Program.cs` (`ToggleFullscreen`), кнопка в шапке и `F11` / `Esc` |
| Светлая и тёмная темы | `TESTED` | `lib/ui/theme.dart` + нативный заголовок Windows (`DwmSetWindowAttribute`) |
| Системная тема Windows | `IMPLEMENTED` | `ThemeMode.system` в `lib/main.dart` + автосинхронизация DWM titlebar |
| Настраиваемый акцентный цвет | `TESTED` | `lib/ui/theme.dart` (6 палитр: Янтарь, Кобальт, Шалфей, Слива, Коралл, Графит), сохранение в `settings` |
| Поддержка масштабирования DPI | `TESTED` | `HighDpiMode.PerMonitorV2`, обработчик `DpiChanged`, проверка `dpi >= 96` |
| Поддержка нескольких мониторов | `IMPLEMENTED` | `WindowStateStore.ClampToScreens()` (`Screen.AllScreens`), метаданные `monitorCount >= 1` проверены |
| Контекстные меню | `TESTED` | `lib/main.dart` (`noteMenu` + правый клик по папкам в боковой панели) |
| Подсказки (Tooltips) | `IMPLEMENTED` | `TooltipThemeData` и подсказки с горячими клавишами |
| Клавиатурная навигация | `IMPLEMENTED` | `Ctrl+N`, `Ctrl+Shift+N`, `Ctrl+D`, `Ctrl+0`, `Ctrl+F`, `Ctrl+Shift+F`, `Ctrl+,`, `Ctrl+W`, `Ctrl+\`, `F11`, `F2`, `F6`, `Delete`, `↑`/`↓`, `Enter`, `Esc`, `Ctrl+Y`, `Ctrl+Alt+T`, `Ctrl+Shift+L`, `Ctrl+Shift+A` |

---

## Этап 2. Заметки, папки и локальное хранение

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Создание и редактирование заметок | `TESTED` | `lib/library.dart`, `lib/editor.dart` |
| Автосохранение и обработка ошибок записи | `TESTED` | `lib/library.dart` (`_enqueue`, `retrySaving`, закрытие окна ждёт `flush`) |
| Название на основании первой строки | `TESTED` | `Note.effectiveTitle` и `Note.previewText` (`lib/models.dart`) |
| Дублирование заметки | `TESTED` | `Library.duplicateNote`, `Ctrl+D`, меню заметки |
| Перемещение заметки | `TESTED` | `lib/main.dart` (`move`, `pickDestinationFolder`, drag-and-drop) |
| Копирование заметки в другую папку | `TESTED` | `Library.copyNote`, «Скопировать в папку…» в меню и массовых действиях |
| Закрепление и открепление | `TESTED` | `lib/main.dart`, `lib/library.dart` |
| Удаление (в корзину), восстановление, окончательное удаление | `TESTED` | `lib/library.dart` (`trash`, `restore`, `purge` + очистка файлов вложений) |
| Множественный выбор и массовые операции | `TESTED` | `Ctrl+Click`, `Shift+Click`, `Ctrl+A`, кнопка выбора, `bulk-action-bar` (`bulkPin`, `bulkMove`, `bulkCopy`, `bulkTrash`, `bulkRestore`, `bulkPurge`) |
| Недавно открытые заметки | `TESTED` | Таблица SQLite `recent_notes`, `Library.markOpened`, раздел «Недавно открытые» |
| Даты создания и изменения | `TESTED` | `Note.created`, `Note.updated`, переключение даты в шапке редактора (`lib/editor.dart`) |
| Папки: создание, переименование, удаление, вложенность, сворачивание, счётчики | `TESTED` | `lib/main.dart`, `lib/library.dart` |
| Перетаскивание папок (изменение порядка / родителя) | `TESTED` | `_FolderDrag`, `moveFolder` (защита от циклов), `reorderFolder` (drag-and-drop + меню) |
| Перемещение заметок перетаскиванием | `IMPLEMENTED` | `_NoteDrag` (`LongPressDraggable` + `DragTarget`, поддержка переноса нескольких выбранных заметок) |
| Системные папки: Все заметки, Заметки, Недавно удалённые (30 дней) | `TESTED` | `lib/library.dart`, `lib/main.dart` |
| Системные папки: Быстрые заметки, Импортированные, Математические, Записи разговоров (условно) | `TESTED` | `SystemFolders`, условное отображение `hasCallRecordings`, автонаправление импорта в `imported` |
| Сортировка по названию, дате создания, дате изменения | `TESTED` | `lib/library.dart` (`effectiveSort`, `setSortForView`) |
| Сортировка по возрастанию/убыванию и индивидуально для каждой папки | `TESTED` | `Folder.sortBy`, `Folder.sortAsc`, `viewSorts` + сброс к сортировке по умолчанию |
| Группировка: Закреплённые, Сегодня, Вчера, Последние 7 дней | `TESTED` | `lib/main.dart` (`dateGroup`) |
| Группировка: Последние 30 дней, Месяцы, Годы | `TESTED` | `lib/main.dart` (`dateGroup`), `shots/stage2-verified/stage2-groups.png` |
| Уникальный стабильный идентификатор заметки | `TESTED` | `uid()` в `lib/models.dart` |

---

## Этап 3. Rich Text редактор

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Стили: Название, Заголовок, Подзаголовок, Основной, Моноширинный | `TESTED` | `lib/editor.dart` (`MarkController`, `Ctrl+Shift+T/H/J/B/M`) |
| Блочная цитата и разделительная линия | `TESTED` | `lib/editor.dart` (`quote` / `Ctrl+'`, блок `divider` / `Ctrl+L`) |
| Полужирный, курсив, подчёркивание, зачёркивание | `TESTED` | `lib/editor.dart` (`Ctrl+B/I/U`, `Ctrl+Shift+X`) |
| 5 цветов выделения (розовый, фиолетовый, голубой, зелёный, оранжевый) | `TESTED` | `lib/editor/rich_text_utils.dart` (`hl:pink`, `hl:purple`, `hl:blue`, `hl:green`, `hl:orange`) |
| Семейство шрифта, размер, цвет текста, сброс форматирования | `TESTED` | `lib/editor.dart`, `RichTextCatalog` (`font:*`, `size:*`, `color:*`, `clearFormatting`) |
| Выравнивание текста (лево/центр/право/ширина) и направление письма (LTR/RTL) | `TESTED` | `lib/editor.dart` (`b['align']`, `b['dir']`) |
| Undo и Redo | `TESTED` | `lib/editor.dart` (`_history`/`_future`, `Ctrl+Z`, `Ctrl+Y`, `Ctrl+Shift+Z`) |
| Вырезание, копирование, базовая вставка | `IMPLEMENTED` | Встроено в Flutter `TextField` + `copyRichSelection` |
| Вставка без форматирования (`Ctrl+Shift+V`), с исходным (HTML) и с текущим стилем | `TESTED` | `MarkController.insertTextWithMode`, `RichClipboard`, `windows/SpellCheck.cs` (`CF_HTML`) |
| Перетаскивание выделенного текста между абзацами | `IMPLEMENTED` | `_TextSnippetDrag` (`Draggable` + `DragTarget` в `lib/editor.dart`) |
| Проверка орфографии (Windows SpellCheck API) и пользовательский словарь | `TESTED` | `windows/SpellCheck.cs` (`ISpellCheckerFactory`), `lib/editor/spell_dialog.dart`, `Library.customDictionary` |
| Автокоррекция и типографские автозамены (`--`, `...`, `->`, кавычки, EN/RU опечатки) | `TESTED` | `TextTransforms.apply` (`lib/editor/rich_text_utils.dart`), переключатели в меню редактора |
| Предиктивный ввод, эмодзи/спецсимволы, диктовка Windows (`Win+H`), офлайн-перевод выделенного текста | `IMPLEMENTED` | `_predictiveSuggestions`, `emoji_picker.dart`, `TriggerWindowsDictation`, `spell_dialog.dart` |
| Поддержка Unicode и IME | `TESTED` | Кириллица и `composing` range в `MarkController` |
| Сворачиваемые разделы (заголовки, подзаголовки, вложенность, сохранение, поиск по скрытому) | `TESTED` | `SectionTree` (`lib/editor/rich_text_utils.dart`), шевроны `collapse-*` и бейдж скрытых блоков |
| Сохранение курсора, выделения и фокуса при использовании панели форматирования | `TESTED` | `FocusScope(canRequestFocus: false)` + `_restoreFocusAndSelection` (`lib/editor.dart`) |

---

## Этап 4. Списки и таблицы

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Маркированные и нумерованные списки (с независимой многоуровневой нумерацией) | `TESTED` | `lib/editor.dart`, `lib/editor/list_table_utils.dart` (`ListUtils.numberFor`, `bulletGlyph`, `Ctrl+Shift+7/9`) |
| Списки с тире (`—`) | `TESTED` | `lib/editor.dart` (`list: 'dash'`, `Ctrl+Shift+8`) |
| Многоуровневые списки (отступы 0..5, `Tab` / `Shift+Tab`) | `TESTED` | `lib/editor.dart` (`indent`, `focus()` `onKeyEvent`) |
| Автоматическое продолжение списка по Enter и выход на пустом пункте | `TESTED` | `lib/editor.dart` (`continueList`) |
| Изменение типа списка, преобразование текста в список, перемещение пунктов (`Ctrl+Shift+Up/Down`, перетаскивание), `Shift+Enter` | `TESTED` | `lib/editor.dart` (`listStyle`, `moveActiveBlock`, `_BlockMoveDrag`, `insertSoftBreak`) |
| Чек-листы: интерактивные чекбоксы, вложенные задачи, преобразование текста в чек-лист (`Ctrl+Shift+L`, `Ctrl+Shift+U`) | `TESTED` | `lib/editor.dart` (`type: 'check'`, `convertTextToChecklist`, `toggleActiveCheckItem`) |
| Перетаскивание задач, отметить/снять все, автосортировка выполненных (с настройкой в Settings) | `TESTED` | `lib/editor/list_table_utils.dart` (`ChecklistUtils.setAll`, `sortContiguousRun`), `Library.autoSortChecklists`, `lib/main.dart` |
| Таблицы: вставка 2×2 (`Ctrl+Alt+T`), добавление/удаление любых строк и столбцов (`Ctrl+Alt+Arrows`) | `TESTED` | `lib/editor/table_block.dart` (`TableBlockWidget`), `TableUtils.insertRow/insertColumn/removeRow/removeColumn` |
| Перемещение строк и столбцов (с сохранением стилей), перетаскивание таблицы | `TESTED` | `TableUtils.moveRow/moveColumn`, `_BlockMoveDrag` (`lib/editor.dart`) |
| Выделение ячейки, диапазона (`Shift+Click`), строки, столбца и всей таблицы; многострочный текст (`Alt+Enter`) и форматирование ячеек | `TESTED` | `lib/editor/table_block.dart` (`tbl-row-*`, `tbl-col-*`, `tbl-all-*`, `cellStyles`: bold/italic/align) |
| Вставка из Excel (TSV), копирование таблиц (TSV + HTML), навигация `Tab`/`Shift+Tab` + автодобавление строки, конвертация текст ↔ таблица | `TESTED` | `lib/editor/list_table_utils.dart` (`TableUtils.parseTsv/pasteTsv/exportTsv/exportHtml/textToCells/cellsToText`), `TableBlockWidgetState.tabStep` |

---

## Этап 5. Теги, умные папки и галерея

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Теги через `#`, кириллица, дефисы, подчёркивания, несколько тегов | `TESTED` | `TagUtils` (`lib/data/smart_folder_rules.dart`), `Note.tagSet`, `lib/ui/tag_pill.dart` |
| Панель тегов и фильтрация по одному тегу | `TESTED` | `lib/main.dart` (`sidebar`, `toggleTagFilter`) |
| Автодополнение тегов при вводе (в строке тегов и по `#` внутри текста) | `TESTED` | `lib/editor.dart` (`_tagInputSuggestions`, `_tagSuggestions`, `TagUtils.suggestions`) |
| Фильтрация по всем (AND) / любому (OR) выбранному тегу | `TESTED` | `lib/library.dart` (`visible`, `tagMatchMode`), `lib/main.dart` (`tag-match-all`/`tag-match-any`) |
| Переименование, объединение, массовое удаление, преобразование тега в обычный текст | `TESTED` | `Library.renameTag`, `mergeTags`, `deleteTag`/`deleteTags`, `convertTagToPlainText`, контекстные меню в боковой панели и редакторе |
| Автоматическое скрытие неиспользуемых тегов | `TESTED` | `Library.tags()` вычисляется динамически по активным заметкам |
| Умные папки: конструктор правил AND/OR, отрицание, диапазоны дат и относительные периоды, папка, вложения/типы, чек-листы/задачи, быстрые/закреплённые/защищённые | `TESTED` | `SmartFolderRule` (`lib/data/smart_folder_rules.dart`), `showSmartFolderDialog` (`lib/ui/smart_folder_dialog.dart`) |
| Создание, редактирование критериев, переименование, преобразование обычной папки в умную, удаление без удаления заметок | `TESTED` | `Library.createSmartFolder`, `updateSmartFolder`, `convertFolderToSmart`, `removeFolder` |
| Режим галереи (карточки, миниатюры текста/вложений/рисунков, адаптивная сетка, сортировка, мультивыбор, закрепление, контекстные меню, перетаскивание, `Ctrl+1`/`Ctrl+2`) | `TESTED` | `GalleryViewWidget` (`lib/ui/gallery_view.dart`), `lib/main.dart` (`view-mode-list`/`view-mode-gallery`, `gallery-back-btn`) |

---

## Этап 6. Ссылки и Quick Note

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Внешние ссылки: автодетект URL и URI приложений, добавление/редактирование/удаление (`Ctrl+K`), открытие в браузере/приложении | `TESTED` | `LinkUtils` (`lib/editor/link_utils.dart`), `showLinkDialog` (`lib/ui/link_dialog.dart`), `QuickNoteHost.OpenUrl` (`windows/QuickNoteHost.cs`) |
| Карточки предпросмотра сайтов (`type: 'link'`, OpenGraph с офлайн-фолбэком) | `TESTED` | `NoteEditorState.addLinkPreviewCard`, `QuickNoteHost.FetchLinkPreviewAsync` |
| Внутренние ссылки на заметки и конкретные разделы (`>>` с автодополнением, стабильные ID, собственный текст или автообновление при переименовании) | `TESTED` | `LinkUtils.searchTargets`, `syncNoteLinkTitles`, `acceptLinkTarget`, `focusSection` (`lib/editor.dart`) |
| История навигации Назад / Вперёд (`Alt+Left` / `Alt+Right`) и обработка удалённых целевых заметок | `TESTED` | `NavigationHistory`, `nav-back`/`nav-forward` (`lib/main.dart`), диалог восстановления/удаления битой ссылки (`lib/editor.dart`) |
| Quick Note для Windows: глобальная горячая клавиша (`Ctrl+Alt+Q`), иконка в системном трее, компактное плавающее окно, поверх других окон, быстрое скрытие (`Esc`), автосохранение, новая/продолжение последней, папка «Быстрые заметки», вставка изображений/файлов/текста, открытие в основном редакторе, сохранение геометрии, опциональный активный угол экрана | `TESTED` | `windows/QuickNoteHost.cs`, `windows/WindowManager.cs`, `windows/WindowState.cs`, `lib/ui/quick_note_window.dart`, `lib/main.dart` (настройки Quick Note) |
| Интеграция с браузерами на Windows (захват ссылки/выделения из буфера, протокол `folio://` в `HKCU`, букмарклет для Chrome/Edge/Firefox) | `TESTED` | `QuickNoteHost.CaptureBrowserContext`, `RegisterUriProtocol`, `LinkUtils.browserBookmarklet`, `parseFolioUri` |

---

## Этап 7. Вложения, PDF и сканы

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Добавление вложений через диалог файлов (до 25 МБ) | `IMPLEMENTED` | `Native.pick()`, `windows/Program.cs` |
| Встроенный предпросмотр изображений + zoom (`InteractiveViewer`) | `TESTED` | `lib/editor.dart` |
| Открытие PDF и произвольных файлов внешним приложением | `IMPLEMENTED` | `Native.open()` через временную папку `Folio-preview` |
| Перетаскивание из Проводника, вставка из буфера, множественное добавление | `TODO` | Не реализовано |
| Управление вложениями (переименование, копирование, экспорт, отправка, компактный/крупный вид, ресайз) | `TODO` | Есть только удаление блока |
| Типы вложений: видео, аудио, сканы, веб-карточки, гео-точки | `TODO` | Не реализовано |
| Браузер вложений по категориям (`Ctrl+3`) | `TODO` | Не реализовано |
| Встроенный просмотр и редактирование страниц PDF | `TODO` | Не реализовано |
| Сканирование (импорт, камера/сканер, обрезка, поворот, фильтры, многостраничность) | `TODO` | Не реализовано |

---

## Этап 8. Поиск и OCR

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Базовый поиск по заголовку, тексту, тегам, чек-листам, таблицам, именам файлов | `TESTED` | `lib/library.dart` (`visible`, in-memory) |
| Исключение защищённых заметок из поиска | `TESTED` | `lib/library.dart` (`!n.locked`) |
| Полнотекстовый поиск SQLite FTS5, релевантность, подсветка, папка, недавние запросы, корзина | `TODO` | Не реализовано |
| Поиск внутри заметки (`Ctrl+F`, счётчик, далее/назад, подсветка) | `TODO` | Сейчас `Ctrl+F` фокусирует поиск по списку заметок |
| Поисковые фильтры и интеллектуальный поиск (естественный язык) | `TODO` | Не реализовано |
| OCR (печатный текст, сканы, PDF без текстового слоя, RU/EN, фоновая индексация) | `TODO` | Не реализовано |

---

## Этап 9. Рисование и разметка

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Базовый холст рисования (5 цветов, толщина, ластик, нажим пера, отмена штриха) | `TESTED` | `lib/drawing.dart` (`InkSheet`, `InkPainter`) |
| Расширенные кисти (монолинер, маркер, карандаш, мелок, перьевая, тростниковая, акварель) | `TODO` | Не реализовано |
| Фигуры, линии, стрелки, текстовые блоки, подписи, прозрачность, заливка, угол пера | `TODO` | Не реализовано |
| Лассо, выделение/перемещение/масштабирование/дублирование/группировка/частичное стирание | `TODO` | Не реализовано |
| Windows Ink (наклон, типы пера) | `TODO` | Сейчас только `PointerEvent.pressure` |
| Markup поверх изображений, PDF и сканов | `TODO` | Не реализовано |

---

## Этап 10. Аудиозаписи и транскрипция

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Диктофон (запись, выбор микрофона, пауза, дозапись, воспроизведение, ±15 с, экспорт) | `TODO` | Не реализовано |
| Локальная транскрипция речи, таймкоды, поиск, индексация, импорт записей разговоров | `TODO` | Не реализовано |

---

## Этап 11. Математические заметки

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Вычисления в тексте (арифметика, %, функции, переменные, зависимости, режимы, без eval) | `TODO` | Не реализовано |
| Системный раздел «Математические заметки» | `TODO` | Не реализовано |

---

## Этап 12. Импорт, экспорт и безопасность

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Импорт резервных копий `.folio`, простых `.txt` и `.md` | `IMPLEMENTED` | `lib/main.dart` (`import`), `lib/library.dart` (`merge`) |
| Импорт RTF, RTFD, HTML, Markdown→RichText, ENEX, Stickies, пакетный импорт папок/вложений/отчёт | `TODO` | Не реализовано |
| Экспорт заметки в `.txt` и бэкапа `.folio` | `IMPLEMENTED` | `lib/main.dart`, `lib/library.dart` |
| Экспорт в PDF (с кириллицей), Markdown, копирование/вставка Markdown, экспорт вложений, печать | `TODO` | Не реализовано |
| Защита заметки: Windows Hello + DPAPI шифрование, автоблокировка при скрытии, `lockAll`, снятие защиты | `TESTED` | `lib/library.dart`, `windows/Program.cs`, `windows/Hello.cs` (Hello UI-согласие требует ручной проверки) |
| Пользовательский пароль (AES-256-GCM + KDF), подсказка, смена/сброс пароля, автоблокировка по таймеру | `TODO` | Сейчас только Windows Hello + DPAPI (`CurrentUser`) |
| Защита вложений, миниатюр, временных файлов и очистка кэша | `IN PROGRESS` | Вложения шифруются вместе с заметкой, но `open()` пишет незашифрованную копию в `%TEMP%\Folio-preview` без автоочистки |

---

## Этап 13. ИИ-функции

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Модуль Writing Tools (Ollama + облачные провайдеры, правка/перевод/резюме/тон/генерация, предпросмотр) | `TODO` | Не реализовано |

---

## Этап 14. Системная интеграция и настройки

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Настройки: тема, язык (RU/EN), экспорт/импорт бэкапа | `TESTED` | `lib/main.dart` (`settings`) |
| Расширенные настройки (акцент, масштаб, шрифт, сортировка, чек-листы, математика, Quick Note, хоткеи, корзина, безопасность, OCR, аудио, ИИ, каталог данных, диагностика) | `TODO` | Не реализовано |
| Системный трей, глобальные хоткеи, автозапуск, уведомления, печать, Проводник, URI `folio://`, детекторы данных, виджеты | `TODO` | Не реализовано |

---

## Этап 15. Совместное редактирование

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Совместное редактирование, шаринг, права, история активности, `@упоминания` | `DEFERRED` | Отложено по ТЗ до отдельной серверной архитектуры |

---

## Этап 16. Тестирование и релиз Windows

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Автоматические тесты Windows (`test-windows.ps1`, 170 проверок) | `TESTED` | `test/native_checks.dart`, `shots/stage6-verified/results.json` |
| Portable-сборка (`packages/Folio-Windows-x64.zip`) | `IMPLEMENTED` | `package-windows.ps1` + `windows/launcher.rs` |
| Нагрузочные тесты (100 / 1 000 / 10 000 заметок), аудит утечек памяти, per-user установщик | `TODO` | Запланировано на Этап 16 |

---

## Этап 17. Android

| Функция | Статус | Детали / Файлы |
|---|---|---|
| Android-приложение (каркас `android/`, сборка APK/AAB, мобильный UX, виджеты) | `DEFERRED` | Отложено до завершения Windows-версии; кроме того, в текущей среде нет Android SDK (`BLOCKED` для сборки APK здесь) |
