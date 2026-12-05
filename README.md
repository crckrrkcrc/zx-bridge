# ZXBridge

ZXBridge управляет Windows-версией UnrealSpeccy из командной строки. Qwen Code или другой клиент может запустить образ, послать клавиши, прочитать экран и проверить его по эталону. Каждая команда выводит один JSON-объект в stdout, журнал идёт в stderr.

## Быстрый старт

Из корня проекта в PowerShell проверьте версию готового моста для Windows x64.

~~~powershell
.\bin\zxbridge.exe version --json
~~~

Для управления окном установите UnrealSpeccy отдельно. Скопируйте `config/zxbridge.example.json` в `config/zxbridge.json` и укажите в профиле `spectrum` путь к своему `emul.exe` и его рабочий каталог. Профиль передаёт эмулятору `-i unreal.ini` и подставляет имя открываемого файла вместо `{file}`. Для проверки ввода в комплекте есть тестовая программа ZXBridge для Spectrum 48K.

~~~powershell
.\bin\zxbridge.exe launch --file tests/fixtures/keyboard.sna --wait-window --json
.\bin\zxbridge.exe doctor --json
.\bin\zxbridge.exe keys Enter --json
.\bin\zxbridge.exe screenshot --out out/screen.png --json
.\bin\zxbridge.exe kill --json
~~~

## Отдельный рабочий стол в Win+Tab

На Windows 11 24H2 (сборка 26100.2605 или новее) запустите эмулятор на столе с выбранным именем.

```powershell
.\bin\zxbridge.exe launch --desktop ZXBridge --file tests/fixtures/keyboard.sna --json
```

ZXBridge ждёт появления окна и переносит его на стол `ZXBridge`. При первом запуске мост создаёт стол, следующие запуски используют то же имя. В ответе `desktop` содержит имя стола, `window.hwnd` — дескриптор размещённого окна. Рабочий стол выбирается вручную через **Win+Tab**. Окно эмулятора может кратко появиться на исходном столе при запуске.

Для постоянной настройки добавьте `"desktop": "ZXBridge"` в объект `emulator` вашего профиля. Параметр `--desktop` переопределяет имя при запуске. `reset` и `load` используют стол записанного сеанса. Для ввода и обычных снимков сначала переключитесь на стол эмулятора. При попытке захвата GDI скрытого окна мост вернёт `DESKTOP_INACTIVE`. Завершить сеанс командой `kill` можно с любого стола. Сам стол остаётся в Win+Tab.

