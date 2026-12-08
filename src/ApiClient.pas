unit ApiClient;

{ ---------------------------------------------------------------------------
  TApiClient: concentra TUDO que é comum às chamadas à API:
    - URL base, token, cabeçalhos e timeout;
    - montagem da URL com parâmetros (query string);
    - transformação de respostas de erro em exceções (EApiError);
    - eventos para log e para customizar a requisição.

  Normalmente existe um único TApiClient por sistema (ex.: num DataModule),
  compartilhado por todos os TApiDataSet.
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Classes, ApiHttp, ApiJson;

type
  EApiConfigError = class(Exception);

  { Erro devolvido pela API (HTTP 4xx/5xx).
    Se o corpo seguir o formato {"code": "...", "message": "..."}
//    ErrorCode e Message são preenchidos com esses valores. }
  EApiError = class(Exception)
  private
    FStatusCode: Integer;
    FErrorCode: string;
    FResponseBody: string;
  public
    constructor CreateFromResponse(const AMethod, AUrl: string;
      const AResponse: TApiHttpResponse);
    property StatusCode: Integer read FStatusCode;
    property ErrorCode: string read FErrorCode;
    property ResponseBody: string read FResponseBody;
  end;

  TApiBeforeRequestEvent = procedure(Sender: TObject; const AMethod, AUrl: string;
    AHeaders: TStrings) of object;

  TApiLogEvent = procedure(Sender: TObject; const AMethod, AUrl: string;
    AStatusCode: Integer; AElapsedMs: Cardinal) of object;

  TApiClient = class(TComponent)
  private
    FBaseUrl: string;
    FToken: string;
    FTimeoutMs: Integer;
    FHeaders: TStrings;
    FTransport: IApiHttpTransport;
    FOnBeforeRequest: TApiBeforeRequestEvent;
    FOnLog: TApiLogEvent;
    procedure SetHeaders(AValue: TStrings);
    function GetTransport: IApiHttpTransport;
    function BuildUrl(const AResource: string; AParams: TStrings): string;
    function BuildHeaders(const ABody: string): TStrings;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    { Executa qualquer verbo HTTP. Retorna o corpo da resposta como texto.
      Lança EApiError para HTTP >= 400 e EApiConnectionError para falhas de rede. }
    function Request(const AMethod, AResource: string; AParams: TStrings;
      const ABody: string): string;

    function Get(const AResource: string; AParams: TStrings = nil): string;
    { Igual ao Get, mas já devolve o JSON interpretado. Quem chama dá Free. }
    function GetJson(const AResource: string; AParams: TStrings = nil): TApiJsonNode;
    function Post(const AResource, AJsonBody: string): string;
    function Put(const AResource, AJsonBody: string): string;
    function Delete(const AResource: string): string;

    { Token "Bearer". Fica fora do Object Inspector de propósito,
      para não ser gravado no .dfm. }
    property Token: string read FToken write FToken;
    { Permite trocar o transporte (ex.: um "fake" em testes). }
    property Transport: IApiHttpTransport read GetTransport write FTransport;
  published
    property BaseUrl: string read FBaseUrl write FBaseUrl;
    property TimeoutMs: Integer read FTimeoutMs write FTimeoutMs default 30000;
    { Cabeçalhos extras no formato Nome=Valor. }
    property Headers: TStrings read FHeaders write SetHeaders;
    property OnBeforeRequest: TApiBeforeRequestEvent read FOnBeforeRequest write FOnBeforeRequest;
    property OnLog: TApiLogEvent read FOnLog write FOnLog;
  end;

{ Codifica texto para uso em URL (UTF-8 + %XX). }
function ApiUrlEncode(const AText: string): string;

implementation

uses
  Windows, ApiCompat;

function ApiUrlEncode(const AText: string): string;
const
  HexDigits = '0123456789ABCDEF';
var
  LBytes: RawByteString;
  I: Integer;
  LByte: Byte;
begin
  Result := '';
  LBytes := ApiUtf8Encode(AText);
  for I := 1 to Length(LBytes) do
  begin
    LByte := Ord(LBytes[I]);
    if LByte in [Ord('A')..Ord('Z'), Ord('a')..Ord('z'), Ord('0')..Ord('9'),
                 Ord('-'), Ord('_'), Ord('.'), Ord('~')] then
      Result := Result + Char(LByte)
    else
      Result := Result + '%' + HexDigits[(LByte shr 4) + 1] + HexDigits[(LByte and $0F) + 1];
  end;
end;

{ --- EApiError ----------------------------------------------------------------- }

constructor EApiError.CreateFromResponse(const AMethod, AUrl: string;
  const AResponse: TApiHttpResponse);
var
  LJson, LNode: TApiJsonNode;
  LMessage: string;
begin
  FStatusCode := AResponse.StatusCode;
  FResponseBody := AResponse.Body;
  LMessage := '';
  try
    LJson := ApiParseJson(AResponse.Body);
    try
      LNode := LJson.Find('code');
      if LNode <> nil then
        FErrorCode := LNode.AsString;
      LNode := LJson.Find('message');
      if LNode <> nil then
        LMessage := LNode.AsString;
    finally
      LJson.Free;
    end;
  except
    on EApiJsonError do
      ; // o corpo do erro não é JSON; usa o texto bruto abaixo
  end;
  if LMessage = '' then
    LMessage := Copy(AResponse.Body, 1, 300);
  inherited CreateFmt('Erro HTTP %d em %s %s'#13#10'%s',
    [AResponse.StatusCode, AMethod, AUrl, LMessage]);
end;

{ --- TApiClient ---------------------------------------------------------------- }

constructor TApiClient.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FHeaders := TStringList.Create;
  FTimeoutMs := 30000;
end;

destructor TApiClient.Destroy;
begin
  FHeaders.Free;
  inherited Destroy;
end;

procedure TApiClient.SetHeaders(AValue: TStrings);
begin
  FHeaders.Assign(AValue);
end;

function TApiClient.GetTransport: IApiHttpTransport;
begin
  if FTransport = nil then
    FTransport := TApiWinHttpTransport.Create;
  Result := FTransport;
end;

function TApiClient.BuildUrl(const AResource: string; AParams: TStrings): string;
var
  LPath, LQuery: string;
  I: Integer;
begin
  if Trim(FBaseUrl) = '' then
    raise EApiConfigError.CreateFmt('%s: a propriedade BaseUrl não foi definida.', [Name]);

  Result := Trim(FBaseUrl);
  while (Result <> '') and (Result[Length(Result)] = '/') do
    SetLength(Result, Length(Result) - 1);

  LPath := AResource;
  while (LPath <> '') and (LPath[1] = '/') do
    LPath := Copy(LPath, 2, MaxInt);
  if LPath <> '' then
    Result := Result + '/' + LPath;

  LQuery := '';
  if AParams <> nil then
    for I := 0 to AParams.Count - 1 do
      if AParams.Names[I] <> '' then
      begin
        if LQuery <> '' then
          LQuery := LQuery + '&';
        LQuery := LQuery + ApiUrlEncode(AParams.Names[I]) + '=' +
          ApiUrlEncode(AParams.ValueFromIndex[I]);
      end;

  if LQuery <> '' then
    if Pos('?', Result) > 0 then
      Result := Result + '&' + LQuery
    else
      Result := Result + '?' + LQuery;
end;

function TApiClient.BuildHeaders(const ABody: string): TStrings;
begin
  Result := TStringList.Create;
  Result.Add('Accept=application/json');
  if ABody <> '' then
    Result.Add('Content-Type=application/json; charset=utf-8');
  if FToken <> '' then
    Result.Add('Authorization=Bearer ' + FToken);
  Result.AddStrings(FHeaders);
end;

function TApiClient.Request(const AMethod, AResource: string; AParams: TStrings;
  const ABody: string): string;
var
  LUrl: string;
  LHeaders: TStrings;
  LResponse: TApiHttpResponse;
  LStart: Cardinal;
begin
  LUrl := BuildUrl(AResource, AParams);
  LHeaders := BuildHeaders(ABody);
  try
    if Assigned(FOnBeforeRequest) then
      FOnBeforeRequest(Self, AMethod, LUrl, LHeaders);

    LStart := GetTickCount;
    LResponse := GetTransport.Execute(AMethod, LUrl, LHeaders, ABody, FTimeoutMs);

    if Assigned(FOnLog) then
      FOnLog(Self, AMethod, LUrl, LResponse.StatusCode, GetTickCount - LStart);
  finally
    LHeaders.Free;
  end;

  if LResponse.StatusCode >= 400 then
    raise EApiError.CreateFromResponse(AMethod, LUrl, LResponse);

  Result := LResponse.Body;
end;

function TApiClient.Get(const AResource: string; AParams: TStrings): string;
begin
  Result := Request('GET', AResource, AParams, '');
end;

function TApiClient.GetJson(const AResource: string; AParams: TStrings): TApiJsonNode;
begin
  Result := ApiParseJson(Get(AResource, AParams));
end;

function TApiClient.Post(const AResource, AJsonBody: string): string;
begin
  Result := Request('POST', AResource, nil, AJsonBody);
end;

function TApiClient.Put(const AResource, AJsonBody: string): string;
begin
  Result := Request('PUT', AResource, nil, AJsonBody);
end;

function TApiClient.Delete(const AResource: string): string;
begin
  Result := Request('DELETE', AResource, nil, '');
end;

end.
