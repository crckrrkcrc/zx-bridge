unit test_config;

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TConfigTests = class(TTestCase)
  private
    { Writes FileName config with JsonFragment substituted and checks that
      loading raises EZxError with code CONFIG_ERROR. }
    procedure ExpectConfigError(const FileName, JsonFragment: String);
  published
    procedure ValidConfig_allFieldsLoaded;
    procedure MissingRequiredField_configErrorExit3;
    procedure MissingExe_configError;
    procedure MissingOutputDir_configError;
    procedure ResetSettings;
    procedure MissingDefaultProfile_error;
    procedure ProfileNotFound_error;
    procedure ProfileOverride_beatsDefaultProfile;
    procedure DefaultsForOptionalSections;
    procedure RelativeInputPaths_resolveFromConfigDir;
    procedure OutputPaths_resolveFromCwd;
    procedure BrokenJson_configErrorExit3;
    procedure MissingFile_configErrorExit3;
    procedure InputMethod_sendinput_accepted;
    procedure InputMethod_sendinputScancode_accepted;
    procedure InputMethod_knownUnimplemented_accepted;
    procedure InputMethod_unknown_configError;
    procedure Crop_mustBeFourNumbers;
    procedure KeyMap_mergesWithDefaults;
    procedure WhitespaceExe_configError;
    procedure WhitespaceOutputDir_configError;
    procedure WhitespaceStateFile_fallbackToDefault;
    procedure WhitespaceReportFile_fallbackToDefault;
    procedure NegativeDelayMs_configError;
    procedure NegativeHoldMs_configError;
    procedure Utf8WithoutBom_cyrillicPathLoaded;
  end;

implementation

uses
  SysUtils, Classes, commands, config;

const
  TMP_DIR = '.tmp\test-config';

{ Writes a config file into .tmp\test-config and returns its full path. }
function WriteConfig(const FileName, Json: String): String;
begin
  ForceDirectories(TMP_DIR);
  Result := TMP_DIR + '\' + FileName;
  with TStringList.Create do
    try
      Text := Json;
      SaveToFile(Result);
    finally
      Free;
    end;
end;

function FullProfileJson(const EmuExe, EmuTitle, OutDir: String): String;
begin
  Result :=
    '{' +
    '  "defaultProfile": "p1",' +
    '  "profiles": {' +
    '    "p1": {' +
    '      "emulator": {"exe": "' + EmuExe + '", "windowTitle": "' + EmuTitle + '"},' +
    '      "output": {"dir": "' + OutDir + '"}' +
    '    }' +
    '  }' +
    '}';
end;

