unit config;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Configuration and profile loading (spec section 7, plan 2.2).
  - JSON file, default path config\zxbridge.json (--config overrides).
  - Named profiles under "profiles", top-level "defaultProfile", global
    option --profile overrides it.
  - Required fields per profile: emulator.exe, emulator.windowTitle,
    output.dir (spec 7.2). Anything unknown is ignored (forward-compat).
  - Input paths (emulator.exe, emulator.workingDir, relative ones) resolve
    from the directory of the config file; output paths resolve from the
    current working directory (AD-7).
  - Errors raise EZxError CONFIG_ERROR or PROFILE_NOT_FOUND, exit code 3
    (spec 5.4).
}

interface

uses
  Classes, SysUtils;

const
  { Default config location relative to CWD (spec section 7). }
  DEFAULT_CONFIG_PATH = 'config\zxbridge.json';

  { Input methods the MVP knows about. sendinput and sendinput_scancode are
    equivalent and working; postmessage, sendmessage and external are known
    to the parser but commands fail on them with NOT_IMPLEMENTED (AD-11). }
  INPUT_METHODS: array[0..4] of String =
    ('sendinput', 'sendinput_scancode', 'postmessage', 'sendmessage',
     'external');

type
  TBridgeConfig = class
  private
    FEmulatorArguments: TStringList;
    FKeyMap: TStringList;
    FResetKeys: TStringList;
  public
    { emulator }
    EmulatorExe: String;         { absolute path after AD-7 resolution }
    EmulatorWorkingDir: String;  { absolute; defaults to the exe directory }
    EmulatorWindowTitle: String;
    EmulatorDesktop: String;
    ResetMethod: String;
    { capture }
    CaptureMode: String;         { default gdi }
    CaptureRegion: String;       { default client }
    CaptureFormat: String;       { default png }
    CaptureCrop: array[0..3] of Integer; { edge offsets L,T,R,B (AD-6) }
    { input }
    InputMethod: String;         { default sendinput_scancode (AD-11) }
    InputDelayMs: Integer;       { default 80 (spec 10.3) }
    InputHoldMs: Integer;        { default 30 (spec 10.3) }
    { output: absolute paths, resolved from CWD (AD-7) }
    OutputDir: String;           { required in a profile }
    StateFile: String;           { default <OutputDir>\state.json }
    ReportFile: String;          { default <OutputDir>\report.json }
    { Automatic recognition uses the explicitly configured executable. }
    OcrEnabled: Boolean;
    Tesseract: String;
    { ZX_* alias -> PC key name, spec 7.3 defaults merged with config }
    property EmulatorArguments: TStringList read FEmulatorArguments;
    property KeyMap: TStringList read FKeyMap;
    property ResetKeys: TStringList read FResetKeys;
    constructor Create;
    destructor Destroy; override;
  end;

{ Loads and validates the active profile. ConfigPath '' means
  DEFAULT_CONFIG_PATH. ProfileOverride '' means the defaultProfile key.
  Raises EZxError: CONFIG_ERROR (missing file, broken JSON, missing
  required field, unknown input.method), PROFILE_NOT_FOUND.
  Caller owns the result. }
function LoadBridgeConfig(const ConfigPath, ProfileOverride: String): TBridgeConfig;

implementation

uses
  fpJSON, jsonparser, commands;

{ ZX_* aliases that always work even without a keyMap section (spec 7.3).
  config.pas ships its own copy for C2; C7 keymap.pas may take over. }
procedure FillDefaultKeyMap(M: TStringList);
begin
  M.Values['ZX_CAPS'] := 'Shift';
  M.Values['ZX_SYMBOL'] := 'Ctrl';
  M.Values['ZX_ENTER'] := 'Enter';
  M.Values['ZX_SPACE'] := 'Space';
end;

constructor TBridgeConfig.Create;
begin
  inherited Create;
  FEmulatorArguments := TStringList.Create;
  FKeyMap := TStringList.Create;
  FResetKeys := TStringList.Create;
  ResetMethod := 'restart_last_file';
  FillDefaultKeyMap(FKeyMap);
  CaptureMode := 'gdi';
  CaptureRegion := 'client';
  CaptureFormat := 'png';
  FillChar(CaptureCrop, SizeOf(CaptureCrop), 0);
  InputMethod := 'sendinput_scancode';
  InputDelayMs := 80;
  InputHoldMs := 30;
  OutputDir := 'out';
  OcrEnabled := False;
