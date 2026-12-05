program runtests;

{$mode objfpc}{$H+}

uses
  consoletestrunner, Windows,
  test_cli, test_jsonout, test_winutils, test_config, test_windowmgr,
  test_state, test_processmgr, test_keyboard, test_macro;

var
  App: TTestRunner;

begin
  { Same conversion-codepage setup as zxbridge.lpr: UTF-8 config/JSON
    strings must not be transcoded to the system ANSI codepage. }
  SetMultiByteConversionCodePage(CP_UTF8);
  App := TTestRunner.Create(nil);
  try
    App.Initialize;
    App.Title := 'zxbridge unit tests';
    App.Run;
  finally
    App.Free;
  end;
end.
