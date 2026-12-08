unit ApiHttp;

{ ---------------------------------------------------------------------------
  Camada de transporte HTTP.

  O resto do componente conhece apenas a interface IApiHttpTransport
  (princípio da inversão de dependência). A implementação padrão usa o
  WinHttp do próprio Windows, que:
    - existe em qualquer Windows moderno (nada para instalar);
    - usa o TLS do sistema operacional (TLS 1.2/1.3), ao contrário do
      Indy 9 que acompanha o Delphi 7;
    - funciona igual do Delphi 7 ao Delphi 13.

  Para testes automatizados, basta criar uma classe "fake" que implemente
  IApiHttpTransport e atribuir em TApiClient.Transport.
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Classes;

type
  EApiConnectionError = class(Exception);

  TApiHttpResponse = record
    StatusCode: Integer;
    Body: string;
  end;

  IApiHttpTransport = interface
    ['{6F1C2B3A-8D4E-4F5A-9B7C-1E2D3F4A5B6C}']
    { AHeaders no formato Nome=Valor. ABody e o retorno já são texto do
      Delphi; a conversão para UTF-8 é responsabilidade do transporte. }
    function Execute(const AMethod, AUrl: string; AHeaders: TStrings;
      const ABody: string; ATimeoutMs: Integer): TApiHttpResponse;
  end;

  TApiWinHttpTransport = class(TInterfacedObject, IApiHttpTransport)
  public
    function Execute(const AMethod, AUrl: string; AHeaders: TStrings;
      const ABody: string; ATimeoutMs: Integer): TApiHttpResponse;
  end;

implementation

uses
  ComObj, Variants, ApiCompat;

{ Observação: em threads secundárias é preciso chamar CoInitialize antes
  de usar este transporte (exigência do COM, não do componente). }
function TApiWinHttpTransport.Execute(const AMethod, AUrl: string;
  AHeaders: TStrings; const ABody: string; ATimeoutMs: Integer): TApiHttpResponse;
var
  LRequest: OleVariant;
  I: Integer;
begin
  try
    LRequest := CreateOleObject('WinHttp.WinHttpRequest.5.1');
    LRequest.SetTimeouts(ATimeoutMs, ATimeoutMs, ATimeoutMs, ATimeoutMs);
    LRequest.Open(AMethod, AUrl, False);

    if AHeaders <> nil then
      for I := 0 to AHeaders.Count - 1 do
        LRequest.SetRequestHeader(AHeaders.Names[I], AHeaders.ValueFromIndex[I]);

    { O corpo é enviado como array de bytes UTF-8, e não como string,
      para não depender da conversão automática do WinHttp. }
    if ABody = '' then
      LRequest.Send(EmptyParam)
    else
      LRequest.Send(ApiBytesToVariant(ApiUtf8Encode(ABody)));

    Result.StatusCode := LRequest.Status;
    Result.Body := ApiUtf8Decode(ApiVariantToBytes(LRequest.ResponseBody));
  except
    on E: EOleException do
      raise EApiConnectionError.CreateFmt(
        'Não foi possível conectar em %s.'#13#10'%s', [AUrl, E.Message]);
  end;
end;

end.
