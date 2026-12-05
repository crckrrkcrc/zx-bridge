unit scenarios;

{$mode objfpc}{$H+}
interface
uses commands, fpjson;
procedure StepArguments(Step: TJSONObject; const Cmd: String; var Child: TCommandContext);
function OptionName(const S: String): String;
implementation
uses Classes, SysUtils, Math, Windows, windowmgr, desktop, keyboard, winutils, jsonout;

function OptionName(const S: String): String;
var I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if S[I] in ['A'..'Z'] then Result := Result+'-'+LowerCase(S[I])
    else Result := Result+S[I];
end;

procedure StepArguments(Step: TJSONObject; const Cmd: String; var Child: TCommandContext);
var I,J: Integer; K: String; V: TJSONData;
begin
  for I := 0 to Step.Count-1 do begin
    K := Step.Names[I]; V := Step.Items[I];
    if (K='cmd') or (K='action') or (K='timeoutMs') then Continue;
    if (K='keys') and (Cmd='keys') then begin
      if V.JSONType<>jtArray then Invalid('keys must be an array');
      for J := 0 to V.Count-1 do begin
        if V.Items[J].JSONType<>jtString then Invalid('Expected key name');
        Child.Args.Add(V.Items[J].AsString);
      end;
    end else if ((K='key') and (Cmd='keys')) or ((K='text') and (Cmd='type')) then begin
      if V.JSONType <> jtString then Invalid('Expected string for ' + K);
      Child.Args.Add(V.AsString)
    end else if (K='crop') and (V.JSONType=jtArray) then begin
      if V.Count<>4 then Invalid('Expected four crop offsets');
      Child.Opts.Values['crop'] := Format('%d,%d,%d,%d',
        [V.Items[0].AsInteger,V.Items[1].AsInteger,V.Items[2].AsInteger,V.Items[3].AsInteger]);
    end else if V.JSONType=jtBoolean then begin
      if V.AsBoolean then Child.Opts.Values[OptionName(K)] := '1';
    end else if V.JSONType in [jtString,jtNumber] then Child.Opts.Values[OptionName(K)] := V.AsString
    else Invalid('Unsupported step field: '+K);
  end;
end;

function StepCommand(const Step: TJSONObject; Macro: Boolean): String;
begin
  if Macro then begin
    Result := Step.Get('action','');
    if Result='press' then Result := 'keys';
    if Result='delay' then Result := 'sleep';
  end else Result := Step.Get('cmd','');
end;

function TimeoutMs(Obj: TJSONObject; Default: Integer; Required: Boolean): Integer;
var
  Value: TJSONData;
  N: Int64;
begin
  Value := Obj.Find('timeoutMs');
  if (Value = nil) and not Required then Exit(Default);
  if not (Value is TJSONNumber) or (TJSONNumber(Value).NumberType = ntFloat) then
    Invalid('timeoutMs must be a positive integer');
  N := Value.AsInt64;
  if (N < 1) or (N > High(Integer)) then Invalid('timeoutMs out of range');
  Result := N;
end;

function RunStep(const Parent: TCommandContext; const Cmd: String; Step: TJSONObject;
  Remaining: Integer; Held: TStringList; Macro: Boolean): TJSONObject;
var Child: TCommandContext; Args,Opts: TStringList; Handler: TCommandHandler;
  NeedsConfig: Boolean; W: windowmgr.TWindowInfo; Code: Word; Ms,I: Integer;
begin
  Child := Parent; Child.CommandName := Cmd;
  Child.Globals.TimeoutMs := Min(Remaining,TimeoutMs(Step,Remaining,False));
  Child.Globals.TimeoutSpecified := True;
  if Child.Globals.TimeoutMs<=0 then raise EZxError.Create('WAIT_TIMEOUT','Script deadline expired',ZX_EXIT_TIMEOUT);
  if (Cmd='') or (Cmd='run-script') or (Cmd='serve') or (Macro and (Cmd='macro')) then Invalid('Invalid nested command: '+Cmd);
  Args := TStringList.Create; Opts := TStringList.Create;
  try
    Child.Args := Args; Child.Opts := Opts; StepArguments(Step,Cmd,Child);
    if Cmd='sleep' then begin
      Ms := Number(Child,'ms',-1,0,MaxInt);
      if Ms>Child.Globals.TimeoutMs then raise EZxError.Create('WAIT_TIMEOUT','Delay exceeds timeout',ZX_EXIT_TIMEOUT);
      if not Parent.Globals.DryRun then Sleep(Ms);
      Exit(TJSONObject.Create(['ms',Ms]));
    end;
    if Macro and ((Cmd='down') or (Cmd='up')) then begin
      Code := KeyCode(Child,Opt(Child,'key')); I := Held.IndexOf(IntToStr(Code));
      if Cmd='down' then begin
        if I>=0 then Invalid('Key already held by macro');
        if not Parent.Globals.DryRun then begin W := InputTarget(Child); VerifyForeground(W); SendKeyEvent(Code,False); end;
        Held.Add(IntToStr(Code));
      end else begin
        if I<0 then Invalid('Key not held by macro');
        if not Parent.Globals.DryRun then SendKeyEvent(Code,True);
        Held.Delete(I);
      end;
      Exit(TJSONObject.Create);
    end;
    if not GetCommandHandler(Cmd,Handler,NeedsConfig) then Invalid('Unknown step command: '+Cmd);
    if Parent.Globals.DryRun and (Cmd <> 'keys') and (Cmd <> 'type') and (Cmd <> 'macro') then
      Exit(TJSONObject.Create(['dryRun',True]));
    Result := Handler(Child);
    if (Cmd='compare') and not Result.Booleans['match'] then begin
      Result.Free;
      raise EZxError.Create('IMAGE_MISMATCH','Screen differs from golden image.',ZX_EXIT_TEST_FAILED);
    end;
  finally Opts.Free; Args.Free; end;
