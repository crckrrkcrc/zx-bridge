# Примеры команд ZXBridge

Выполняйте команды из корня проекта, добавляя перед каждым вызовом `.\bin\zxbridge.exe`. В таблицах показаны примеры значимых полей JSON. Абсолютные пути, PID, номера окон и время зависят от запуска. Последняя колонка содержит примеры пар «код завершения / error.code». Для команд с профилем также возможна ошибка `3 / CONFIG_ERROR`. Полный перечень основных аргументов приведён в [README](../README.md#команды).

## Диагностика, окно и процесс

| Пример вызова | Поля успешного ответа | Пример ошибки |
|---|---|---|
| `version --json` | `{"ok":true,"name":"zxbridge","version":"0.1.0","platform":"win64"}` | `2 / INVALID_ARGUMENTS` при недопустимом глобальном `--timeout-ms` |
| `doctor --json` | `{"ok":true,"checks":{"input":"ok","capture":"ok","dpi":"ok"}}` | `4 / WINDOW_NOT_FOUND` при закрытом окне. Результаты остальных проверок остаются в `checks` |
| `list-windows --title UnrealSpeccy --json` | `{"ok":true,"windows":[{"hwnd":9204,"title":"UnrealSpeccy","pid":2100}]}` | `2 / INVALID_ARGUMENTS` при неизвестной опции. Пустая выборка возвращает `windows: []` с кодом 0 |
| `launch --file tests/fixtures/keyboard.sna --wait-window` | `{"ok":true,"pid":2100,"window":{"hwnd":9204,"title":"UnrealSpeccy"}}` | `5 / LAUNCH_FAILED` для отсутствующего образа, `8 / WAIT_TIMEOUT` при ожидании окна |
| `launch --desktop ZXBridge --file tests/fixtures/keyboard.sna` | `{"ok":true,"pid":2100,"desktop":"ZXBridge","window":{"hwnd":9204,"title":"UnrealSpeccy"}}` | `5 / VIRTUAL_DESKTOP_FAILED` при недоступности API виртуальных столов |
| `focus --pid 2100 --wait-ms 500` | `{"ok":true,"pid":2100,"focused":true}` | `8 / WAIT_TIMEOUT` по истечении ожидания. При отказе Windows передать фокус проверьте `focused` и `warning` |
| `wait-window --title UnrealSpeccy --timeout-ms 5000` | `{"ok":true,"hwnd":9204,"title":"UnrealSpeccy"}` | `8 / WAIT_TIMEOUT` |
| `reset --json` | `{"ok":true,"method":"restart_last_file","pid":2200}` или `{"ok":true,"method":"keys","sent":["Shift+F12"]}` | `1 / STATE_INVALID` для перезапуска без записанного сеанса, `7 / INPUT_FAILED` при отказе ввода в режиме клавиш |
| `load --profile spectrum --file tests/fixtures/keyboard.sna` | `{"ok":true,"pid":2200,"method":"restart_last_file"}` | `2 / INVALID_ARGUMENTS` при пропущенном файле, `5 / LAUNCH_FAILED` при отсутствии файла на диске |
| `kill --dry-run` | `{"ok":true,"dryRun":true,"wouldKill":[{"pid":2200,"exe":"C:\\Emulators\\UnrealSpeccy\\emul.exe"}]}` | `1 / STATE_INVALID` при отсутствии состояния для обычного `kill` |

## Ввод и экран

| Пример вызова | Поля успешного ответа | Пример ошибки |
|---|---|---|
| `keys "ZX_CAPS+1" Enter --hold-ms 100` | `{"ok":true,"sent":["ZX_CAPS+1","Enter"],"delayMs":80}` | `2 / INVALID_ARGUMENTS` для неизвестной клавиши, `7 / INPUT_FAILED` при потере фокуса |
| `type "Run" --delay-ms 100` | `{"ok":true,"sent":["Shift+R","u","n"],"delayMs":100}` | `2 / INVALID_ARGUMENTS` для текста вне печатного ASCII |
| `macro --file tests/fixtures/enter-macro.json` | `{"ok":true,"status":"pass","steps":[{"step":1,"cmd":"focus","ok":true}]}` | `10 / INVALID_ARGUMENTS` для неверного действия внутри шага. Поле `failedStep` указывает его номер |
| `screenshot --region client --out out/screen.png` | `{"ok":true,"path":"D:\\projects\\zxbridge\\out\\screen.png","width":640,"height":480,"format":"png"}` | `4 / WINDOW_NOT_FOUND`, `6 / CAPTURE_BLACK_FRAME` |
| `screen-text --image tests/golden/before-enter.png --width 2 --height 1 --out out/grid.txt` | `{"ok":true,"mode":"ascii","width":2,"height":1,"text":"++\n"}` | `6 / CAPTURE_FAILED` для нечитаемого изображения, `9 / OCR_TOOL_MISSING` при запросе OCR без Tesseract |
| `compare --current tests/golden/before-enter.png --golden tests/golden/after-enter.png` | `{"ok":true,"match":false,"sameSize":true,"diffRatio":1}` | `2 / INVALID_ARGUMENTS` при пропущенном `--golden`. Различие изображений отражается полем `match` |
| `wait-image --golden tests/golden/before-enter.png --crop 312,232,312,232 --timeout-ms 5000` | `{"ok":true,"match":true,"diffRatio":0,"elapsedMs":281}` | `8 / WAIT_TIMEOUT` |
| `wait-text --mode ocr --contains mounted --timeout-ms 5000` | `{"ok":true,"found":true,"mode":"ocr","elapsedMs":156}` | `8 / WAIT_TIMEOUT` для отсутствующего текста, `9 / OCR_TOOL_MISSING` для отсутствующего Tesseract |

## Сценарии и сервер

| Пример вызова | Поля успешного ответа | Пример ошибки |
|---|---|---|
| `run-script tests/keyboard.json --report out/report.json` | `{"ok":true,"status":"pass","artifacts":{"report":"D:\\projects\\zxbridge\\out\\report.json"}}` | `2 / INVALID_ARGUMENTS` при неверном заголовке, `10 / IMAGE_MISMATCH` при провале шага сравнения |
| `serve --transport stdio` | На строку `{"jsonrpc":"2.0","id":1,"method":"version"}` приходит `{"jsonrpc":"2.0","id":1,"result":{"ok":true,"name":"zxbridge","version":"0.1.0","compiler":"FPC 3.2.2","platform":"win64"}}` | `2 / INVALID_ARGUMENTS` при неверном транспорте. Ошибка отдельного запроса возвращается в протоколе, например `-32601` для неизвестного метода |
| `serve --transport http --port 8765 --generate-token` | Запрос `GET /v1/ping` с Bearer-токеном возвращает `{"ok":true}` | HTTP `401` при отсутствии или несовпадении токена |
