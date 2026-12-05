program zxbridge;

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  SysUtils,
  winutils, cli,
  { Command units register themselves at startup. }
  cmd_system, cmd_window, cmd_process, desktop, imaging, keyboard, scenarios, diagnostics, bridge_server;

begin
  InitDpiAwareness;
  InitUtf8Console;
  { Config/JSON are UTF-8 end to end: with CP_UTF8 as the conversion
    codepage, untagged-String assignments keep raw bytes instead of
    transcoding to the system ANSI codepage (see config.pas). }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteFileSystemCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  ExitCode := RunCli;
end.
