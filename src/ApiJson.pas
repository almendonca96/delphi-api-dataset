unit ApiJson;

{ ---------------------------------------------------------------------------
  Leitor/escritor JSON mínimo, sem dependências externas.

  Foi escrito do zero porque o Delphi 7 não tem System.JSON e porque o
  componente não deve obrigar ninguém a instalar outra biblioteca.

  Detalhe importante: números são guardados como TEXTO (exatamente como
  vieram da API). Assim valores como 1500.10 nunca passam por Double e
  não ganham "centavos fantasmas".
  --------------------------------------------------------------------------- }

interface

uses
  SysUtils, Classes;

type
  EApiJsonError = class(Exception);

  TApiJsonKind = (jkNull, jkBoolean, jkNumber, jkString, jkArray, jkObject);

  TApiJsonNode = class
  private
    FKind: TApiJsonKind;
    FValue: string;
    FItems: TList;        // filhos (itens do array ou valores do objeto)
    FNames: TStringList;  // nomes das propriedades (somente objetos)
    function GetCount: Integer;
    function GetItem(AIndex: Integer): TApiJsonNode;
    function GetName(AIndex: Integer): string;
  public
    constructor Create(AKind: TApiJsonKind; const AValue: string = '');
    destructor Destroy; override;

    procedure Add(ANode: TApiJsonNode);
    procedure AddPair(const AName: string; ANode: TApiJsonNode);

    { Procura uma propriedade (sem diferenciar maiúsculas). nil se não existir. }
    function Find(const AName: string): TApiJsonNode;
    { Procura por caminho separado por ponto. Ex.: 'result.items'. }
    function FindPath(const APath: string): TApiJsonNode;

    function IsNull: Boolean;
    function AsString: string;
    function AsBoolean: Boolean;
    function ToJson: string;

    property Kind: TApiJsonKind read FKind;
    property Value: string read FValue;
    property Count: Integer read GetCount;
    property Items[AIndex: Integer]: TApiJsonNode read GetItem; default;
    property Names[AIndex: Integer]: string read GetName;
  end;

{ Faz o parse do texto. Quem chama é dono do nó retornado (deve dar Free). }
function ApiParseJson(const AText: string): TApiJsonNode;

{ Gera uma string JSON entre aspas, com os escapes necessários. }
function ApiJsonQuote(const AText: string): string;

implementation

uses
  ApiCompat;

{ --- Parser (detalhe de implementação, não exposto) ------------------------ }

type
  TApiJsonParser = class
  private
    FText: string;
    FPos: Integer;
    FLen: Integer;
    procedure Error(const AMessage: string);
    procedure SkipWhitespace;
    function Peek: Char;
    procedure Expect(AChar: Char);
    procedure ExpectWord(const AWord: string);
    function ParseValue: TApiJsonNode;
    function ParseObject: TApiJsonNode;
    function ParseArray: TApiJsonNode;
    function ParseString: string;
    function ParseNumber: string;
  public
    constructor Create(const AText: string);
    function Parse: TApiJsonNode;
  end;

function IsWhitespace(AChar: Char): Boolean;
begin
  case AChar of
    ' ', #9, #10, #13: Result := True;
  else
    Result := False;
  end;
end;

function IsNumberChar(AChar: Char): Boolean;
begin
  case AChar of
    '0'..'9', '-', '+', '.', 'e', 'E': Result := True;
  else
    Result := False;
  end;
end;

constructor TApiJsonParser.Create(const AText: string);
begin
  inherited Create;
  FText := AText;
  FLen := Length(AText);
  FPos := 1;
end;

procedure TApiJsonParser.Error(const AMessage: string);
begin
  raise EApiJsonError.CreateFmt('JSON inválido na posição %d: %s', [FPos, AMessage]);
end;

procedure TApiJsonParser.SkipWhitespace;
begin
  while (FPos <= FLen) and IsWhitespace(FText[FPos]) do
    Inc(FPos);
end;

function TApiJsonParser.Peek: Char;
begin
  SkipWhitespace;
  if FPos > FLen then
    Result := #0
  else
    Result := FText[FPos];
end;

procedure TApiJsonParser.Expect(AChar: Char);
begin
  if Peek <> AChar then
    Error(Format('esperado "%s"', [AChar]));
  Inc(FPos);
end;

procedure TApiJsonParser.ExpectWord(const AWord: string);
begin
  if Copy(FText, FPos, Length(AWord)) <> AWord then
    Error(Format('esperado "%s"', [AWord]));
  Inc(FPos, Length(AWord));
