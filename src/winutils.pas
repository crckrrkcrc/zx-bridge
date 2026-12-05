unit winutils;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Windows and text utilities:
  - DPI awareness init (spec 8.3, AD-5),
  - UTF-8 console, UTF8 <-> WideString helpers (spec 8.4),
  - argument quoting, path normalization and comparison,
  - atomic file write (spec 8.5),
  - output path validation against system directories (spec 15.4),
  - ISO-8601 UTC timestamp.
}

interface

uses
  SysUtils, Classes;

{ Calls SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2), falls back to
  SetProcessDPIAware on older systems. Safe to call once at startup. }
procedure InitDpiAwareness;

{ Enables UTF-8 console output (spec 8.4). }
procedure InitUtf8Console;

function Utf8ToWide(const S: String): WideString;
function WideToUtf8(const S: WideString): String;

{ Quotes an argument for a command line following the CommandLineToArgvW /
  MSVCRT rules: wraps in double quotes when the value is empty or contains
  spaces, tabs or quotes, escapes inner quotes as \" and doubles backslashes
  that precede a quote or the closing quote. Not safe for cmd.exe /c
  command lines - cmd metacharacters (& | % ^) are not escaped; use only
  with direct CreateProcessW. }
function QuoteArg(const Arg: String): String;

{ Normalizes a path for comparison: absolute, backslashes, no trailing
  separator, case folding. }
function NormalizePath(const Path: String): String;
function SamePath(const A, B: String): Boolean;

{ Writes Content to FileName atomically via temp file + rename.
  Creates the target directory if missing. Validates FileName against
  system directories first (ValidateOutputPath). Raises on failure. }
procedure AtomicWriteFile(const FileName: String; const Content: String);

{ Rejects writes into system locations (SystemRoot, ProgramFiles, drive
  roots) with EZxError FORBIDDEN_PATH, exit code 11 (spec 15.4, 5.4). }
procedure ValidateOutputPath(const Path: String);

{ Current UTC time as ISO-8601, e.g. 2026-08-06T12:00:00Z. }
function IsoNowUtc: String;

implementation

uses
  Windows, commands;

const
  { DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4 }
  DPI_CTX_PER_MONITOR_AWARE_V2 = Pointer(PtrInt(-4));

type
  TSetProcessDpiAwarenessContext = function(Value: Pointer): LongBool; stdcall;
  TSetProcessDPIAware = function: LongBool; stdcall;

procedure InitDpiAwareness;
var
  H: HMODULE;
  Ctx: TSetProcessDpiAwarenessContext;
  Aware: TSetProcessDPIAware;
begin
  H := GetModuleHandle('user32.dll');
  if H = 0 then
    Exit;
  Ctx := TSetProcessDpiAwarenessContext(
    GetProcAddress(H, 'SetProcessDpiAwarenessContext'));
  if Assigned(Ctx) then
    if Ctx(DPI_CTX_PER_MONITOR_AWARE_V2) then
      Exit;
  Aware := TSetProcessDPIAware(GetProcAddress(H, 'SetProcessDPIAware'));
  if Assigned(Aware) then
    Aware();
end;

procedure InitUtf8Console;
begin
  SetConsoleOutputCP(CP_UTF8);
  SetConsoleCP(CP_UTF8);
  SetTextCodePage(Input,CP_UTF8);
  SetTextCodePage(Output,CP_UTF8);
  SetTextCodePage(StdErr,CP_UTF8);
end;

function Utf8ToWide(const S: String): WideString;
begin
  Result := UTF8Decode(S);
end;

function WideToUtf8(const S: WideString): String;
begin
  Result := UTF8Encode(S);
end;

function QuoteArg(const Arg: String): String;
var
  I, Bs: Integer;