Для этой функции держите `VirtualDesktopAccessor.dll` рядом с `zxbridge.exe`. В комплекте версия для Windows 11 от 16 декабря 2024 года. [Исходники и выпуск VirtualDesktopAccessor](https://github.com/Ciantic/VirtualDesktopAccessor/releases/tag/2024-12-16-windows11) · [Лицензия MIT](vendor/VirtualDesktopAccessor/LICENSE.txt)

## Сборка и проверка

Для сборки нужны Free Pascal 3.2.2+ с поддержкой Win64, пакеты FCL и команда `fpc` в PATH.

~~~powershell
.\tools\build.bat
.\tools\test.bat
.\tools\check-cli.ps1
~~~

Для проверки на интерактивном рабочем столе выполните `.\tools\smoke.ps1 -EmulatorDir 'C:\Emulators\UnrealSpeccy'`. Укажите каталог с `emul.exe`, `unreal.ini` и файлами вашей установки. Тест проверяет ввод по смене цвета экрана, затем проверяет сброс, повторную загрузку и макрос. Отчёты сохраняются в `.tmp/desktop-*`.

Для замеров из §16 запустите `python tools/measure.py` на рабочем столе Windows с Python 3 и Tk. Скрипт создаёт тестовое окно 1920×1080 и запускает каждую команду пять раз. Время включает запуск CLI и для PNG также запись файла. Память измеряется по пиковому рабочему набору процесса моста. Для ввода скрипт отправляет 64 клавиши с нулевыми задержками.

## Команды

| Команда | Основные аргументы и результат |
|---|---|
| `version` | Версия программы, компилятора и платформы |
| `doctor` | Проверяет профиль, окно, захват, каталог вывода, DPI и доступность API ввода. Для успешного результата сначала запустите эмулятор |
| `list-windows` | `--all`, `--title часть`. Возвращает окна, HWND, PID и пути процессов |
| `launch` | `--file путь`, `--wait-window`, `--reuse`, `--exe`, `--workdir`, `--args`. Возвращает PID и записывает состояние запущенного экземпляра |
| `kill` | Завершает записанный процесс. `--dry-run` показывает цели, `--all-matching` выбирает процессы по пути к EXE |
| `reset`, `load` | По умолчанию `reset` перезапускает записанный экземпляр с прежним образом. В режиме `keys` отправляет заданные профилем клавиши в окно. `load --file путь` запускает новый образ. Обе команды поддерживают `--dry-run` |
| `focus`, `wait-window` | Выбор по `--hwnd`, `--pid`, `--title` или профилю. `focus` сообщает, удалось ли получить фокус |
| `keys`, `type` | `keys "ZX_CAPS+1" Enter`, `type "hello"`. Поддерживаются печатный ASCII, `--delay-ms`, `--hold-ms`, `--repeat`. Ввод идёт через SendInput в активное окно. Карту клавиш задаёт `input.keyMap` |
| `screenshot` | `--out`, `--format png\|bmp\|jpg`, `--region client\|window\|monitor\|custom`. Для custom укажите экранные координаты `--left --top --width --height`. Основной режим GDI захватывает отображаемые пиксели. Для окна или клиентской области доступен `--capture-mode printwindow` |
| `screen-text` | Источник — окно или `--image путь`. `--mode ascii` преобразует яркость в сетку символов. `--mode ocr` распознаёт надписи через Tesseract. Путь задаётся в `external.tesseract`, язык — `--lang`. Режим auto использует `ocr.enabled` |
| `compare` | `--current кадр.png --golden эталон.png [--diff-out разница.png]`. Возвращает `match` и долю отличающихся пикселей `diffRatio`. При разных размерах совпадение ложно |
| `wait-image`, `wait-text` | Ждут совпадения с `--golden` при допустимой доле отличий `--threshold` или текста по `--contains` / `--regex`. `--crop L,T,R,B` отбрасывает поля с четырёх сторон. `--poll-ms` задаёт интервал опроса |
| `macro` | `--file macro.json`. Массив `steps` содержит действия `focus`, `delay`, `press`, `down`, `up`, `type`, захват и ожидание. Удерживаемые макросом клавиши освобождаются и при ошибке |
| `run-script` | Обязательные поля сценария — непустая строка `name`, целое `timeoutMs` от 1 до 2147483647 и массив `steps`. Параметры шагов записываются в camelCase, например `{"cmd":"keys","keys":["Enter"],"holdMs":120}`. Опции `--report`, `--continue-on-error`, `--dry-run`. Несовпадение в шаге compare приводит к провалу теста |
| `serve` | Постоянный процесс с `--transport stdio` или `--transport http` |

Успешная команда возвращает `"ok":true`. При ошибке JSON содержит `error.code`, `error.message` и `error.hints`. Код возврата обозначает причину ошибки. 2 — аргументы, 3 — конфигурация, 4 — окно, 5 — запуск, 6 — захват, 7 — ввод, 8 — тайм-аут, 9 — внешняя программа, 10 — сценарий, 11 — права или защищённый путь. Для ожиданий задавайте `--timeout-ms`.

[Примеры вызовов, JSON-ответов и кодов ошибок для каждой команды](docs/commands.md)

## Настройка сброса и сценариев

В профиле обязательны `emulator.exe`, `emulator.windowTitle` и `output.dir`. Например, `"output":{"dir":"out"}` сохраняет результаты в каталоге проекта. При обновлении старого профиля добавьте `output.dir`, если он был пропущен.

Секция `reset` необязательна. По умолчанию действует `{"method":"restart_last_file"}`. Чтобы сбрасывать машину горячей клавишей UnrealSpeccy, добавьте в нужный профиль `"reset":{"method":"keys","keys":["Shift+F12"]}`. Для управления через меню укажите клавиши в порядке нажатия. Мост использует `input.keyMap`, `delayMs` и `holdMs` этого профиля. Проверить сочетание до отправки можно командой `reset --dry-run`. Имя `WIN` в сочетаниях обозначает левую клавишу Windows.

Минимальный сценарий запускает проверку версии с лимитом в пять секунд.

```json
{"name":"version check","timeoutMs":5000,"steps":[{"cmd":"version"}]}
```

Для ранее созданных сценариев добавьте отсутствующие `name` и `timeoutMs`. Формат файлов `macro` допускает один массив `steps` без этих полей.


## Распознавание надписей

Для OCR укажите абсолютный путь к `tesseract.exe` в `external.tesseract` выбранного профиля и установите модель нужного языка в `tessdata`. Команда работает и с ранее сохранённым изображением. Масштаб `--scale` и бинаризация `--binarize` (0–255) помогают читать пиксельные шрифты. Ответ содержит распознанную строку в `text`.

```powershell
.\bin\zxbridge.exe screen-text --mode ocr --image out/screen.png --lang eng --scale 4 --out out/screen.txt --json
```

## Сервер

```powershell
'{"jsonrpc":"2.0","id":1,"method":"version"}' | .\bin\zxbridge.exe serve --transport stdio
.\bin\zxbridge.exe serve --transport http --port 8765 --generate-token
```

Stdio принимает по одному JSON-RPC запросу на строку и завершает работу по EOF. Для HTTP по умолчанию токен сохраняется в `out/http.token`. Передавайте его в заголовке `Authorization: Bearer <token>`. Сервер слушает `127.0.0.1`. Чтение состояния доступно через `GET /v1/ping` и `GET /v1/state`. Команды принимают объект параметров через `POST /v1/<команда>`.

[Требования](zxbridge-requirements.md) · [Пример профилей](config/zxbridge.example.json)
