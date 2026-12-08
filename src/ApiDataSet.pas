unit ApiDataSet;

{ ---------------------------------------------------------------------------
  TApiDataSet: um TClientDataSet que busca os dados em uma API REST.

  Uso típico (muito parecido com uma query):

    Qry := TApiDataSet.Create(nil);
    try
      Qry.ApiClient := DM.Api;
      Qry.Resource := 'api/clientes';
      Qry.SetApiParam('cidade', 'Campinas');
      Qry.Open;
      while not Qry.Eof do ...
    finally
      Qry.Free;
    end;

  Como funciona por dentro:
    1. No Open, faz GET em ApiClient.BaseUrl + Resource + ApiParams;
    2. Converte o JSON para um TClientDataSet interno (FBuffer);
    3. Entrega os dados a si mesmo através de um TDataSetProvider local,
       que é o mecanismo padrão do TClientDataSet para receber dados.

  Leitura: via DataSet (grids, relatórios, lookups, filtros, índices).
  Escrita: via comandos explícitos (ApiClient.Post/Put/Delete), deixando
  validações e regras de negócio na API.
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Classes, DB, DBClient, Provider, ApiClient, ApiJson;

type
  TApiDataSet = class(TClientDataSet)
  private
    FApiClient: TApiClient;
    FResource: string;
    FApiParams: TStrings;
    FDataPath: string;
    FFieldsPath: string;
    FBuffer: TClientDataSet;
    FProvider: TDataSetProvider;
    procedure SetApiClient(AValue: TApiClient);
    procedure SetApiParams(AValue: TStrings);
    function IsApiMode: Boolean;
    procedure LoadBufferFromApi;
  protected
    procedure OpenCursor(InfoQuery: Boolean); override;
    procedure Notification(AComponent: TComponent; Operation: TOperation); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    { Define (ou remove, se AValue = '') um parâmetro da query string. }
    procedure SetApiParam(const AName, AValue: string);
    procedure ClearApiParams;
    { Fecha e abre novamente, buscando os dados atualizados na API. }
    procedure Reopen;
  published
    property ApiClient: TApiClient read FApiClient write SetApiClient;
    { Caminho do recurso, relativo a ApiClient.BaseUrl. Ex.: 'api/clientes'. }
    property Resource: string read FResource write FResource;
    { Parâmetros da query string, no formato Nome=Valor. }
    property ApiParams: TStrings read FApiParams write SetApiParams;
    { Onde está a lista de registros na resposta. Padrão: 'data'.
      Se a API devolver um array direto, ele é usado automaticamente. }
    property DataPath: string read FDataPath write FDataPath;
    { Onde estão os metadados dos campos (opcional). Padrão: 'fields'. }
    property FieldsPath: string read FFieldsPath write FFieldsPath;
  end;

implementation

uses
  ApiJsonDataSet;

constructor TApiDataSet.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FApiParams := TStringList.Create;
  FDataPath := 'data';
  FFieldsPath := 'fields';
  FBuffer := TClientDataSet.Create(nil);
  FProvider := TDataSetProvider.Create(nil);
  FProvider.DataSet := FBuffer;
end;

destructor TApiDataSet.Destroy;
begin
  Close;
  AppServer := nil;
  FProvider.Free;
  FBuffer.Free;
  FApiParams.Free;
  inherited Destroy;
end;

procedure TApiDataSet.SetApiClient(AValue: TApiClient);
begin
  if FApiClient = AValue then
    Exit;
  if FApiClient <> nil then
    FApiClient.RemoveFreeNotification(Self);
  FApiClient := AValue;
  if FApiClient <> nil then
    FApiClient.FreeNotification(Self);
end;

procedure TApiDataSet.SetApiParams(AValue: TStrings);
begin
  FApiParams.Assign(AValue);
end;

procedure TApiDataSet.Notification(AComponent: TComponent; Operation: TOperation);
begin
  inherited Notification(AComponent, Operation);
  if (Operation = opRemove) and (AComponent = FApiClient) then
    FApiClient := nil;
end;

procedure TApiDataSet.SetApiParam(const AName, AValue: string);
begin
  FApiParams.Values[AName] := AValue;
end;

procedure TApiDataSet.ClearApiParams;
begin
  FApiParams.Clear;
end;

procedure TApiDataSet.Reopen;
begin
  Close;
  Open;
end;

function TApiDataSet.IsApiMode: Boolean;
begin
  { Sem Resource, o componente se comporta como um TClientDataSet comum. }
  Result := FResource <> '';
end;

procedure TApiDataSet.LoadBufferFromApi;
var
  LRoot, LRows, LMeta: TApiJsonNode;
  LTemplate: TFields;
begin
  if FApiClient = nil then
    DatabaseErrorFmt('%s: a propriedade ApiClient não foi definida.', [Name]);

  LRoot := FApiClient.GetJson(FResource, FApiParams);
  try
    if (LRoot.Kind = jkArray) or (FDataPath = '') then
      LRows := LRoot
    else
      LRows := LRoot.FindPath(FDataPath);
    if LRows = nil then
      DatabaseErrorFmt('%s: a resposta de "%s" não contém o caminho "%s".',
        [Name, FResource, FDataPath]);

    LMeta := nil;
    if (FFieldsPath <> '') and (LRoot.Kind = jkObject) then
      LMeta := LRoot.FindPath(FFieldsPath);

    { Campos persistentes (Fields Editor) têm prioridade sobre a inferência. }
    if FieldCount > 0 then
      LTemplate := Fields
    else
      LTemplate := nil;

    TApiJsonToDataSet.Fill(LRows, LMeta, LTemplate, FBuffer);
  finally
    LRoot.Free;
  end;
end;

procedure TApiDataSet.OpenCursor(InfoQuery: Boolean);
begin
  if IsApiMode then
  begin
    LoadBufferFromApi;
    SetProvider(FProvider);
  end;

  inherited OpenCursor(InfoQuery);

  { Os dados já foram copiados para este DataSet; libera a memória do buffer. }
  if IsApiMode then
    FBuffer.Close;
end;

end.
