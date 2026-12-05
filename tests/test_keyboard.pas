unit test_keyboard;

{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, commands, config;
type
  TKeyboardTests = class(TTestCase)
  private
    Context: TCommandContext;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure ResolvesAliasesAndFunctionKeys;
    procedure RejectsUnknownBeforeSending;
    procedure PrintableAsciiInDryRun;
  end;

implementation
uses Windows, SysUtils, Classes, fpjson, keyboard;
procedure TKeyboardTests.SetUp;
begin
  Context.Config := TBridgeConfig.Create;
  Context.Args := TStringList.Create;
  Context.Opts := TStringList.Create;
  Context.Globals.DryRun := True;
end;
procedure TKeyboardTests.TearDown;
begin
  Context.Args.Free;
  Context.Opts.Free;
  Context.Config.Free;
end;
procedure TKeyboardTests.ResolvesAliasesAndFunctionKeys;
begin
  AssertEquals(Integer(VK_SHIFT),Integer(KeyCode(Context,'ZX_CAPS')));
  AssertEquals(Integer(VK_F12),Integer(KeyCode(Context,'F12')));
  AssertEquals(Integer(VK_LWIN),Integer(KeyCode(Context,'win')));
  Context.Config.KeyMap.Values['fire'] := 'Space';
  AssertEquals(Integer(VK_SPACE),Integer(KeyCode(Context,'fire')));
end;
procedure TKeyboardTests.RejectsUnknownBeforeSending;
begin
  Context.CommandName := 'keys';
  Context.Args.Add('Ctrl+bad-key');
  try
    InputCommand(Context).Free; Fail('Unknown chord was accepted');
  except on E: EZxError do AssertEquals(ZX_EXIT_INVALID_ARGS,E.ExitCode); end;
end;
procedure TKeyboardTests.PrintableAsciiInDryRun;
var I: Integer; S: String; J: TJSONObject;
begin
  S := '';
  for I := 32 to 126 do S := S+Chr(I);
  Context.CommandName := 'type';
  Context.Args.Add(S);
  J := InputCommand(Context);
  try AssertEquals(95,J.Integers['count']); finally J.Free; end;
end;
initialization
  RegisterTest(TKeyboardTests);
end.
