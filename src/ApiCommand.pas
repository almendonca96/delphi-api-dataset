unit ApiCommand;

{ ---------------------------------------------------------------------------
  TApiCommand: escrita na API no mesmo estilo do TADQuery.ExecSQL.

    Antes (banco local)                     Depois (API)
    ------------------------------------    ------------------------------------
    Qry.SQL.Add('INSERT INTO PESSOAS ...')  Cmd.Resource := 'api/pessoas';
    Qry.ParamByName('NOME').AsString := ..  Cmd.ParamByName('nome').AsString := ..
    Qry.ExecSQL;                            Cmd.Execute;

  Como os parâmetros são usados:
    - ":nome" dentro de Resource é trocado pelo valor do parâmetro
      (ex.: 'api/clientes/:id' -> 'api/clientes/10');
    - os demais parâmetros viram o corpo JSON (POST/PUT/PATCH),
      ou a query string (DELETE).

  O tipo do parâmetro define o tipo no JSON: AsString -> texto,
  AsInteger/AsFloat/AsCurrency -> número, AsBoolean -> true/false,
  AsDateTime -> texto ISO 8601, Clear -> null.

  ParamByName cria o parâmetro se ele não existir, então não é preciso
  declará-los antes (mas também podem ser criados no Object Inspector).
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Classes, DB, ApiClient;

type
  TApiMethod = (amPost, amPut, amPatch, amDelete);

  TApiCommand = class(TComponent)
  private
    FApiClient: TApiClient;
    FMethod: TApiMethod;
    FResource: string;
    FParams: TParams;
    FResponseText: string;
    procedure SetApiClient(AValue: TApiClient);
    procedure SetParams(AValue: TParams);
    function MethodName: string;
    function BuildResource(AUsedParams: TStrings): string;
    function BuildBody(AUsedParams: TStrings): string;
    procedure BuildQuery(AUsedParams, AQuery: TStrings);
  protected
    procedure Notification(AComponent: TComponent; Operation: TOperation); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    { Devolve o parâmetro; cria se ainda não existir. }
    function ParamByName(const AName: string): TParam;
    { Remove todos os parâmetros (para reaproveitar o componente). }
    procedure ClearParams;

    { Envia a requisição. Devolve o corpo da resposta (também em ResponseText).
      Lança EApiError para HTTP >= 400 e EApiConnectionError para falhas de rede. }
    function Execute: string;
    { Sinônimo de Execute, para facilitar a migração de código com TADQuery. }
    procedure ExecSQL;

    { Corpo da última resposta (ex.: o registro criado, com o id). }
    property ResponseText: string read FResponseText;
  published
    property ApiClient: TApiClient read FApiClient write SetApiClient;
    property Method: TApiMethod read FMethod write FMethod default amPost;
    { Caminho relativo a ApiClient.BaseUrl. Aceita ":param". Ex.: 'api/clientes/:id'. }
    property Resource: string read FResource write FResource;
    property Params: TParams read FParams write SetParams;
  end;

implementation

uses
  ApiJson, ApiJsonDataSet, ApiCompat;

{ --- Conversão de TParam --------------------------------------------------- }

function IsNumericType(ADataType: TFieldType): Boolean;
begin
  case ADataType of
    ftSmallint, ftInteger, ftWord, ftLargeint, ftAutoInc,
    ftFloat, ftCurrency, ftBCD, ftFMTBcd:
      Result := True;
{$IFDEF UNICODE}
    ftShortint, ftByte, ftLongWord, ftExtended:
      Result := True;
{$ENDIF}
  else
    Result := False;
  end;
end;

{ Valor "cru" (sem aspas), com '.' como separador decimal e datas ISO. }
function ParamToText(AParam: TParam): string;
begin
  case AParam.DataType of
    ftBoolean:
      if AParam.AsBoolean then
        Result := 'true'
      else
        Result := 'false';
    ftDate, ftTime, ftDateTime, ftTimeStamp:
      Result := ApiDateTimeToIso(AParam.AsDateTime);
  else
    if IsNumericType(AParam.DataType) then
      Result := StringReplace(AParam.AsString, ApiDecimalSeparator, '.', [])
    else
      Result := AParam.AsString;
  end;
end;

function ParamToJsonValue(AParam: TParam): string;
begin
  if AParam.IsNull then
    Result := 'null'
  else if (AParam.DataType = ftBoolean) or IsNumericType(AParam.DataType) then
    Result := ParamToText(AParam)
  else
    Result := ApiJsonQuote(ParamToText(AParam));
end;

function IsIdentChar(AChar: Char; AFirst: Boolean): Boolean;
begin
  case AChar of
    'A'..'Z', 'a'..'z', '_': Result := True;
    '0'..'9': Result := not AFirst;
  else
    Result := False;
  end;
end;

{ --- TApiCommand ----------------------------------------------------------- }

constructor TApiCommand.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FParams := TParams.Create(Self);
  FMethod := amPost;
end;

destructor TApiCommand.Destroy;
begin
  FParams.Free;
  inherited Destroy;
end;

procedure TApiCommand.SetApiClient(AValue: TApiClient);
begin
  if FApiClient = AValue then
    Exit;
  if FApiClient <> nil then
    FApiClient.RemoveFreeNotification(Self);
  FApiClient := AValue;
  if FApiClient <> nil then
    FApiClient.FreeNotification(Self);
end;

procedure TApiCommand.SetParams(AValue: TParams);
begin
  FParams.Assign(AValue);
end;

procedure TApiCommand.Notification(AComponent: TComponent; Operation: TOperation);
begin
  inherited Notification(AComponent, Operation);
  if (Operation = opRemove) and (AComponent = FApiClient) then
    FApiClient := nil;
end;

function TApiCommand.ParamByName(const AName: string): TParam;
begin
  Result := FParams.FindParam(AName);
  if Result = nil then
    Result := FParams.CreateParam(ftUnknown, AName, ptInput);
end;

procedure TApiCommand.ClearParams;
begin
  FParams.Clear;
end;

function TApiCommand.MethodName: string;
begin
  case FMethod of
    amPut: Result := 'PUT';
    amPatch: Result := 'PATCH';
    amDelete: Result := 'DELETE';
  else
    Result := 'POST';
  end;
end;

function TApiCommand.BuildResource(AUsedParams: TStrings): string;
var
  I, LStart: Integer;
  LName: string;
  LParam: TParam;
begin
  Result := '';
  I := 1;
  while I <= Length(FResource) do
  begin
    if (FResource[I] = ':') and (I < Length(FResource)) and
       IsIdentChar(FResource[I + 1], True) then
    begin
      LStart := I + 1;
      I := LStart;
      while (I <= Length(FResource)) and IsIdentChar(FResource[I], False) do
        Inc(I);
      LName := Copy(FResource, LStart, I - LStart);

      LParam := FParams.FindParam(LName);
      if (LParam = nil) or LParam.IsNull then
        raise EApiConfigError.CreateFmt('%s: o parâmetro "%s" usado em Resource não foi informado.',
          [Name, LName]);
      Result := Result + ApiUrlEncode(ParamToText(LParam));
      AUsedParams.Add(LName);
    end
    else
    begin
      Result := Result + FResource[I];
      Inc(I);
    end;
  end;
end;

function TApiCommand.BuildBody(AUsedParams: TStrings): string;
var
  I: Integer;
  LParam: TParam;
begin
  Result := '';
  for I := 0 to FParams.Count - 1 do
  begin
    LParam := FParams[I];
    if AUsedParams.IndexOf(LParam.Name) >= 0 then
      Continue;
    if Result <> '' then
      Result := Result + ',';
    Result := Result + ApiJsonQuote(LParam.Name) + ':' + ParamToJsonValue(LParam);
  end;
  Result := '{' + Result + '}';
end;

procedure TApiCommand.BuildQuery(AUsedParams, AQuery: TStrings);
var
  I: Integer;
  LParam: TParam;
begin
  for I := 0 to FParams.Count - 1 do
  begin
    LParam := FParams[I];
    if (AUsedParams.IndexOf(LParam.Name) < 0) and not LParam.IsNull then
      AQuery.Add(LParam.Name + '=' + ParamToText(LParam));
  end;
end;

function TApiCommand.Execute: string;
var
  LUsedParams, LQuery: TStringList;
  LResource, LBody: string;
begin
  if FApiClient = nil then
    raise EApiConfigError.CreateFmt('%s: a propriedade ApiClient não foi definida.', [Name]);
  if Trim(FResource) = '' then
    raise EApiConfigError.CreateFmt('%s: a propriedade Resource não foi definida.', [Name]);

  FResponseText := '';
  LUsedParams := TStringList.Create;
  LQuery := TStringList.Create;
  try
    LResource := BuildResource(LUsedParams);
    if FMethod = amDelete then
    begin
      BuildQuery(LUsedParams, LQuery);
      LBody := '';
    end
    else
      LBody := BuildBody(LUsedParams);

    FResponseText := FApiClient.Request(MethodName, LResource, LQuery, LBody);
  finally
    LQuery.Free;
    LUsedParams.Free;
  end;
  Result := FResponseText;
end;

procedure TApiCommand.ExecSQL;
begin
  Execute;
end;

end.