end;

destructor TBridgeConfig.Destroy;
begin
  FEmulatorArguments.Free;
  FKeyMap.Free;
  FResetKeys.Free;
  inherited Destroy;
end;

function IsKnownInputMethod(const M: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Low(INPUT_METHODS) to High(INPUT_METHODS) do
    if SameText(M, INPUT_METHODS[I]) then
      Exit(True);
end;

function InputMethodsJoined: String;
var
  I: Integer;
begin
  Result := '';
  for I := Low(INPUT_METHODS) to High(INPUT_METHODS) do
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + INPUT_METHODS[I];
  end;
end;

procedure ConfigError(const Message: String);
begin
  raise EZxError.Create('CONFIG_ERROR', Message, ZX_EXIT_CONFIG,
    ['See config\zxbridge.example.json for a complete example.']);
end;

{ Resolves Path against BaseDir when it is not absolute; the result is
  always a normalized absolute path, '' stays ''. }
function ResolveFrom(const BaseDir, Path: String): String;
begin
  Result := Trim(Path);
  if Result = '' then
    Exit;
  if ((Length(Result) >= 2) and (Result[2] = ':')) or
     (Copy(Result, 1, 2) = '\\') then
    Result := ExpandFileName(Result)
  else
    Result := ExpandFileName(IncludeTrailingPathDelimiter(BaseDir) + Result);
end;

function ObjAt(Obj: TJSONObject; const Name: String): TJSONObject;
var
  D: TJSONData;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  D := Obj.Find(Name);
  if (D <> nil) and (D.JSONType = jtObject) then
    Result := TJSONObject(D);
end;

function StrOf(Obj: TJSONObject; const Name, Default: String): String;
var
  D: TJSONData;
begin
  Result := Default;
  if Obj = nil then
    Exit;
  D := Obj.Find(Name);
  if (D <> nil) and (D.JSONType = jtString) then
    Result := D.AsString;
end;

function IntOf(Obj: TJSONObject; const Name: String; Default: Integer): Integer;
var
  D: TJSONData;
begin
  Result := Default;
  if Obj = nil then
    Exit;
  D := Obj.Find(Name);
  if (D <> nil) and (D.JSONType = jtNumber) then
    Result := D.AsInteger;
end;

function BoolOf(Obj: TJSONObject; const Name: String; Default: Boolean): Boolean;
var
  D: TJSONData;
begin
  Result := Default;
  if Obj = nil then
    Exit;
  D := Obj.Find(Name);
  if (D <> nil) and (D.JSONType = jtBoolean) then
    Result := D.AsBoolean;
end;

procedure LoadEmulator(const Prof: TJSONObject; const ConfigDir: String;
  Cfg: TBridgeConfig);
var
  Emu: TJSONObject;
  Arr: TJSONArray;
  D: TJSONData;
  I: Integer;
begin
  Emu := ObjAt(Prof, 'emulator');
  if Emu = nil then
    ConfigError('Profile is missing the emulator section.');
  Cfg.EmulatorExe := Trim(StrOf(Emu, 'exe', ''));
  Cfg.EmulatorDesktop := Trim(StrOf(Emu, 'desktop', ''));
  Cfg.EmulatorWindowTitle := Trim(StrOf(Emu, 'windowTitle', ''));
  if Cfg.EmulatorExe = '' then
    ConfigError('Required config field missing: emulator.exe (spec 7.2).');
  if Cfg.EmulatorWindowTitle = '' then
    ConfigError('Required config field missing: emulator.windowTitle (spec 7.2).');
  Cfg.EmulatorExe := ResolveFrom(ConfigDir, Cfg.EmulatorExe);
  Cfg.EmulatorWorkingDir := ResolveFrom(ConfigDir, StrOf(Emu, 'workingDir', ''));
  if Cfg.EmulatorWorkingDir = '' then
    Cfg.EmulatorWorkingDir := ExtractFileDir(Cfg.EmulatorExe);
  D := Emu.Find('arguments');
  if D <> nil then
  begin
    if D.JSONType <> jtArray then
      ConfigError('emulator.arguments must be an array of strings.');
    Arr := TJSONArray(D);
    for I := 0 to Arr.Count - 1 do
    begin
      if Arr.Items[I].JSONType <> jtString then
        ConfigError('emulator.arguments must be an array of strings.');
      Cfg.EmulatorArguments.Add(Arr.Items[I].AsString);
    end;
  end;
end;

procedure LoadCapture(const Prof: TJSONObject; Cfg: TBridgeConfig);
const
  CROP_SHAPE_ERROR = 'capture.crop must be an array of 4 numbers: offsets from each edge.';
var
  Cap: TJSONObject;
  D: TJSONData;
  Arr: TJSONArray;
  I: Integer;
begin
  Cap := ObjAt(Prof, 'capture');
  if Cap = nil then
    Exit;
  Cfg.CaptureMode := StrOf(Cap, 'mode', Cfg.CaptureMode);
  Cfg.CaptureRegion := StrOf(Cap, 'region', Cfg.CaptureRegion);
  Cfg.CaptureFormat := StrOf(Cap, 'format', Cfg.CaptureFormat);
  D := Cap.Find('crop');
  if D = nil then
    Exit;
  { capture.crop = edge offsets [left, top, right, bottom], AD-6 }
  if (D.JSONType <> jtArray) or (TJSONArray(D).Count <> 4) then
    ConfigError(CROP_SHAPE_ERROR);
  Arr := TJSONArray(D);
  for I := 0 to 3 do
  begin
    if Arr.Items[I].JSONType <> jtNumber then
      ConfigError(CROP_SHAPE_ERROR);
    Cfg.CaptureCrop[I] := Arr.Items[I].AsInteger;
    if Cfg.CaptureCrop[I] < 0 then
      ConfigError('capture.crop offsets must be >= 0.');
  end;
end;

procedure LoadInput(const Prof: TJSONObject; Cfg: TBridgeConfig);
var
  Inp, Km: TJSONObject;
  I: Integer;
begin
  Inp := ObjAt(Prof, 'input');
  if Inp = nil then
    Exit;
  Cfg.InputMethod := StrOf(Inp, 'method', Cfg.InputMethod);
  { Unknown method is a config error; known-but-unimplemented methods
    (postmessage, sendmessage, external) parse fine and the keys/type
    commands fail on them with NOT_IMPLEMENTED (AD-11). }
  if not IsKnownInputMethod(Cfg.InputMethod) then
    ConfigError('Unknown input.method: ' + Cfg.InputMethod +
      '. Allowed: ' + InputMethodsJoined + '.');
  Cfg.InputDelayMs := IntOf(Inp, 'delayMs', Cfg.InputDelayMs);
  if Cfg.InputDelayMs < 0 then
    ConfigError('input.delayMs must be >= 0.');
  Cfg.InputHoldMs := IntOf(Inp, 'holdMs', Cfg.InputHoldMs);
  if Cfg.InputHoldMs < 0 then
    ConfigError('input.holdMs must be >= 0.');
  Km := ObjAt(Inp, 'keyMap');
  if Km <> nil then
    for I := 0 to Km.Count - 1 do
      Cfg.KeyMap.Values[Km.Names[I]] := Km.Items[I].AsString;
end;

procedure LoadOutput(const Prof: TJSONObject; Cfg: TBridgeConfig);
var
  OutSec: TJSONObject;
begin
  { Output paths resolve from CWD, not from the config dir (AD-7). }
  OutSec := ObjAt(Prof, 'output');
  { Trim before the emptiness check: a whitespace-only output.dir would
    otherwise pass the required-field check and expand to '<CWD>\   '. }
  Cfg.OutputDir := Trim(StrOf(OutSec, 'dir', ''));
  if Cfg.OutputDir = '' then
    ConfigError('Required config field missing: output.dir (spec 7.2).');
  Cfg.OutputDir := ExpandFileName(Cfg.OutputDir);
  Cfg.StateFile := Trim(StrOf(OutSec, 'stateFile', ''));
  if Cfg.StateFile = '' then
    Cfg.StateFile := IncludeTrailingPathDelimiter(Cfg.OutputDir) + 'state.json';
  Cfg.StateFile := ExpandFileName(Cfg.StateFile);
  Cfg.ReportFile := Trim(StrOf(OutSec, 'reportFile', ''));
  if Cfg.ReportFile = '' then
    Cfg.ReportFile := IncludeTrailingPathDelimiter(Cfg.OutputDir) + 'report.json';
  Cfg.ReportFile := ExpandFileName(Cfg.ReportFile);
end;

procedure LoadReset(Prof: TJSONObject; Cfg: TBridgeConfig);
var
  Settings: TJSONObject;
  Keys: TJSONData;
  I: Integer;
begin
  if Prof.Find('reset') = nil then Exit;
  Settings := ObjAt(Prof, 'reset');
  if Settings = nil then ConfigError('reset must be an object.');
  Cfg.ResetMethod := StrOf(Settings, 'method', '');
  if Cfg.ResetMethod = 'restart_last_file' then Exit;
  if Cfg.ResetMethod <> 'keys' then ConfigError('reset.method must be restart_last_file or keys.');
  Keys := Settings.Find('keys');
  if not (Keys is TJSONArray) or (Keys.Count = 0) then
    ConfigError('reset.keys must be a non-empty array of key names or chords.');
  for I := 0 to Keys.Count - 1 do begin
    if (Keys.Items[I].JSONType <> jtString) or (Trim(Keys.Items[I].AsString) = '') then
      ConfigError('reset.keys entries must be non-empty strings.');
    Cfg.ResetKeys.Add(Keys.Items[I].AsString);
  end;
end;

function LoadBridgeConfig(const ConfigPath, ProfileOverride: String): TBridgeConfig;
const
  PROFILE_HINT = 'List available profiles in the config or pass --profile <name>.';
var
  Path, ProfileName, ConfigDir, Text: String;
  SL: TStringList;
  Root, Prof: TJSONObject;
  D: TJSONData;
begin
  Path := ConfigPath;
  if Path = '' then
    Path := DEFAULT_CONFIG_PATH;
  if not FileExists(Path) then
  begin
    if ConfigPath = '' then
      raise EZxError.Create('CONFIG_ERROR',
        'Config file not found: ' + Path, ZX_EXIT_CONFIG,
        ['Copy config\zxbridge.example.json to config\zxbridge.json and edit it.',
         'Or pass an explicit path: --config <file>.'])
    else
      raise EZxError.Create('CONFIG_ERROR',
        'Config file not found: ' + Path, ZX_EXIT_CONFIG,
        ['Check the --config path; the file does not exist.']);
  end;
  Text := '';
  SL := TStringList.Create;
  try
    SL.LoadFromFile(Path, TEncoding.UTF8);
    Text := SL.Text;
  finally
    SL.Free;
  end;
  D := nil;
  try
    D := GetJSON(Text);
  except
    on E: Exception do
      raise EZxError.Create('CONFIG_ERROR',
        'Cannot parse config ' + Path + ': ' + E.Message, ZX_EXIT_CONFIG,
        ['The file must be valid JSON (UTF-8, no comments).',
         'Compare with config\zxbridge.example.json.']);
  end;
  try
    if (D = nil) or (D.JSONType <> jtObject) then
      ConfigError('Config root must be a JSON object: ' + Path);
    Root := TJSONObject(D);
    ProfileName := ProfileOverride;
    if ProfileName = '' then
      ProfileName := StrOf(Root, 'defaultProfile', '');
    if ProfileName = '' then
      raise EZxError.Create('PROFILE_NOT_FOUND',
        'No profile selected: defaultProfile is missing and --profile not passed.',
        ZX_EXIT_CONFIG, [PROFILE_HINT]);
    Prof := ObjAt(ObjAt(Root, 'profiles'), ProfileName);
    if Prof = nil then
      raise EZxError.Create('PROFILE_NOT_FOUND',
        'Profile not found in config: ' + ProfileName, ZX_EXIT_CONFIG,
        [PROFILE_HINT]);
    Result := TBridgeConfig.Create;
    try
      ConfigDir := ExtractFileDir(ExpandFileName(Path));
      LoadEmulator(Prof, ConfigDir, Result);
      LoadReset(Prof, Result);
      LoadCapture(Prof, Result);
      LoadInput(Prof, Result);
      LoadOutput(Prof, Result);
      Result.OcrEnabled := BoolOf(ObjAt(Prof, 'ocr'), 'enabled', False);
      Result.Tesseract := ResolveFrom(ConfigDir, StrOf(ObjAt(Prof,'external'),'tesseract',''));
      { Known sections are consumed above; anything else is ignored so new
        keys in configs stay forward-compatible. }
    except
      Result.Free;
      raise;
    end;
  finally
    D.Free;
  end;
end;

{ Note: config and JSON strings are UTF-8 end to end (source files use UTF-8
  codepage; files are read with TEncoding.UTF8). Entry points must call
  SetMultiByteConversionCodePage(CP_UTF8) at startup so untagged-String
  assignments keep raw bytes instead of transcoding to the system ANSI
  codepage. See zxbridge.lpr and tests/runtests.lpr. }

end.
