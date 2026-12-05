program runtests;

{$mode objfpc}{$H+}

uses
  consoletestrunner, Windows,
  test_cli, test_jsonout, test_winutils, test_config, test_windowmgr,
  test_state, test_processmgr, test_keyboard, test_macro;

var
  App: TTestRunner;

begin
  { Match zxbridge.lpr for both JSON strings and filesystem paths. }
  SetMultiByteConversionCodePage(CP_UTF8);
  SetMultiByteFileSystemCodePage(CP_UTF8);
  SetMultiByteRTLFileSystemCodePage(CP_UTF8);
  App := TTestRunner.Create(nil);
  try
    App.Initialize;
    App.Title := 'zxbridge unit tests';
    App.Run;
  finally
    App.Free;
  end;
end.
