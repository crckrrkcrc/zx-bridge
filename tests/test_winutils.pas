unit test_winutils;

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  fpcunit, testregistry;

type
  TWinUtilsTests = class(TTestCase)
  published
    procedure QuoteArg_plain;
    procedure QuoteArg_spaces;
    procedure QuoteArg_tab;
    procedure QuoteArg_quotes;
    procedure QuoteArg_trailingBackslash;
    procedure QuoteArg_backslashBeforeQuote;
    procedure QuoteArg_backslashWithSpace;
    procedure QuoteArg_empty;
    procedure NormalizePath_slashes;
    procedure NormalizePath_trailing;
    procedure SamePath_case;
    procedure SamePath_slashes;
    procedure SamePath_different;
    procedure AtomicWrite_roundtrip;
    procedure ValidateOutputPath_systemRoot_rejected;
    procedure ValidateOutputPath_driveRoot_rejected;
    procedure ValidateOutputPath_normalAccepted;
    procedure IsoNowUtc_format;
    procedure Utf8Wide_roundtrip;
  end;

implementation

uses
  SysUtils, Classes, commands, winutils;

procedure TWinUtilsTests.QuoteArg_plain;
begin
  CheckEquals('abc', QuoteArg('abc'));
  CheckEquals('C:\path\file.png', QuoteArg('C:\path\file.png'));
end;

procedure TWinUtilsTests.QuoteArg_spaces;
begin
  CheckEquals('"a b c"', QuoteArg('a b c'));
end;

procedure TWinUtilsTests.QuoteArg_tab;
begin
  { Tab splits the argument too: CommandLineToArgvW/MSVCRT break on #9. }
  CheckEquals('"a'#9'b"', QuoteArg('a'#9'b'));
end;

procedure TWinUtilsTests.QuoteArg_quotes;
begin
  CheckEquals('"say \"hi\""', QuoteArg('say "hi"'));
end;

procedure TWinUtilsTests.QuoteArg_trailingBackslash;
begin
  { Trailing backslash doubles so it does not escape the closing quote. }
  CheckEquals('"C:\my dir\\"', QuoteArg('C:\my dir\'));
end;

procedure TWinUtilsTests.QuoteArg_backslashBeforeQuote;
begin
  { Backslash run before an inner quote doubles, quote itself is escaped. }
  CheckEquals('"a\\\"b"', QuoteArg('a\"b'));
end;

procedure TWinUtilsTests.QuoteArg_backslashWithSpace;
begin
  { Backslash not before a quote passes through unchanged. }
  CheckEquals('"a b\c"', QuoteArg('a b\c'));
end;

procedure TWinUtilsTests.QuoteArg_empty;
begin
  CheckEquals('""', QuoteArg(''));
end;

procedure TWinUtilsTests.NormalizePath_slashes;
begin
  CheckEquals(NormalizePath('out/a/b.png'), NormalizePath('out\a\b.png'));
end;

procedure TWinUtilsTests.NormalizePath_trailing;
begin
  CheckEquals(NormalizePath('out'), NormalizePath('out\'));
end;

procedure TWinUtilsTests.SamePath_case;
begin
  CheckTrue(SamePath('Out\File.PNG', 'out\file.png'), 'case-insensitive');
end;

procedure TWinUtilsTests.SamePath_slashes;
begin
  CheckTrue(SamePath('out/file.png', 'out\file.png'), 'slash-insensitive');
end;

procedure TWinUtilsTests.SamePath_different;
begin
  CheckFalse(SamePath('out\a.png', 'out\b.png'));
end;

procedure TWinUtilsTests.AtomicWrite_roundtrip;
var
  Dir, F, Expected, Got: String;
  Stream: TFileStream;
begin
  Dir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'atomic';
  ForceDirectories(Dir);
  F := Dir + '\nested\file.txt';
  Expected := 'test content ' + UTF8String('Привет') + ' 12345';
  AtomicWriteFile(F, Expected);
  CheckTrue(FileExists(F), 'file written');
  Stream := TFileStream.Create(F, fmOpenRead);
  try
    SetLength(Got, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Got[1], Stream.Size);
  finally
    Stream.Free;
  end;
  { Compare raw bytes: string comparison would honor codepage tags. }
  CheckEquals(Length(Expected), Length(Got), 'byte length');
  CheckTrue(CompareMem(@Expected[1], @Got[1], Length(Expected)),
    'content roundtrip bytes');
  CheckFalse(FileExists(F + '.part'), 'temp file renamed away');
end;

procedure TWinUtilsTests.ValidateOutputPath_systemRoot_rejected;
var
  P: String;
begin
  P := GetEnvironmentVariable('SystemRoot');
  if P = '' then
    Exit;
  P := P + '\zxbridge-test-evil.txt';
  try
    ValidateOutputPath(P);
    Fail('expected EZxError');
  except
    on E: EZxError do
    begin
      CheckEquals('FORBIDDEN_PATH', E.Code);
      CheckEquals(ZX_EXIT_SECURITY, E.ExitCode);
    end;
  end;
end;

procedure TWinUtilsTests.ValidateOutputPath_driveRoot_rejected;
begin
  try
    ValidateOutputPath('C:\');
    Fail('expected EZxError');
  except
    on E: EZxError do
      CheckEquals('FORBIDDEN_PATH', E.Code);
  end;
end;

procedure TWinUtilsTests.ValidateOutputPath_normalAccepted;
begin
  { Must not raise. }
  ValidateOutputPath('out\screen.png');
  ValidateOutputPath(ExpandFileName('out\sub dir\file.txt'));
end;

procedure TWinUtilsTests.IsoNowUtc_format;
var
  S: String;
begin
  S := IsoNowUtc;
  CheckEquals(20, Length(S), 'length');
  CheckEquals('T', S[11], 'T separator');
  CheckEquals('Z', S[20], 'Z suffix');
  CheckEquals('-', S[5], 'date sep');
  CheckEquals(':', S[14], 'time sep');
end;

procedure TWinUtilsTests.Utf8Wide_roundtrip;
var
  S: String;
begin
  S := 'Пути C:\игры\файл.sna';
  CheckEquals(S, WideToUtf8(Utf8ToWide(S)), 'utf8-wide roundtrip');
end;

initialization
  RegisterTest('winutils', TWinUtilsTests);

end.
