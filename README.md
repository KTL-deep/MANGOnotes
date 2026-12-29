<div align="center">
  <img src="assets/brand/mango-outline.svg" width="104" alt="MANGOnotes">
  <h1>MANGOnotes</h1>
  <p>Простые заметки для Windows и Android.<br>Работают офлайн. Данные остаются у вас.</p>

  [![Windows](https://img.shields.io/badge/Windows-x64-64748b?style=flat-square)](#скачать)
  [![Android](https://img.shields.io/badge/Android-9%2B-64748b?style=flat-square)](#скачать)
  [![Stable release](https://img.shields.io/badge/stable-1.12.7-f59e0b?style=flat-square)](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.7)

  **[Скачать](#скачать) · [Что умеет Mango](#возможности) · [English](#english)**
</div>

## Что нового в 1.12.7

- При записи голоса экран затемняется на 75%; остаются цветная дорожка и кнопка записи.
- Системные папки плавно раскрываются и сворачиваются, а нажатие на разделитель сопровождается лёгкой анимацией. Один плюс открывает выбор: обычная папка или смарт-папка.
- Ctrl+Z и Ctrl+Alt+Z используют ту же историю, что кнопки отмены и повтора; Ctrl+Y и Ctrl+Shift+Z также работают. Escape выходит из режима фокуса после закрытия локальных окон и выделений.
- Группировка открывается одним нажатием с одинаковой иконкой на Windows и Android; все меню с тремя точками горизонтальны. В главном меню Windows оставлены только недублирующие команды.

- Панель форматирования быстрой заметки Windows стала компактнее; в узком окне инструменты доступны прокруткой.

- Проверка обновлений включена по умолчанию, а автоматическая загрузка — отдельная добровольная настройка. Android ARM64 показывает системное подтверждение установки; поддерживаемые Windows Portable и Setup для текущего пользователя применяют проверенное обновление только после обычного выхода. Setup для всех пользователей обновляется вручную. Подробнее: [безопасное обновление](docs/UPDATE_SECURITY.md).

### Уже в Mango

- Новый способ создания голосовой заметки: удерживайте кнопку записи, отпустите для сохранения, проведите вверх для фиксации записи или влево для отмены. Точки реагируют на голос; при наличии модели TinyASR запись автоматически расшифровывается локально, само аудио сохраняется. Новый Android-виджет голосовой заметки.
- Шесть спокойных природных акцентов, все семь вариантов (включая свой HEX) помещаются в один ряд на Android. Действия при смахивании используют оттенки темы; удаление выделено красным.
- Нажатие на разделитель под тегами сворачивает нижние системные папки; состояние сохраняется, пользовательские папки и теги остаются видимыми.
- Исправлена иконка Mango у закреплённых ярлыков панели задач Windows.

- Длинные заголовки корректно переносятся на Windows и Android без наложения строк; уменьшен межстрочный шаг.
- Цитаты используют акцентный цвет темы, включая пользовательский HEX.
- Новый лаконичный контурный логотип в приложении и на системных иконках Android и Windows. В интерфейсе цвет контура адаптируется к выбранной теме.
- Скриншоты и запись экрана доступны в обычных заметках. Защищённые заметки не захватываются даже после временной разблокировки PIN: захват доступен только после полного снятия защиты. Защита при авторизации и в фоне сохраняется; шифрование заметок не менялось.
- Улучшена вставка Markdown из ChatGPT и других источников: сохраняется доступное форматирование HTML или распознаются явные маркеры Markdown. Обычный текст без маркеров не преобразуется произвольно.
- Кнопка чекбокса превращает текущую строку в задачу; для быстрого ввода используется стандартный Markdown: `- [ ] ` и `- [x] `. Два дефиса больше не создают задачу. Форматирование и соседние строки сохраняются.
- Редактор распознаёт привычные сокращения Markdown при наборе: списки, чек-листы, три уровня заголовков, цитаты, жирный, курсив, зачёркивание, цветовое выделение и код. После завершения сокращения остаётся только визуальное форматирование. Обычные кнопки оформления тоже работают без служебных символов.
- При выполнении задачи зачёркивается текст её вложенных пунктов, в том числе нумерованных списков. Сами вложенные галочки сохраняют собственный статус.
- В Android теперь одна версия Mango: с Nextcloud и офлайн-расшифровкой речи, как на Windows.
- Синхронизация через Google Диск приостановлена; локальные заметки и облачные файлы не удаляются. [Подробнее о переходе](archive/google-drive/README.md).

## Возможности

- **Быстрые заметки.** Папки, умные папки, цветные теги, поиск, закрепление и обратные ссылки.
- **Удобный редактор.** Форматирование текста, списки и задачи, таблицы, рисунки, картинки, файлы и ссылки.
- **Голосовые заметки.** Записывайте и воспроизводите аудио прямо внутри заметки; на Windows и Android запись можно расшифровать офлайн.
- **Быстрый доступ.** Виджеты на Android, плавающее окно Quick Note и многооконность в Windows.
- **Настройка под себя.** Светлая и тёмная темы, свой акцентный цвет, компактный интерфейс.
- **Ваши данные.** Локальное хранение, защищённые заметки, резервные копии, экспорт в PDF, HTML, Markdown и TXT. Облако необязательно.

<p align="center"><img src="docs/screenshots/windows-dark.png" width="720" alt="Реальный интерфейс редактора MANGOnotes в тёмной теме"></p>
<p align="center"><sub>Интерфейс Windows — демонстрационная заметка из тестовой сборки.</sub></p>

## Скачать

Актуальная версия — **[1.12.7](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.12.7)**.

| Платформа | Скачать |
|---|---|
| Windows x64 | [Установщик EXE](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Windows-x64-portable.zip) |
| Android 9+ (ARM64) · Mango | [APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Android-arm64-v8a.apk) |

## Обновление Android и Windows

Mango 1.12.7 устанавливается поверх совместимых официальных сборок 1.11.0, 1.12.0, 1.12.1, 1.12.2, 1.12.3, 1.12.4, 1.12.5 и 1.12.6. Перед обновлением сделайте резервную копию; не удаляйте приложение. Версию 1.12.7 необходимо установить вручную один раз: она добавляет доверенный ключ издателя и версионную структуру Windows Setup. Следующие подписанные обновления можно получать автоматически после отдельного включения этой функции. Начиная с 1.12.2 в релизе остаётся **один APK** — MANGOnotes-Android-arm64-v8a.apk. Если раньше был Mango Voice, установите этот файл поверх существующего приложения и смените фильтр автообновления. Пакет приложения и подпись сохраняются.

Вход через Google и обмен с Google Диском недоступны на обеих платформах. Если у вас уже настроен Nextcloud / WebDAV, он сохраняется. Если ранее был выбран Google Диск, приложение приостанавливает обмен; выберите локальную работу или Nextcloud явно. Данные не переносятся между облаками автоматически.

Для первой расшифровки потребуется скачать около **35 МБ** модели. Далее интернет не нужен. Выберите русский, английский или украинский язык, проверьте текст и вставьте его в заметку.

Обновление на Android через [Obtainium](https://obtainium.imranr.dev/): укажите единственный точный фильтр APK `^MANGOnotes-Android-arm64-v8a\.apk$`. Если раньше использовали фильтр Mango Voice, замените его этим.

## Конфиденциальность

Mango не требует облачного аккаунта для локальной работы. Запись и распознавание выполняются на устройстве. Синхронизация подключается только по вашему выбору. Текущие защищённые заметки не синхронизируются; ранее отправленные копии могут остаться в истории облака. Отключение обмена не удаляет облачные файлы. Проверка обновлений по умолчанию отправляет анонимный HTTPS-запрос к официальному GitHub Release API; GitHub получает обычные сетевые метаданные. Заметки, учётные данные и телеметрия не отправляются. Проверку можно отключить в настройках. Автоматическая загрузка отдельно выключена по умолчанию; она обращается только к официальным GitHub-файлам обновления. [Политика конфиденциальности](https://ktl-deep.github.io/MANGOnotes/privacy.html).

## Сборка из исходников

Разработчикам: [сборка, подпись и устройство проекта](docs/BUILD.md) · [подробный справочник возможностей](docs/PRODUCT_REFERENCE.md) · [архитектура](ARCHITECTURE.md) · [Nextcloud](WEBDAV_V2.md) · [архив Google Drive](archive/google-drive/README.md) · [TinyASR и лицензии](docs/tinyasr.md) · [тестирование](TEST_PLAN.md) · [изменения версий](CHANGELOG.md).

Исходное приложение: [MIT](LICENSE). Совмещённые сборки с TinyASR: [GPLv3 или более поздняя версия](native/tinyasr/LICENSE), с сохранением исходных уведомлений MIT и лицензий сторонних компонентов. [Соответствующий исходный код релиза](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-corresponding-source.zip) · [Контрольные суммы](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/SHA256SUMS.txt).

## English

**MANGOnotes** is a compact, offline-first note-taking app for Windows and Android: rich-text editing, folders and tags, backlinks, search, checklists, tables, attachments, voice recordings, local backups and optional cloud sync.

Download **v1.12.7**: [Windows installer](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Windows-x64-Setup.exe) · [portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Windows-x64-portable.zip) · [Mango APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.12.7/MANGOnotes-Android-arm64-v8a.apk).

Hold to record, release to save, swipe up to lock, or swipe left to cancel. A compact live signal and Android voice widget simplify capture; audio remains available even if local transcription cannot run. The recording scrim is 75%. Windows and Android check for newer stable releases at startup no more than once per day; automatic checking can be disabled or run manually in settings. Automatic download is separately opt-in. Supported Windows Portable and current-user Setup install verified updates only on normal exit; all-users Setup remains manual. Android ARM64 requires the system installation confirmation. The anonymous GitHub API request exposes normal network metadata to GitHub, not notes, credentials or telemetry. System folders animate smoothly, one plus creates either folder type, grouping opens directly on both platforms, and editor Undo/Redo uses a shared history (Ctrl+Z / Ctrl+Alt+Z).

One Android edition: **Mango**, with Nextcloud/WebDAV and local TinyASR transcription, like Windows. Starting with v1.12.2, only the canonical MANGOnotes-Android-arm64-v8a.apk is offered. Former Mango Voice users should switch their updater filter to this filename; the package identity and signing certificate are unchanged. Google Drive is paused on both platforms without deleting local or remote data; formerly active Drive profiles require an explicit choice of local mode or Nextcloud. Back up before updating over the installed version.

Visual Markdown typing now converts supported list, checkbox, heading, quote and inline-style shortcuts into native formatting, without keeping completed markup visible. Completing a task also strikes text in its indented descendants without changing their own checkbox states. A one-time model download of around 35 MB is needed before local speech recognition.

[Source build instructions](docs/BUILD.md) · [Licensing and TinyASR](docs/tinyasr.md) · [Privacy policy](https://ktl-deep.github.io/MANGOnotes/privacy.html)
