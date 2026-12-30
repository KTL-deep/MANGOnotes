<div align="center">
  <img src="assets/brand/mango-outline.svg" width="104" alt="MANGOnotes">
  <h1>MANGOnotes</h1>
  <p>Простые заметки для Windows и Android.<br>Работают офлайн. Данные остаются у вас.</p>

  [![Windows](https://img.shields.io/badge/Windows-x64-64748b?style=flat-square)](#скачать)
  [![Android](https://img.shields.io/badge/Android-9%2B-64748b?style=flat-square)](#скачать)
  [![Stable release](https://img.shields.io/badge/stable-1.13.0-f59e0b?style=flat-square)](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.13.0)

  **[Скачать](#скачать) · [Что умеет Mango](#возможности) · [English](#english)**
</div>

## Что нового в 1.13.0

- Редактор распознаёт привычные сокращения Markdown и внутренние ссылки `[[Заметка]]` и `[[Заметка|подпись]]`: после завершения видны только текст и оформление. Добавлен Inter, улучшено выделение нескольких пунктов списка на Android.
- Таблицы без внешних полос: автоматически распределяют ширину, растут по содержимому ячеек; столбцы можно перетаскивать за вертикальную линию. Компактные действия доступны для активной таблицы, ячейки поддерживают вертикальное выравнивание.
- При увеличении картинки все углы остаются внутри скруглённого контура. HTML-экспорт сохраняет вложенность списков и интерактивные чекбоксы; PDF лучше передаёт структуру заметки и оформление.
- Повторное нажатие Ctrl+Alt+Q на Windows закрывает окно Quick Note после сохранения, а свёрнутое окно возвращает на экран.
- Через 5 секунд после запуска Mango проверяет наличие новой стабильной версии. Уведомление с версией и изменениями появляется по центру; скачивание только по нажатию «Обновить», никаких фоновых установок. Отдельный раздел настроек обновлений убран.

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
<p align="center"><sub>Интерфейс Windows — демонстрационная заметка из предыдущей стабильной сборки.</sub></p>

## Скачать

Актуальная версия — **[1.13.0](https://github.com/KTL-deep/MANGOnotes/releases/tag/v1.13.0)**.

| Платформа | Скачать |
|---|---|
| Windows x64 | [Установщик EXE](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Windows-x64-portable.zip) |
| Android 9+ (ARM64) · Mango | [APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Android-arm64-v8a.apk) |

## Обновление Android и Windows

Перед обновлением сделайте резервную копию и не удаляйте установленное приложение. Mango 1.13.0 можно установить поверх совместимой официальной версии; при отсутствии уведомления скачайте установщик, архив или APK по ссылкам выше. Начиная с 1.12.2 в релизе остаётся **один APK** — MANGOnotes-Android-arm64-v8a.apk. Пакет приложения и подпись сохраняются.

В Mango 1.13.0 проверка новой стабильной версии выполняется один раз при каждом запуске, примерно через 5 секунд. Если найдено обновление, появляется окно «Доступно обновление» с номером версии и изменениями. «Позже» откладывает предложение до следующего запуска; только «Обновить» разрешает загрузку конкретной версии с проверкой подписи. Никаких фоновых скачиваний и постоянного разрешения на установку нет.

- **Windows Portable и Setup для текущего пользователя:** проверенная версия устанавливается после обычного выхода и успешного сохранения заметок; неподдерживаемые установки и Setup для всех пользователей обновляются вручную.
- **Android:** после скачивания и проверки нажмите «Установить» и подтвердите действие в системном окне Android. Разрешение на установку из источника, если требуется, включается только пользователем.

[Подробнее о проверке и восстановлении](docs/UPDATE_SECURITY.md).

<p align="center"><img src="docs/screenshots/update-android-dark.png" width="220" alt="Уведомление о новой версии Mango в тёмной теме"></p>
<p align="center"><sub>Пример нового уведомления на тестовых данных.</sub></p>

Вход через Google и обмен с Google Диском недоступны на обеих платформах. Если у вас уже настроен Nextcloud / WebDAV, он сохраняется. Если ранее был выбран Google Диск, приложение приостанавливает обмен; выберите локальную работу или Nextcloud явно. Данные не переносятся между облаками автоматически.

Для первой расшифровки потребуется скачать около **35 МБ** модели. Далее интернет не нужен. Выберите русский, английский или украинский язык, проверьте текст и вставьте его в заметку.

Обновление на Android через [Obtainium](https://obtainium.imranr.dev/): укажите единственный точный фильтр APK `^MANGOnotes-Android-arm64-v8a\.apk$`. Если раньше использовали фильтр Mango Voice, замените его этим.

## Конфиденциальность

Mango не требует облачного аккаунта для локальной работы. Запись и распознавание выполняются на устройстве. Синхронизация подключается только по вашему выбору. Текущие защищённые заметки не синхронизируются; ранее отправленные копии могут остаться в истории облака. Отключение обмена не удаляет облачные файлы. Один раз через 5 секунд после запуска отправляется анонимный HTTPS-запрос к официальному GitHub Release API. GitHub получает обычные сетевые метаданные, но не заметки, учётные данные и телеметрию. Пакеты обновления скачиваются только после нажатия «Обновить» и только с официальных GitHub-адресов. [Политика конфиденциальности](https://ktl-deep.github.io/MANGOnotes/privacy.html).

## Сборка из исходников

Разработчикам: [сборка, подпись и устройство проекта](docs/BUILD.md) · [подробный справочник возможностей](docs/PRODUCT_REFERENCE.md) · [архитектура](ARCHITECTURE.md) · [Nextcloud](WEBDAV_V2.md) · [архив Google Drive](archive/google-drive/README.md) · [TinyASR и лицензии](docs/tinyasr.md) · [тестирование](TEST_PLAN.md) · [изменения версий](CHANGELOG.md).

Исходное приложение: [MIT](LICENSE). Совмещённые сборки с TinyASR: [GPLv3 или более поздняя версия](native/tinyasr/LICENSE), с сохранением исходных уведомлений MIT и лицензий сторонних компонентов. [Соответствующий исходный код релиза](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-corresponding-source.zip) · [Контрольные суммы](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/SHA256SUMS.txt).

## English

**MANGOnotes** is a compact, offline-first note-taking app for Windows and Android: rich-text editing, folders and tags, backlinks, search, checklists, tables, attachments, voice recordings, local backups and optional cloud sync.

Download **v1.13.0**: [Windows installer](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Windows-x64-Setup.exe) · [portable ZIP](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Windows-x64-portable.zip) · [Mango APK](https://github.com/KTL-deep/MANGOnotes/releases/download/v1.13.0/MANGOnotes-Android-arm64-v8a.apk).

Hold to record, release to save, swipe up to lock, or swipe left to cancel. A compact live signal and Android voice widget simplify capture; audio remains available even if local transcription cannot run. The recording scrim is 75%. Windows and Android check once per cold launch, about five seconds after startup. If a newer stable release is available, a centered notice explains what's new. No packages are downloaded until you tap Update, which authorizes only that release; Later dismisses the notice for this session. Supported Windows Portable and current-user Setup install verified updates only on normal exit; all-users Setup and unsupported installations remain manual. Android ARM64 requires tapping Install and confirming in the system installer. The anonymous GitHub API request exposes normal network metadata to GitHub, not notes, credentials or telemetry. System folders animate smoothly, one plus creates either folder type, grouping opens directly on both platforms, and editor Undo/Redo uses a shared history (Ctrl+Z / Ctrl+Alt+Z).

One Android edition: **Mango**, with Nextcloud/WebDAV and local TinyASR transcription, like Windows. Starting with v1.12.2, only the canonical MANGOnotes-Android-arm64-v8a.apk is offered. Former Mango Voice users should switch their updater filter to this filename; the package identity and signing certificate are unchanged. Google Drive is paused on both platforms without deleting local or remote data; formerly active Drive profiles require an explicit choice of local mode or Nextcloud. Back up before updating over the installed version.

Visual Markdown typing now converts supported list, checkbox, heading, quote and inline-style shortcuts into native formatting, without keeping completed markup visible. Completing a task also strikes text in its indented descendants without changing their own checkbox states. A one-time model download of around 35 MB is needed before local speech recognition.

[Source build instructions](docs/BUILD.md) · [Licensing and TinyASR](docs/tinyasr.md) · [Privacy policy](https://ktl-deep.github.io/MANGOnotes/privacy.html)
