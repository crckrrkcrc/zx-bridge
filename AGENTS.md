# Проверка ZXBridge из Qwen Code

Рабочий каталог для команд — корень репозитория. Сборка Win64 и тесты CLI выполняются из PowerShell.

```powershell
.\tools\build.bat
.\tools\test.bat
.\tools\check-cli.ps1
```

Для проверки окна, снимков и ввода на интерактивном рабочем столе выполните `.\tools\smoke.ps1`. Чтобы проверить отдельное приложение, запустите `bin\zxbridge.exe launch --file <образ> --wait-window --json`, затем `doctor --json`. Для проверки результата используйте `screenshot`, `screen-text` и `compare`. Команда `kill --json` закрывает запущенный мостом экземпляр.

Обрабатывайте код завершения и поле `ok` в stdout. При ошибке сценария откройте отчёт по пути `artifacts.report` и проверьте `failedStep`. Справочник команд и описание профилей находятся в [README](README.md).