end;

function TApiJsonParser.Parse: TApiJsonNode;
begin
  Result := ParseValue;
  if Peek <> #0 then
  begin
    Result.Free;
    Error('conteúdo inesperado após o fim do JSON');
  end;
end;

function TApiJsonParser.ParseValue: TApiJsonNode;
begin
  Result := nil;
  case Peek of
    '{': Result := ParseObject;
    '[': Result := ParseArray;
    '"': Result := TApiJsonNode.Create(jkString, ParseString);
    't':
      begin
        ExpectWord('true');
        Result := TApiJsonNode.Create(jkBoolean, 'true');
      end;
    'f':
      begin
        ExpectWord('false');
        Result := TApiJsonNode.Create(jkBoolean, 'false');
      end;
    'n':
      begin
        ExpectWord('null');
        Result := TApiJsonNode.Create(jkNull);
      end;
    '-', '0'..'9':
      Result := TApiJsonNode.Create(jkNumber, ParseNumber);
  else
    Error('valor inesperado');
  end;
end;

function TApiJsonParser.ParseObject: TApiJsonNode;
var
  LName: string;
begin
  Expect('{');
  Result := TApiJsonNode.Create(jkObject);
  try
    if Peek = '}' then
    begin
      Inc(FPos);
      Exit;
    end;
    repeat
      if Peek <> '"' then
        Error('esperado o nome de uma propriedade');
      LName := ParseString;
      Expect(':');
      Result.AddPair(LName, ParseValue);
      case Peek of
        ',': Inc(FPos);
        '}':
          begin
            Inc(FPos);
            Break;
          end;
      else
        Error('esperado "," ou "}"');
      end;
    until False;
  except
    Result.Free;
    raise;
  end;
end;

function TApiJsonParser.ParseArray: TApiJsonNode;
begin
  Expect('[');
  Result := TApiJsonNode.Create(jkArray);
  try
    if Peek = ']' then
    begin
      Inc(FPos);
      Exit;
    end;
    repeat
      Result.Add(ParseValue);
      case Peek of
        ',': Inc(FPos);
        ']':
          begin
            Inc(FPos);
            Break;
          end;
      else
        Error('esperado "," ou "]"');
      end;
    until False;
  except
    Result.Free;
    raise;
  end;
end;

function TApiJsonParser.ParseString: string;
var
  LStart: Integer;
  LCode: Integer;
begin
  Result := '';
  Inc(FPos); // aspas de abertura
  LStart := FPos;
  while True do
  begin
    if FPos > FLen then
      Error('texto (string) não terminado');

    if FText[FPos] = '"' then
    begin
      Result := Result + Copy(FText, LStart, FPos - LStart);
      Inc(FPos);
      Exit;
    end;

    if FText[FPos] = '\' then
    begin
      Result := Result + Copy(FText, LStart, FPos - LStart);
      Inc(FPos);
      if FPos > FLen then
        Error('escape incompleto');
      case FText[FPos] of
        '"': Result := Result + '"';
        '\': Result := Result + '\';
        '/': Result := Result + '/';
        'b': Result := Result + #8;
        'f': Result := Result + #12;
        'n': Result := Result + #10;
        'r': Result := Result + #13;
        't': Result := Result + #9;
        'u':
          begin
            LCode := StrToIntDef('$' + Copy(FText, FPos + 1, 4), -1);
            if LCode < 0 then
              Error('escape \u inválido');
            Result := Result + ApiWideCharToStr(WideChar(LCode));
            Inc(FPos, 4);
          end;
      else
        Error('escape inválido');
      end;
      Inc(FPos);
      LStart := FPos;
    end
    else
      Inc(FPos);
  end;
end;

function TApiJsonParser.ParseNumber: string;
var
  LStart: Integer;
begin
  LStart := FPos;
  while (FPos <= FLen) and IsNumberChar(FText[FPos]) do
    Inc(FPos);
  Result := Copy(FText, LStart, FPos - LStart);
end;

{ --- TApiJsonNode ------------------------------------------------------------ }

constructor TApiJsonNode.Create(AKind: TApiJsonKind; const AValue: string);
begin
  inherited Create;
  FKind := AKind;
  FValue := AValue;
  if FKind in [jkArray, jkObject] then
    FItems := TList.Create;
  if FKind = jkObject then
    FNames := TStringList.Create;
end;

destructor TApiJsonNode.Destroy;
var
  I: Integer;
