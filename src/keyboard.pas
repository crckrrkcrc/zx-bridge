unit keyboard;

{$mode objfpc}{$H+}
interface
uses Windows, SysUtils, Classes, fpjson, commands, windowmgr;

function InputCommand(var C: TCommandContext): TJSONObject;
function KeyCode(const C: TCommandContext; const Name: String): Word;
procedure SendKeyEvent(Key: Word; ReleaseKey: Boolean);
function InputTarget(const C: TCommandContext): TWindowInfo;
procedure VerifyForeground(const W: TWindowInfo);

implementation
uses desktop;

type
  { Win64 INPUT occupies 40 bytes. The union is aligned to pointer size. }
  TNativeInput = record
    Kind: DWORD;
    Padding: DWORD;
    Vk, Scan: Word;
    Flags, Time: DWORD;
    Extra: PtrUInt;
    UnionTail: array[0..7] of Byte;
  end;
function NativeSendInput(Count: UINT; Inputs: Pointer; Size: Integer): UINT;
  stdcall; external 'user32' name 'SendInput';

procedure VerifyForeground(const W: TWindowInfo);
var Pid: DWORD;
begin
  GetWindowThreadProcessId(W.Hwnd,@Pid);
  if (W.Hwnd<>GetForegroundWindow) or (W.Pid<>Pid) then
    raise EZxError.Create('INPUT_FAILED','Emulator does not have keyboard focus.',ZX_EXIT_INPUT_FAILED);
end;

function InputTarget(const C: TCommandContext): TWindowInfo;
var Method: String;
begin
  Method := Opt(C,'method',C.Config.InputMethod);
  if (Method<>'sendinput') and (Method<>'sendinput_scancode') then Invalid('Supported input method: sendinput');
  Result := Target(C);
  if not Flag(C,'no-focus') then FocusTarget(Result);
  VerifyForeground(Result);
end;

{ Win32 virtual keys for the physical US positions used by UnrealSpeccy. }
function AsciiKey(Ch: Char; out Shift: Boolean): Word;
const
  Plain = '1234567890-=[]\;'',./`';
  Shifted = '!@#$%^&*()_+{}|:"<>?~';
  Codes: array[1..21] of Word = ($31,$32,$33,$34,$35,$36,$37,$38,$39,$30,
    $BD,$BB,$DB,$DD,$DC,$BA,$DE,$BC,$BE,$BF,$C0);
var I: Integer;
begin
  Shift := Ch in ['A'..'Z'];
  if UpCase(Ch) in ['A'..'Z'] then Exit(Ord(UpCase(Ch)));
  if Ch=' ' then Exit(VK_SPACE);
  I := Pos(Ch,Plain);
  if I=0 then begin I := Pos(Ch,Shifted); Shift := I>0; end;
  if I=0 then Invalid('Unknown printable key: '+Ch);
  Result := Codes[I];
end;

function KeyCode(const C: TCommandContext; const Name: String): Word;
const
  Names: array[0..28] of String = ('SHIFT','CTRL','CONTROL','ALT','ENTER','RETURN','SPACE','ESC','ESCAPE',
    'TAB','BACKSPACE','DELETE','INSERT','HOME','END','PAGEUP','PAGEDOWN','LEFT','RIGHT','UP','DOWN',
    'CAPSLOCK','LSHIFT','RSHIFT','LCTRL','RCTRL','LALT','RALT','WIN');
  Codes: array[0..28] of Word = (VK_SHIFT,VK_CONTROL,VK_CONTROL,VK_MENU,VK_RETURN,VK_RETURN,VK_SPACE,
    VK_ESCAPE,VK_ESCAPE,VK_TAB,VK_BACK,VK_DELETE,VK_INSERT,VK_HOME,VK_END,VK_PRIOR,VK_NEXT,
    VK_LEFT,VK_RIGHT,VK_UP,VK_DOWN,VK_CAPITAL,VK_LSHIFT,VK_RSHIFT,VK_LCONTROL,VK_RCONTROL,VK_LMENU,VK_RMENU,VK_LWIN);
var S: String; I,N: Integer; Shift: Boolean;
begin
  S := C.Config.KeyMap.Values[Name]; if S='' then S := Name;
  S := UpperCase(S);
  if S='PLUSKEY' then Exit($BB);
  for I := Low(Names) to High(Names) do if S=Names[I] then Exit(Codes[I]);
  if Length(S)=1 then Exit(AsciiKey(S[1],Shift));
  if (Copy(S,1,1)='F') and TryStrToInt(Copy(S,2,MaxInt),N) and (N>=1) and (N<=24) then Exit(VK_F1+N-1);
  Invalid('Unknown key: '+Name);
  Result := 0;
end;

