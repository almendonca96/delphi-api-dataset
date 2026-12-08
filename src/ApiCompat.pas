unit ApiCompat;

{ ---------------------------------------------------------------------------
  Funções de compatibilidade entre versões do Delphi.

  Delphi 7 ........: string = AnsiString (code page do Windows)
  Delphi 2009+ ....: string = UnicodeString (UTF-16)

  Todo código que depende da versão do compilador fica isolado aqui,
  para que as demais units sejam idênticas em todas as versões.
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Variants;

{$IFNDEF UNICODE}
type
  { No Delphi 7 não existe RawByteString; AnsiString cumpre o mesmo papel
    (sequência de bytes sem conversão). }
  RawByteString = AnsiString;
{$ENDIF}

{ Converte texto do Delphi para bytes UTF-8 (formato usado nas APIs). }
function ApiUtf8Encode(const AText: string): RawByteString;

{ Converte bytes UTF-8 recebidos da API para texto do Delphi.
  No Delphi 7, caracteres que não existem na code page do Windows viram '?'. }
function ApiUtf8Decode(const ABytes: RawByteString): string;

function ApiWideCharToStr(AChar: WideChar): string;

{ Separador decimal configurado no Windows (',' no Brasil). }
function ApiDecimalSeparator: Char;

{ Conversões entre bytes e o array de bytes (OleVariant) usado pelo WinHttp. }
function ApiBytesToVariant(const ABytes: RawByteString): OleVariant;
function ApiVariantToBytes(const AValue: OleVariant): RawByteString;

implementation

const
  Utf8Bom = #$EF#$BB#$BF;

function ApiUtf8Encode(const AText: string): RawByteString;
begin
  Result := UTF8Encode(AText);
end;

function ApiUtf8Decode(const ABytes: RawByteString): string;
var
  LBytes: RawByteString;
begin
  LBytes := ABytes;
  if Copy(LBytes, 1, 3) = Utf8Bom then
    LBytes := Copy(LBytes, 4, MaxInt);
{$IFDEF UNICODE}
  Result := UTF8ToString(LBytes);
{$ELSE}
  Result := UTF8Decode(LBytes);
{$ENDIF}
end;

function ApiWideCharToStr(AChar: WideChar): string;
var
  LWide: WideString;
begin
  LWide := AChar;
  Result := LWide;
end;

function ApiDecimalSeparator: Char;
begin
{$IF CompilerVersion >= 22.0}
  Result := FormatSettings.DecimalSeparator;
{$ELSE}
  Result := DecimalSeparator;
{$IFEND}
end;

function ApiBytesToVariant(const ABytes: RawByteString): OleVariant;
var
  LData: Pointer;
begin
  Result := VarArrayCreate([0, Length(ABytes) - 1], varByte);
  if Length(ABytes) = 0 then
    Exit;
  LData := VarArrayLock(Result);
  try
    Move(ABytes[1], LData^, Length(ABytes));
  finally
    VarArrayUnlock(Result);
  end;
end;

function ApiVariantToBytes(const AValue: OleVariant): RawByteString;
var
  LLength: Integer;
  LData: Pointer;
begin
  Result := '';
  if not VarIsArray(AValue) then
    Exit;
  LLength := VarArrayHighBound(AValue, 1) - VarArrayLowBound(AValue, 1) + 1;
  if LLength <= 0 then
    Exit;
  SetLength(Result, LLength);
  LData := VarArrayLock(AValue);
  try
    Move(LData^, Result[1], LLength);
  finally
    VarArrayUnlock(AValue);
  end;
end;

end.
