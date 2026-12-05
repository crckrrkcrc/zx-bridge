unit logger;

{$mode objfpc}{$H+}
{$codepage utf8}

{
  Logging (spec section 8.6): levels error/warn/info/debug, default info.
  Output goes to stderr and optionally to a log file, never to stdout
  (stdout is reserved for JSON output, spec section 5.2).
}

interface

uses
  SysUtils, Classes;

type
  TLogLevel = (llError, llWarn, llInfo, llDebug);

  TLogger = class
  private
    FLevel: TLogLevel;
    FStream: TFileStream;
  public
    constructor Create(ALevel: TLogLevel; const ALogFile: String = '');
    destructor Destroy; override;
    property Level: TLogLevel read FLevel write FLevel;
    procedure Log(ALevel: TLogLevel; const Msg: String);
    procedure Error(const Msg: String);
    procedure Warn(const Msg: String);
    procedure Info(const Msg: String);
    procedure Debug(const Msg: String);
  end;

function ParseLogLevel(const S: String; out L: TLogLevel): Boolean;
function LogLevelToString(L: TLogLevel): String;

implementation

function ParseLogLevel(const S: String; out L: TLogLevel): Boolean;
begin
  Result := True;
  case LowerCase(S) of
    'error': L := llError;
    'warn':  L := llWarn;
    'info':  L := llInfo;
    'debug': L := llDebug;
  else
    Result := False;
  end;
end;

function LogLevelToString(L: TLogLevel): String;
begin
  case L of
    llError: Result := 'error';
    llWarn:  Result := 'warn';
    llInfo:  Result := 'info';
    llDebug: Result := 'debug';
  else
    Result := 'info';
  end;
end;

function LogTimestamp: String;
begin
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', Now);
end;

constructor TLogger.Create(ALevel: TLogLevel; const ALogFile: String);
var
  Dir: String;
begin
  inherited Create;
  FLevel := ALevel;
  FStream := nil;
  if ALogFile <> '' then
  begin
    Dir := ExtractFileDir(ExpandFileName(ALogFile));
    if (Dir <> '') and not DirectoryExists(Dir) then
      ForceDirectories(Dir);
    if FileExists(ALogFile) then
    begin
      FStream := TFileStream.Create(ALogFile, fmOpenReadWrite or fmShareDenyWrite);
      FStream.Seek(0, soFromEnd);
    end
    else
      FStream := TFileStream.Create(ALogFile, fmCreate or fmShareDenyWrite);
  end;
end;

destructor TLogger.Destroy;
begin
  FStream.Free;
  inherited Destroy;
end;

procedure TLogger.Log(ALevel: TLogLevel; const Msg: String);
var
  Line: String;
begin
  if ALevel > FLevel then
    Exit;
  Line := Format('%s [%s] %s', [LogTimestamp, LogLevelToString(ALevel), Msg]);
  WriteLn(StdErr, Line);
  Flush(StdErr);
  if FStream <> nil then
  begin
    Line := Line + #13#10;
    FStream.WriteBuffer(Line[1], Length(Line));
  end;
end;

procedure TLogger.Error(const Msg: String);
begin
  Log(llError, Msg);
end;

procedure TLogger.Warn(const Msg: String);
begin
  Log(llWarn, Msg);
end;

procedure TLogger.Info(const Msg: String);
begin
  Log(llInfo, Msg);
end;

procedure TLogger.Debug(const Msg: String);
begin
  Log(llDebug, Msg);
end;

end.