procedure SendKeyEvent(Key: Word; ReleaseKey: Boolean);
const KEYEVENTF_SCANCODE = $8;
var Item: TNativeInput; Scan: UINT;
begin
  FillChar(Item,SizeOf(Item),0); Item.Kind := 1;
  Scan := MapVirtualKeyW(Key,4);
  if Scan=0 then Scan := MapVirtualKeyW(Key,0);
  if Scan=0 then Invalid('Key has no scan code: '+IntToStr(Key));
  Item.Scan := Scan and $ff; Item.Flags := KEYEVENTF_SCANCODE;
  if (Scan shr 8)=$e0 then Item.Flags := Item.Flags or KEYEVENTF_EXTENDEDKEY;
  if ReleaseKey then Item.Flags := Item.Flags or KEYEVENTF_KEYUP;
  if NativeSendInput(1,@Item,SizeOf(Item))<>1 then
    raise EZxError.Create('INPUT_FAILED','SendInput failed. Check desktop and integrity level.',ZX_EXIT_INPUT_FAILED);
end;

type TKeys = array of Word;

function ChordCodes(const C: TCommandContext; const Chord: String): TKeys;
var Parts: TStringList; I: Integer; Expanded: String;
begin
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := True; Parts.Delimiter := '+'; Parts.QuoteChar := #0;
    Expanded := C.Config.KeyMap.Values[Chord];
    if Expanded='' then Expanded := Chord;
    Parts.DelimitedText := Expanded;
    if Parts.Count=0 then Invalid('Empty key combination');
    Result := nil; SetLength(Result,Parts.Count);
    for I := 0 to Parts.Count-1 do Result[I] := KeyCode(C,Parts[I]);
  finally Parts.Free; end;
end;

procedure PressChord(const W: TWindowInfo; const Keys: TKeys; HoldMs: Integer);
var I,Down: Integer;
begin
    Down := 0;
    try
      for I := 0 to High(Keys) do begin
        VerifyForeground(W); SendKeyEvent(Keys[I],False); Inc(Down);
      end;
      Sleep(HoldMs);
    finally
      for I := Down-1 downto 0 do SendKeyEvent(Keys[I],True);
    end;
end;

function TextChord(const C: TCommandContext; Ch: Char): String;
var Shift: Boolean; Key: String;
begin
  if not (Ch in [#32..#126]) then Invalid('type accepts printable ASCII');
  Result := C.Config.KeyMap.Values[Ch];
  if Result<>'' then Exit;
  AsciiKey(Ch,Shift);
  if Ch=' ' then Key := 'Space' else Key := Ch;
  if Ch='+' then Key := 'PLUSKEY';
  Result := '';
  if Shift then Result := 'Shift+';
  Result := Result+Key;
end;

function InputCommand(var C: TCommandContext): TJSONObject;
var Keys,Sent: TStringList; W: TWindowInfo; DelayMs,HoldMs,Times,I,J: Integer;
  TextArg: String; Arr: TJSONArray; Deadline: QWord;
  Chords: array of TKeys;
begin
  if C.Args.Count=0 then Invalid('Expected key names or text');
  DelayMs := Number(C,'delay-ms',C.Config.InputDelayMs,0,MaxInt);
  HoldMs := Number(C,'hold-ms',C.Config.InputHoldMs,0,MaxInt);
  Times := Number(C,'repeat',1,1,MaxInt);
  Keys := TStringList.Create; Sent := TStringList.Create;
  try
    if C.CommandName='type' then begin
      if C.Args.Count<>1 then Invalid('Quote text as one argument');
      TextArg := C.Args[0];
      for I := 1 to Length(TextArg) do Keys.Add(TextChord(C,TextArg[I]));
    end else Keys.Assign(C.Args);
    if QWord(Keys.Count)*QWord(Times)>100000 then Invalid('Input sequence too long');
    SetLength(Chords,Keys.Count);
    for I := 0 to Keys.Count-1 do Chords[I] := ChordCodes(C,Keys[I]);
    if C.Globals.DryRun then Exit(TJSONObject.Create(['dryRun',True,'count',Keys.Count*Times]));
    W := InputTarget(C); Deadline := GetTickCount64 + QWord(C.Globals.TimeoutMs);
    for J := 1 to Times do for I := 0 to Keys.Count-1 do begin
      if GetTickCount64+QWord(HoldMs)>Deadline then
        raise EZxError.Create('INPUT_TIMEOUT','Input sequence exceeded timeout.',ZX_EXIT_TIMEOUT);
      PressChord(W,Chords[I],HoldMs); Sent.Add(Keys[I]);
      if (I<Keys.Count-1) or (J<Times) then begin
        if GetTickCount64+QWord(DelayMs)>Deadline then
          raise EZxError.Create('INPUT_TIMEOUT','Input sequence exceeded timeout.',ZX_EXIT_TIMEOUT);
        Sleep(DelayMs);
      end;
    end;
    Result := TJSONObject.Create(['delayMs',DelayMs]); Arr := TJSONArray.Create; Result.Add('sent',Arr);
    for I := 0 to Sent.Count-1 do Arr.Add(Sent[I]);
  finally Sent.Free; Keys.Free; end;
end;

initialization
  RegisterCommand('keys',@InputCommand);
  RegisterCommand('type',@InputCommand);
end.