begin
  if (Arg <> '') and (Pos(' ', Arg) = 0) and (Pos(#9, Arg) = 0) and
     (Pos('"', Arg) = 0) then
    Exit(Arg);
  { CommandLineToArgvW / MSVCRT rules: a quote is escaped as \"; every run
    of backslashes immediately before a quote (or before the closing quote)
    is doubled. Backslashes elsewhere are passed through unchanged. }
  Result := '"';
  I := 1;
  while I <= Length(Arg) do
  begin
    if Arg[I] = '\' then
    begin
      Bs := 0;
      while (I <= Length(Arg)) and (Arg[I] = '\') do
      begin
        Inc(Bs);
        Inc(I);
      end;
      if I > Length(Arg) then
        { Trailing backslash run: doubles so it does not escape the closing
          quote of the wrapper. }
        Result := Result + StringOfChar('\', Bs * 2)
      else if Arg[I] = '"' then
      begin
        Result := Result + StringOfChar('\', Bs * 2) + '\"';
        Inc(I);
      end
      else
        Result := Result + StringOfChar('\', Bs);
    end
    else if Arg[I] = '"' then
    begin
      Result := Result + '\"';
      Inc(I);
    end
    else
    begin
      Result := Result + Arg[I];
      Inc(I);
    end;
  end;
  Result := Result + '"';
end;

function NormalizePath(const Path: String): String;
begin
  Result := Trim(Path);
  if Result = '' then
    Exit;
  Result := ExpandFileName(Result);
  Result := StringReplace(Result, '/', '\', [rfReplaceAll]);
  while (Length(Result) > 3) and (Result[Length(Result)] = '\') do
    Delete(Result, Length(Result), 1);
  Result := LowerCase(Result);
end;

function SamePath(const A, B: String): Boolean;
begin
  Result := NormalizePath(A) = NormalizePath(B);
end;

procedure AtomicWriteFile(const FileName: String; const Content: String);
var
  Dir, Tmp: String;
  F: TFileStream;
  Id: TGuid;
begin
  ValidateOutputPath(FileName);
  Dir := ExtractFileDir(ExpandFileName(FileName));
  if (Dir <> '') and (not DirectoryExists(Dir)) then
    if not ForceDirectories(Dir) then
      raise EZxError.Create('FORBIDDEN_PATH',
        'Cannot create output directory: ' + Dir, ZX_EXIT_SECURITY,
        ['Check access rights to the target directory.',
         'Use --out with a project-local directory such as out\']);
  CreateGUID(Id);
  Tmp := FileName + '.' + GUIDToString(Id) + '.part';
  try
    F := TFileStream.Create(Tmp, fmCreate);
    try
      if Length(Content) > 0 then F.WriteBuffer(Content[1], Length(Content));
    finally F.Free; end;
    if not MoveFileExW(PWideChar(Utf8ToWide(Tmp)),PWideChar(Utf8ToWide(FileName)),MOVEFILE_REPLACE_EXISTING) then
      raise EZxError.Create('WRITE_FAILED','Cannot replace '+FileName,ZX_EXIT_GENERIC,[SysErrorMessage(GetLastError)]);
  finally
    SysUtils.DeleteFile(Tmp);
  end;
end;

procedure ValidateOutputPath(const Path: String);
var
  N: String;

  function UnderDir(const Dir: String): Boolean;
  var
    D: String;
  begin
    D := NormalizePath(SysUtils.GetEnvironmentVariable(Dir));
    Result := (D <> '') and
      (Copy(N, 1, Length(D)) = D) and
      ((Length(N) = Length(D)) or (N[Length(D) + 1] = '\'));
  end;

var
  Expanded: String;
begin
  N := NormalizePath(Path);
  Expanded := ExpandFileName(Path);
  { Drive root itself as a target file name is never valid output. }
  if (Length(Expanded) = 3) and (Expanded[2] = ':') and (Expanded[3] = '\') then
    raise EZxError.Create('FORBIDDEN_PATH',
      'Refusing to write to a drive root: ' + Expanded, ZX_EXIT_SECURITY,
      ['Choose a project-local output path, e.g. out\file.png']);
  if UnderDir('SystemRoot') or UnderDir('ProgramFiles') or
     UnderDir('ProgramFiles(x86)') or UnderDir('ProgramW6432') then
    raise EZxError.Create('FORBIDDEN_PATH',
      'Refusing to write into a system directory: ' + Expanded,
      ZX_EXIT_SECURITY,
      ['Choose a project-local output path, e.g. out\file.png',
       'System directories are protected (spec 15.4).']);
end;

function IsoNowUtc: String;
var
  ST: TSystemTime;
begin
  GetSystemTime(ST);
  Result := Format('%.4d-%.2d-%.2dT%.2d:%.2d:%.2dZ',
    [ST.wYear, ST.wMonth, ST.wDay, ST.wHour, ST.wMinute, ST.wSecond]);
end;

end.
