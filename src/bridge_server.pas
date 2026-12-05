unit bridge_server;

{$mode objfpc}{$H+}
interface
implementation
uses Classes, SysUtils, fpjson, jsonparser, fphttpserver, httpdefs, commands,
  cli, scenarios, desktop, winutils;

type
  TLocalServer = class(TFPHTTPServer)
  public
    property Address;
  end;
  TBridgeHTTP = class
    Context: TCommandContext;
    Token: String;
    procedure Request(Sender: TObject; var Req: TFPHTTPConnectionRequest;
      var Resp: TFPHTTPConnectionResponse);
  end;

function CommandResult(const C: TCommandContext; const Method: String; Params: TJSONObject): TJSONObject;
var Args,Opts: TStringList; Child: TCommandContext; Res: TCliResult; Cmd: String;
begin
  Cmd := OptionName(Method);
  if Cmd='serve' then Invalid('Nested server unsupported');
  Args := TStringList.Create; Opts := TStringList.Create;
  try
    Child := C; Child.Args := Args; Child.Opts := Opts;
    if Params<>nil then begin
      StepArguments(Params,Cmd,Child);
      if (Cmd='run-script') and (Params.IndexOfName('script')>=0) then Args.Add(Params.Strings['script']);
      Child.Globals.TimeoutMs := Params.Get('timeoutMs',Child.Globals.TimeoutMs);
      if Params.Find('timeoutMs')<>nil then Child.Globals.TimeoutSpecified := True;
      if Child.Globals.TimeoutMs<=0 then Invalid('timeoutMs must be positive');
    end;
    Res := ExecuteCommand(Cmd,Child.Globals,Args,Opts,C.Log);
    Result := GetJSON(Res.JsonText) as TJSONObject;
  finally Opts.Free; Args.Free; end;
end;

function RPC(const C: TCommandContext; const Line: String): TJSONObject;
var Data: TJSONData; Obj,Answer,Err: TJSONObject; Status: Integer;
  Handler: TCommandHandler; NeedsConfig: Boolean;
begin
  Result := TJSONObject.Create(['jsonrpc','2.0']); Data := nil;
  try
    try
      Status := -32700; Data := GetJSON(Line); Status := -32600;
      if not (Data is TJSONObject) then Invalid('Expected JSON-RPC object');
      Obj := TJSONObject(Data);
      if Assigned(Obj.Find('id')) then Result.Add('id',Obj.Find('id').Clone) else Result.Add('id',TJSONNull.Create);
      if (Obj.Get('jsonrpc','')<>'2.0') or (Obj.Get('method','')='') then Invalid('Invalid JSON-RPC request');
      Status := -32601;
      if not GetCommandHandler(OptionName(Obj.Strings['method']),Handler,NeedsConfig) then Invalid('Unknown method');
      Status := -32602;
      if Assigned(Obj.Find('params')) and not (Obj.Find('params') is TJSONObject) then Invalid('Expected object params');
      Answer := CommandResult(C,Obj.Strings['method'],Obj.Get('params',TJSONObject(nil)));
      if Answer.Booleans['ok'] then Result.Add('result',Answer)
      else begin
        Err := TJSONObject.Create(['code',-32000,'message',Answer.Objects['error'].Strings['message']]);
        Err.Add('data',Answer); Result.Add('error',Err);
      end;
    except on E: Exception do begin
      if Result.Find('id')=nil then Result.Add('id',TJSONNull.Create);
      Result.Add('error',TJSONObject.Create(['code',Status,'message',E.Message]));
    end; end;
  finally Data.Free; end;
end;

procedure TBridgeHTTP.Request(Sender: TObject; var Req: TFPHTTPConnectionRequest;
  var Resp: TFPHTTPConnectionResponse);