end;

function ScenarioCommand(var C: TCommandContext): TJSONObject;
var
  Script,Report,Entry,Artifacts,Payload,Step: TJSONObject;
  Steps,Entries: TJSONArray;
  Held: TStringList;
  Path,ReportPath,Cmd,FirstCode,FirstMessage: String;
  I,Limit,FirstFailure: Integer;
  Started,NowMs: QWord;
  Macro: Boolean;
  ETest: EZxError;
begin
  Macro := C.CommandName='macro';
  if Macro then Path := Opt(C,'file')
  else begin
    if C.Args.Count<>1 then Invalid('run-script requires a script path'); Path := C.Args[0];
  end;
  if Path='' then Invalid('Expected JSON file');
  ReportPath := ExpandFileName(Opt(C,'report',C.Config.ReportFile));
  if not Macro then ValidateOutputPath(ReportPath);
  Script := ReadObject(Path);
  Held := TStringList.Create; Report := TJSONObject.Create;
  try
    if not Macro and (Trim(Script.Get('name', '')) = '') then Invalid('Expected a non-empty script name');
    Steps := Script.Get('steps',TJSONArray(nil));
    if Steps=nil then Invalid('Expected steps array');
    Limit := TimeoutMs(Script,C.Globals.TimeoutMs,not Macro);
    if C.Globals.TimeoutSpecified then Limit := Min(Limit,C.Globals.TimeoutMs);
    Started := GetTickCount64; FirstFailure := 0;
    Report.Add('script',ExpandFileName(Path)); Report.Add('startedAt',IsoNowUtc);
    Entries := TJSONArray.Create; Report.Add('steps',Entries);
    Artifacts := TJSONObject.Create; Report.Add('artifacts',Artifacts);
    for I := 0 to Steps.Count-1 do begin
      Entry := TJSONObject.Create; Entries.Add(Entry); Entry.Add('step',I+1); Cmd := '';
      try
        if Steps.Items[I].JSONType<>jtObject then Invalid('Step must be an object');
        Step := Steps.Objects[I]; Cmd := StepCommand(Step,Macro); Entry.Add('cmd',Cmd);
        NowMs := GetTickCount64;
        if NowMs-Started>=QWord(Limit) then raise EZxError.Create('WAIT_TIMEOUT','Script deadline expired',ZX_EXIT_TIMEOUT);
        Payload := RunStep(C,Cmd,Step,Limit-Integer(NowMs-Started),Held,Macro);
        Entry.Add('result',Payload); Entry.Add('ok',True);
        if Payload.IndexOfName('path')>=0 then Artifacts.Strings[Cmd] := Payload.Strings['path'];
      except
        on E: Exception do begin
          Entry.Add('ok',False);
          if E is EZxError then Entry.Add('error',TJSONObject.Create(['code',EZxError(E).Code,'message',E.Message]))
          else Entry.Add('error',TJSONObject.Create(['code','INTERNAL_ERROR','message',E.Message]));
          if FirstFailure=0 then begin
            FirstFailure := I+1; FirstCode := Entry.Objects['error'].Strings['code']; FirstMessage := E.Message;
          end;
          if not Flag(C,'continue-on-error') then Break;
        end;
      end;
    end;
    if FirstFailure=0 then Report.Add('status','pass') else begin
      Report.Add('status','fail'); Report.Add('failedStep',FirstFailure);
    end;
    Report.Add('durationMs',Int64(GetTickCount64-Started)); Report.Add('finishedAt',IsoNowUtc);
    if C.Globals.DryRun then Report.Add('dryRun',True);
    if not Macro and not C.Globals.DryRun then begin
      Artifacts.Add('report',ReportPath);
      Report.Add('ok',FirstFailure=0);
      if FirstFailure<>0 then Report.Add('error',TJSONObject.Create(['code',FirstCode,'message',FirstMessage]));
      AtomicWriteFile(ReportPath,Report.FormatJSON);
      Report.Delete('ok');
      if FirstFailure<>0 then Report.Delete('error');
    end;
    if FirstFailure<>0 then begin
      ETest := EZxError.Create(FirstCode,FirstMessage,ZX_EXIT_TEST_FAILED);
      ETest.Details := Report; Report := nil; raise ETest;
    end;
    Result := Report; Report := nil;
  finally
    try
      if not C.Globals.DryRun then for I := Held.Count-1 downto 0 do SendKeyEvent(StrToInt(Held[I]),True);
    finally Held.Free; Report.Free; Script.Free; end;
  end;
end;

initialization
  RegisterCommand('macro',@ScenarioCommand);
  RegisterCommand('run-script',@ScenarioCommand);
end.