begin
  if FItems <> nil then
    for I := 0 to FItems.Count - 1 do
      TApiJsonNode(FItems[I]).Free;
  FItems.Free;
  FNames.Free;
  inherited Destroy;
end;

procedure TApiJsonNode.Add(ANode: TApiJsonNode);
begin
  if FKind <> jkArray then
    raise EApiJsonError.Create('Add só pode ser usado em arrays JSON.');
  FItems.Add(ANode);
end;

procedure TApiJsonNode.AddPair(const AName: string; ANode: TApiJsonNode);
begin
  if FKind <> jkObject then
    raise EApiJsonError.Create('AddPair só pode ser usado em objetos JSON.');
  FNames.Add(AName);
  FItems.Add(ANode);
end;

function TApiJsonNode.GetCount: Integer;
begin
  if FItems = nil then
    Result := 0
  else
    Result := FItems.Count;
end;

function TApiJsonNode.GetItem(AIndex: Integer): TApiJsonNode;
begin
  Result := TApiJsonNode(FItems[AIndex]);
end;

function TApiJsonNode.GetName(AIndex: Integer): string;
begin
  if FNames = nil then
    Result := ''
  else
    Result := FNames[AIndex];
end;

function TApiJsonNode.Find(const AName: string): TApiJsonNode;
var
  I: Integer;
begin
  Result := nil;
  if FKind <> jkObject then
    Exit;
  for I := 0 to FNames.Count - 1 do
    if SameText(FNames[I], AName) then
    begin
      Result := GetItem(I);
      Exit;
    end;
end;

function TApiJsonNode.FindPath(const APath: string): TApiJsonNode;
var
  LRest, LPart: string;
  LDot: Integer;
begin
  Result := Self;
  LRest := APath;
  while (Result <> nil) and (LRest <> '') do
  begin
    LDot := Pos('.', LRest);
    if LDot = 0 then
    begin
      LPart := LRest;
      LRest := '';
    end
    else
    begin
      LPart := Copy(LRest, 1, LDot - 1);
      LRest := Copy(LRest, LDot + 1, MaxInt);
    end;
    Result := Result.Find(LPart);
  end;
end;

function TApiJsonNode.IsNull: Boolean;
begin
  Result := FKind = jkNull;
end;

function TApiJsonNode.AsString: string;
begin
  case FKind of
    jkNull: Result := '';
    jkArray, jkObject: Result := ToJson;
  else
    Result := FValue;
  end;
end;

function TApiJsonNode.AsBoolean: Boolean;
begin
  case FKind of
    jkBoolean: Result := FValue = 'true';
    jkNumber: Result := (FValue <> '0') and (FValue <> '');
    jkString: Result := SameText(FValue, 'true') or (FValue = '1');
  else
    Result := False;
  end;
end;

function TApiJsonNode.ToJson: string;
var
  I: Integer;
begin
  case FKind of
    jkNull: Result := 'null';
    jkBoolean, jkNumber: Result := FValue;
    jkString: Result := ApiJsonQuote(FValue);
    jkArray:
      begin
        Result := '[';
        for I := 0 to Count - 1 do
        begin
          if I > 0 then
            Result := Result + ',';
          Result := Result + GetItem(I).ToJson;
        end;
        Result := Result + ']';
      end;
    jkObject:
      begin
        Result := '{';
        for I := 0 to Count - 1 do
        begin
          if I > 0 then
            Result := Result + ',';
          Result := Result + ApiJsonQuote(FNames[I]) + ':' + GetItem(I).ToJson;
        end;
        Result := Result + '}';
      end;
  end;
end;

{ --- Funções públicas ---------------------------------------------------------- }

function ApiParseJson(const AText: string): TApiJsonNode;
var
  LParser: TApiJsonParser;
begin
  LParser := TApiJsonParser.Create(AText);
  try
    Result := LParser.Parse;
  finally
    LParser.Free;
  end;
end;

function ApiJsonQuote(const AText: string): string;
var
  I: Integer;
  LChar: Char;
begin
  Result := '"';
  for I := 1 to Length(AText) do
  begin
    LChar := AText[I];
    case LChar of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #8: Result := Result + '\b';
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #12: Result := Result + '\f';
      #13: Result := Result + '\r';
    else
      if Ord(LChar) < 32 then
        Result := Result + '\u' + IntToHex(Ord(LChar), 4)
      else
        Result := Result + LChar;
    end;
  end;
  Result := Result + '"';
end;

end.