var Path,Cmd,K: String; Params,Answer: TJSONObject; D: TJSONData; I: Integer;
begin
  Resp.ContentType := 'application/json; charset=utf-8';
  if Req.Authorization<>'Bearer '+Token then begin
    Resp.Code := 401; Resp.Content := '{"ok":false,"error":{"code":"UNAUTHORIZED"}}'; Exit;
  end;
  Params := nil; Answer := nil;
  try
    try
      Path := Req.PathInfo;
      if Copy(Path,1,4)<>'/v1/' then begin Resp.Code := 404; Invalid('Unknown endpoint'); end;
      Cmd := StringReplace(Copy(Path,5,MaxInt),'/','-',[rfReplaceAll]);
      if (Req.Method<>'POST') and not ((Req.Method='GET') and
        ((Cmd='ping') or (Cmd='state') or (Cmd='version') or (Cmd='doctor') or
        (Cmd='screenshot') or (Cmd='screen-text') or (Cmd='list-windows'))) then begin
        Resp.Code := 405; Invalid('Use POST for this command');
      end;
      if Req.Content<>'' then begin
        D := GetJSON(Req.Content);
        if not (D is TJSONObject) then begin D.Free; Invalid('Expected object body'); end;
        Params := TJSONObject(D);
      end else Params := TJSONObject.Create;
      for I := 0 to Req.QueryFields.Count-1 do begin
        K := Req.QueryFields.Names[I];
        if K='path' then K := 'out';
        if Params.Find(K)=nil then Params.Add(K,Req.QueryFields.ValueFromIndex[I]);
      end;
      if Cmd='ping' then Answer := TJSONObject.Create(['ok',True])
      else if Cmd='state' then begin
        Answer := TJSONObject.Create(['ok',True]);
        if FileExists(Context.Config.StateFile) then Answer.Add('state',ReadObject(Context.Config.StateFile))
        else Answer.Add('state',TJSONNull.Create);
      end else Answer := CommandResult(Context,Cmd,Params);
      if not Answer.Booleans['ok'] then Resp.Code := 400;
      Resp.Content := Answer.AsJSON;
    except on E: Exception do begin
      if Resp.Code<400 then Resp.Code := 400;
      Answer.Free; Answer := TJSONObject.Create(['ok',False]);
      Answer.Add('error',TJSONObject.Create(['code','BAD_REQUEST','message',E.Message]));
      Resp.Content := Answer.AsJSON;
    end; end;
  finally Params.Free; Answer.Free; end;
end;

function Serve(var C: TCommandContext): TJSONObject;
var Line,Transport,TokenPath: String; Reply: TJSONObject; Server: TLocalServer;
  Service: TBridgeHTTP; Lines: TStringList; Id: TGuid;
begin
  Transport := Opt(C,'transport','stdio');
  if Transport='stdio' then begin
    while not EOF(Input) do begin
      ReadLn(Line);
      if Copy(Line,1,3)=#$ef#$bb#$bf then Delete(Line,1,3);
      Reply := RPC(C,Line);
      try WriteLn(Reply.AsJSON); Flush(Output); finally Reply.Free; end;
    end;
  end else if Transport='http' then begin
    if Opt(C,'host','127.0.0.1')<>'127.0.0.1' then Invalid('HTTP host must be 127.0.0.1');
    TokenPath := Opt(C,'token-file',IncludeTrailingPathDelimiter(C.Config.OutputDir)+'http.token');
    if Flag(C,'generate-token') and not FileExists(TokenPath) then begin
      CreateGUID(Id); AtomicWriteFile(TokenPath,GUIDToString(Id));
    end;
    if not FileExists(TokenPath) then Invalid('Supply --token-file or --generate-token');
    Service := TBridgeHTTP.Create;
    Server := TLocalServer.Create(nil);
    try
      Lines := TStringList.Create;
      try Lines.LoadFromFile(TokenPath); Service.Token := Trim(Lines.Text); finally Lines.Free; end;
      if Service.Token='' then Invalid('Empty HTTP token');
      Service.Context := C; Server.Address := '127.0.0.1';
      Server.Port := Number(C,'port',8765,1,65535);
      Server.OnRequest := @Service.Request; Server.Active := True;
    finally Server.Free; Service.Free; end;
  end else Invalid('Unknown transport: '+Transport);
  Result := TJSONObject.Create;
end;

initialization
  RegisterCommand('serve',@Serve);
end.