procedure TConfigTests.ValidConfig_allFieldsLoaded;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('valid.json',
    '{' +
    '  "defaultProfile": "unreal-nedoos",' +
    '  "profiles": {' +
    '    "unreal-nedoos": {' +
    '      "emulator": {' +
    '        "exe": "..\\us.r2606\\emul.exe",' +
    '        "workingDir": "sub\\dir",' +
    '        "arguments": ["{file}", "-fast"],' +
    '        "windowTitle": "UnrealSpeccy"' +
    '      },' +
    '      "capture": {"mode": "printwindow", "region": "window", "format": "jpg",' +
    '        "crop": [8, 8, 8, 8]},' +
    '      "input": {"method": "sendinput", "delayMs": 50, "holdMs": 20,' +
    '        "keyMap": {"ZX_CAPS": "F1"}},' +
    '      "output": {"dir": "out", "stateFile": "out\\s.json", "reportFile": "out\\r.json"},' +
    '      "external": {"tesseract": "", "ffmpeg": ""},' +
    '      "ocr": {"enabled": false},' +
    '      "unknownFutureKey": {"anything": 42}' +
    '    }' +
    '  }' +
    '}');
  C := LoadBridgeConfig(Path, '');
  try
    CheckTrue(Length(C.EmulatorExe) > 0, 'exe loaded');
    CheckTrue(Pos('us.r2606\emul.exe', C.EmulatorExe) > 0,
      'exe resolved from config dir: ' + C.EmulatorExe);
    CheckTrue(Length(C.EmulatorWorkingDir) > 0, 'workingDir set');
    CheckTrue(Pos('sub\dir', C.EmulatorWorkingDir) > 0, 'workingDir resolved');
    CheckEquals('UnrealSpeccy', C.EmulatorWindowTitle);
    CheckEquals(2, C.EmulatorArguments.Count, 'arguments count');
    CheckEquals('{file}', C.EmulatorArguments[0]);
    CheckEquals('-fast', C.EmulatorArguments[1]);
    CheckEquals('printwindow', C.CaptureMode);
    CheckEquals('window', C.CaptureRegion);
    CheckEquals('jpg', C.CaptureFormat);
    CheckEquals(8, C.CaptureCrop[0], 'crop left');
    CheckEquals(8, C.CaptureCrop[3], 'crop bottom');
    CheckEquals('sendinput', C.InputMethod);
    CheckEquals(50, C.InputDelayMs);
    CheckEquals(20, C.InputHoldMs);
    CheckEquals('F1', C.KeyMap.Values['ZX_CAPS'], 'keyMap override applied');
    CheckTrue(Pos('s.json', C.StateFile) > 0, 'stateFile parsed');
    CheckTrue(Pos('r.json', C.ReportFile) > 0, 'reportFile parsed');
    CheckFalse(C.OcrEnabled, 'ocr disabled');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.MissingRequiredField_configErrorExit3;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('notitle.json', FullProfileJson('x.exe', '', 'out'));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for missing windowTitle');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.MissingExe_configError;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('noexe.json', FullProfileJson('', 'T', 'out'));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for missing exe');
  except
    on E: EZxError do
      CheckEquals('CONFIG_ERROR', E.Code);
  end;
end;

procedure TConfigTests.MissingOutputDir_configError;
var Path: String;
begin
  Path := WriteConfig('missing-dir.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'), '"dir": "out"', '', []));
  try
    LoadBridgeConfig(Path, '').Free;
    Fail('Missing output.dir accepted');
  except on E: EZxError do CheckEquals(ZX_EXIT_CONFIG, E.ExitCode); end;
end;

procedure TConfigTests.ResetSettings;
var Path: String; C: TBridgeConfig;
begin
  ExpectConfigError('unknown-reset.json', '"reset":{"method":"unknown"}');
  ExpectConfigError('empty-reset.json', '"reset":{"method":"keys","keys":[]}');
  Path := WriteConfig('reset-keys.json', StringReplace(FullProfileJson('x.exe','T','out'),
    '"output"', '"reset":{"method":"keys","keys":["F1","Enter"]},"output"', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('keys', C.ResetMethod);
    CheckEquals(2, C.ResetKeys.Count);
    CheckEquals('Enter', C.ResetKeys[1]);
  finally C.Free; end;
end;

procedure TConfigTests.MissingDefaultProfile_error;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('nodef.json',
    '{"profiles": {"p1": {"emulator": {"exe": "x.exe", "windowTitle": "T"},' +
    ' "output": {"dir": "out"}}}}');
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError PROFILE_NOT_FOUND');
  except
    on E: EZxError do
    begin
      CheckEquals('PROFILE_NOT_FOUND', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.ProfileNotFound_error;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('prof.json', FullProfileJson('x.exe', 'T', 'out'));
  try
    C := LoadBridgeConfig(Path, 'bogus');
    C.Free;
    Fail('expected EZxError PROFILE_NOT_FOUND');
  except
    on E: EZxError do
    begin
      CheckEquals('PROFILE_NOT_FOUND', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.ProfileOverride_beatsDefaultProfile;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('twoprof.json',
    '{' +
    '  "defaultProfile": "p1",' +
    '  "profiles": {' +
    '    "p1": {"emulator": {"exe": "a.exe", "windowTitle": "First"},' +
    '      "output": {"dir": "out"}},' +
    '    "p2": {"emulator": {"exe": "b.exe", "windowTitle": "Second"},' +
    '      "output": {"dir": "out"}}' +
    '  }' +
    '}');
  C := LoadBridgeConfig(Path, 'p2');
  try
    CheckEquals('Second', C.EmulatorWindowTitle, '--profile wins over defaultProfile');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.DefaultsForOptionalSections;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('minimal.json', FullProfileJson('x.exe', 'T', 'out'));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('gdi', C.CaptureMode, 'capture.mode default');
    CheckEquals('client', C.CaptureRegion, 'capture.region default');
    CheckEquals('png', C.CaptureFormat, 'capture.format default');
    CheckEquals(0, C.CaptureCrop[0], 'crop default left');
    CheckEquals(0, C.CaptureCrop[3], 'crop default bottom');
    CheckEquals('sendinput_scancode', C.InputMethod, 'input.method default (AD-11)');
    CheckEquals(80, C.InputDelayMs, 'input.delayMs default (spec 10.3)');
    CheckEquals(30, C.InputHoldMs, 'input.holdMs default (spec 10.3)');
    CheckTrue(Pos('state.json', C.StateFile) > 0, 'stateFile derived from output.dir');
    CheckTrue(Pos('report.json', C.ReportFile) > 0, 'reportFile derived from output.dir');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.RelativeInputPaths_resolveFromConfigDir;
var
  Path: String;
  C: TBridgeConfig;
begin
  { Config lives in .tmp\test-config; a relative exe must resolve against
    that directory, not against CWD (AD-7). }
  Path := WriteConfig('rel.json', FullProfileJson('tools\\emul.exe', 'T', 'out'));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals(ExpandFileName(TMP_DIR + '\tools\emul.exe'),
      C.EmulatorExe, 'exe resolved from config dir');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.OutputPaths_resolveFromCwd;
var
  Path: String;
  C: TBridgeConfig;
begin
  { config sits in .tmp\test-config but output.dir must stay CWD-relative
    (AD-7); test.bat runs from the repo root. }
  Path := WriteConfig('outdir.json', FullProfileJson('x.exe', 'T', 'out'));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals(ExpandFileName('out'), C.OutputDir, 'output.dir from CWD');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.BrokenJson_configErrorExit3;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('broken.json', '{"defaultProfile": ');
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for broken JSON');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.MissingFile_configErrorExit3;
var
  C: TBridgeConfig;
begin
  try
    C := LoadBridgeConfig('.tmp\test-config\does-not-exist-42.json', '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for missing file');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.InputMethod_sendinput_accepted;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('m1.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"input": {"method": "sendinput"}, "output"', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('sendinput', C.InputMethod, 'sendinput is accepted (AD-11)');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.InputMethod_sendinputScancode_accepted;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('m2.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"input": {"method": "sendinput_scancode"}, "output"', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('sendinput_scancode', C.InputMethod);
  finally
    C.Free;
  end;
end;

procedure TConfigTests.InputMethod_knownUnimplemented_accepted;
var
  Path: String;
  C: TBridgeConfig;
begin
  { postmessage is known but not implemented: the config parses, commands
    fail later with NOT_IMPLEMENTED (AD-11). }
  Path := WriteConfig('m3.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"input": {"method": "postmessage"}, "output"', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('postmessage', C.InputMethod, 'known method parses');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.InputMethod_unknown_configError;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('m4.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"input": {"method": "telepathy"}, "output"', []));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for unknown input.method');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.Crop_mustBeFourNumbers;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('crop.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"capture": {"crop": [1, 2]}, "output"', []));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for bad crop');
  except
    on E: EZxError do
      CheckEquals('CONFIG_ERROR', E.Code);
  end;
end;

procedure TConfigTests.KeyMap_mergesWithDefaults;
var
  Path: String;
  C: TBridgeConfig;
begin
  { Config without keyMap keeps the spec 7.3 defaults; an entry in keyMap
    overrides only its own alias. }
  Path := WriteConfig('km.json', FullProfileJson('x.exe', 'T', 'out'));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('Shift', C.KeyMap.Values['ZX_CAPS'], 'default ZX_CAPS');
    CheckEquals('Ctrl', C.KeyMap.Values['ZX_SYMBOL'], 'default ZX_SYMBOL');
    CheckEquals('Enter', C.KeyMap.Values['ZX_ENTER'], 'default ZX_ENTER');
    CheckEquals('Space', C.KeyMap.Values['ZX_SPACE'], 'default ZX_SPACE');
  finally
    C.Free;
  end;
  Path := WriteConfig('km2.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', '"input": {"keyMap": {"ZX_SYMBOL": "Alt"}}, "output"', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals('Alt', C.KeyMap.Values['ZX_SYMBOL'], 'override applied');
    CheckEquals('Shift', C.KeyMap.Values['ZX_CAPS'], 'default preserved');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.WhitespaceExe_configError;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('wsexe.json', FullProfileJson('   ', 'T', 'out'));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for whitespace-only exe');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.ExpectConfigError(const FileName, JsonFragment: String);
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig(FileName,
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output"', JsonFragment + ', "output"', []));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for: ' + JsonFragment);
  except
    on E: EZxError do
      CheckEquals('CONFIG_ERROR', E.Code);
  end;
end;

procedure TConfigTests.WhitespaceOutputDir_configError;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('wsoutdir.json', FullProfileJson('x.exe', 'T', '   '));
  try
    C := LoadBridgeConfig(Path, '');
    C.Free;
    Fail('expected EZxError CONFIG_ERROR for whitespace-only output.dir');
  except
    on E: EZxError do
    begin
      CheckEquals('CONFIG_ERROR', E.Code);
      CheckEquals(ZX_EXIT_CONFIG, E.ExitCode);
    end;
  end;
end;

procedure TConfigTests.WhitespaceStateFile_fallbackToDefault;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('wsstate.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output": {"dir": "out"}',
      '"output": {"dir": "out", "stateFile": "   "}', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals(ExpandFileName('out\state.json'), C.StateFile,
      'whitespace stateFile falls back to default');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.WhitespaceReportFile_fallbackToDefault;
var
  Path: String;
  C: TBridgeConfig;
begin
  Path := WriteConfig('wsreport.json',
    StringReplace(FullProfileJson('x.exe', 'T', 'out'),
      '"output": {"dir": "out"}',
      '"output": {"dir": "out", "reportFile": "   "}', []));
  C := LoadBridgeConfig(Path, '');
  try
    CheckEquals(ExpandFileName('out\report.json'), C.ReportFile,
      'whitespace reportFile falls back to default');
  finally
    C.Free;
  end;
end;

procedure TConfigTests.NegativeDelayMs_configError;
begin
  ExpectConfigError('negdelay.json', '"input": {"delayMs": -1}');
end;

procedure TConfigTests.NegativeHoldMs_configError;
begin
  ExpectConfigError('neghold.json', '"input": {"holdMs": -1}');
end;

procedure TConfigTests.Utf8WithoutBom_cyrillicPathLoaded;
var
  Path: String;
  Json: UTF8String;
  F: TFileStream;
  C: TBridgeConfig;
begin
  { Write raw UTF-8 bytes without BOM (this unit has $codepage utf8, so
    Json is already UTF-8-encoded): the loader must decode it as UTF-8. }
  ForceDirectories(TMP_DIR);
  Path := TMP_DIR + '\utf8.json';
  Json := UTF8String(FullProfileJson('Эмуляторы\\emul.exe', 'Эмулятор ZX', 'out'));
  F := TFileStream.Create(Path, fmCreate);
  try
    F.WriteBuffer(Pointer(Json)^, Length(Json));
  finally
    F.Free;
  end;
  C := LoadBridgeConfig(Path, '');
  try
    CheckTrue(Pos('Эмуляторы\emul.exe', C.EmulatorExe) > 0,
      'cyrillic exe path survives: ' + C.EmulatorExe);
    CheckEquals('Эмулятор ZX', C.EmulatorWindowTitle,
      'cyrillic windowTitle survives');
  finally
    C.Free;
  end;
end;

initialization
  RegisterTest('config', TConfigTests);

end.
