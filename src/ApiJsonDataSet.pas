unit ApiJsonDataSet;

// ---------------------------------------------------------------------------
//  Conversão entre JSON e TClientDataSet.
//
//  Ordem de prioridade para definir os campos do DataSet:
//    1. Campos persistentes criados pelo desenvolvedor (Fields Editor);
//    2. Metadados enviados pela API (ex.: "fields": [{"name":"id","type":"integer"}
//    3. Inferência a partir dos próprios dados (percorre todos os registros).
//
//  Tipos aceitos nos metadados:
//    string | integer | largeint | decimal | boolean | datetime | date | memo
//  ---------------------------------------------------------------------------

interface

uses
  SysUtils, Classes, DB, DBClient, ApiJson;

type
  TApiJsonToDataSet = class
  public
    { Recria a estrutura de ADataSet e preenche com os registros de ARows. }
    class procedure Fill(ARows, AFieldsMeta: TApiJsonNode; ATemplate: TFields;
      ADataSet: TClientDataSet);

    { Gera um objeto JSON com o registro atual. AFieldNames (opcional) é uma
      lista separada por ';' para limitar os campos. Útil para POST/PUT. }
    class function RecordToJson(ADataSet: TDataSet; const AFieldNames: string = ''): string;
  end;

function ApiIsIsoDateTime(const AText: string): Boolean;
function ApiIsoToDateTime(const AText: string): TDateTime;
function ApiDateTimeToIso(AValue: TDateTime): string;

implementation

uses
  ApiCompat;

const
  MaxStringSize = 4000;    // acima disso o campo vira Memo
  UnknownStringSize = 50;  // coluna em que todos os valores vieram null
  DecimalPrecision = 24;
  MaxDecimalScale = 8;

type
  TApiColumnKind = (ckUnknown, ckBoolean, ckInteger, ckLargeInt, ckDecimal,
    ckDateTime, ckString, ckMemo);

  TApiColumnInfo = record
    Name: string;
    Kind: TApiColumnKind;
    MaxLength: Integer;
    MaxScale: Integer;
  end;

  TApiColumnInfoArray = array of TApiColumnInfo;

{ --- Datas ISO 8601 --------------------------------------------------------- }

function IsDigitAt(const AText: string; AIndex: Integer): Boolean;
begin
  Result := (AIndex <= Length(AText)) and (AText[AIndex] >= '0') and (AText[AIndex] <= '9');
end;

function ApiIsIsoDateTime(const AText: string): Boolean;
begin
  Result := (Length(AText) >= 10)
    and IsDigitAt(AText, 1) and IsDigitAt(AText, 2) and IsDigitAt(AText, 3) and IsDigitAt(AText, 4)
    and (AText[5] = '-') and IsDigitAt(AText, 6) and IsDigitAt(AText, 7)
    and (AText[8] = '-') and IsDigitAt(AText, 9) and IsDigitAt(AText, 10)
    and ((Length(AText) = 10) or (AText[11] = 'T') or (AText[11] = ' '));
end;

{ Aceita 'yyyy-mm-dd', 'yyyy-mm-ddThh:nn', 'yyyy-mm-ddThh:nn:ss[.zzz]'.
  O fuso horário (Z, -03:00) é ignorado: a data é usada como veio. }
function ApiIsoToDateTime(const AText: string): TDateTime;

  function Part(AStart, ALength: Integer): Word;
  begin
    Result := StrToIntDef(Copy(AText, AStart, ALength), 0);
  end;

var
  LMilliseconds: Word;
begin
  if not ApiIsIsoDateTime(AText) then
    raise EConvertError.CreateFmt('Data em formato inválido: "%s"', [AText]);
  LMilliseconds := 0;
  if (Length(AText) >= 21) and (AText[20] = '.') then
    LMilliseconds := Part(21, 3);
  Result := EncodeDate(Part(1, 4), Part(6, 2), Part(9, 2)) +
    EncodeTime(Part(12, 2), Part(15, 2), Part(18, 2), LMilliseconds);
end;

function ApiDateTimeToIso(AValue: TDateTime): string;
begin
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', AValue);
end;

{ --- Inferência de colunas -------------------------------------------------- }

function DetectKind(ANode: TApiJsonNode; out ALength, AScale: Integer): TApiColumnKind;
var
  LValue: string;
  LDot: Integer;
  LInt: Int64;
begin
  ALength := Length(ANode.AsString);
  AScale := 0;
  case ANode.Kind of
    jkBoolean:
      Result := ckBoolean;
    jkNumber:
      begin
        LValue := ANode.Value;
        LDot := Pos('.', LValue);
        if (Pos('e', LValue) > 0) or (Pos('E', LValue) > 0) then
        begin
          Result := ckDecimal;
          AScale := MaxDecimalScale;
        end
        else if LDot > 0 then
        begin
          Result := ckDecimal;
          AScale := Length(LValue) - LDot;
        end
        else if TryStrToInt64(LValue, LInt) and (LInt >= -2147483647) and (LInt <= 2147483647) then
          Result := ckInteger
        else
          Result := ckLargeInt;
      end;
    jkString:
      if ApiIsIsoDateTime(ANode.Value) then
        Result := ckDateTime
      else
        Result := ckString;
    jkArray, jkObject:
      Result := ckMemo;
  else
    Result := ckUnknown; // null
  end;
end;

{ Quando a mesma coluna traz tipos diferentes em registros diferentes,
  escolhe o tipo mais "largo" que comporta todos os valores. }
function MergeKind(ACurrent, ANew: TApiColumnKind): TApiColumnKind;
const
  Numeric = [ckInteger, ckLargeInt, ckDecimal];
begin
  if ANew = ckUnknown then
    Result := ACurrent
  else if (ACurrent = ckUnknown) or (ACurrent = ANew) then
    Result := ANew
  else if (ACurrent in Numeric) and (ANew in Numeric) then
  begin
    if (ACurrent = ckDecimal) or (ANew = ckDecimal) then
      Result := ckDecimal
    else
      Result := ckLargeInt;
  end
  else if (ACurrent = ckMemo) or (ANew = ckMemo) then
    Result := ckMemo
  else
    Result := ckString;
end;

function IndexOfColumn(const AColumns: TApiColumnInfoArray; const AName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(AColumns) do
    if SameText(AColumns[I].Name, AName) then
    begin
      Result := I;
      Exit;
    end;
end;

function AddColumn(var AColumns: TApiColumnInfoArray; const AName: string): Integer;
begin
  Result := Length(AColumns);
  SetLength(AColumns, Result + 1);
  AColumns[Result].Name := AName;
  AColumns[Result].Kind := ckUnknown;
  AColumns[Result].MaxLength := 0;
  AColumns[Result].MaxScale := 0;
end;

procedure InferColumns(ARows: TApiJsonNode; var AColumns: TApiColumnInfoArray);
var
  LRowIndex, LFieldIndex, LColumn, LLength, LScale: Integer;
  LRow: TApiJsonNode;
  LKind: TApiColumnKind;
begin
  SetLength(AColumns, 0);
  for LRowIndex := 0 to ARows.Count - 1 do
  begin
    LRow := ARows[LRowIndex];
    if LRow.Kind <> jkObject then
      raise EApiJsonError.Create('Cada item da lista de registros deve ser um objeto JSON.');

    for LFieldIndex := 0 to LRow.Count - 1 do
    begin
      LColumn := IndexOfColumn(AColumns, LRow.Names[LFieldIndex]);
      if LColumn < 0 then
        LColumn := AddColumn(AColumns, LRow.Names[LFieldIndex]);

      LKind := DetectKind(LRow[LFieldIndex], LLength, LScale);
      AColumns[LColumn].Kind := MergeKind(AColumns[LColumn].Kind, LKind);
      if LLength > AColumns[LColumn].MaxLength then
        AColumns[LColumn].MaxLength := LLength;
      if LScale > AColumns[LColumn].MaxScale then
        AColumns[LColumn].MaxScale := LScale;
    end;
  end;
end;

{ --- Colunas a partir dos metadados da API ----------------------------------- }

function KindFromName(const ATypeName: string): TApiColumnKind;
var
  LType: string;
begin
  LType := LowerCase(Trim(ATypeName));
  if (LType = 'boolean') or (LType = 'bool') then
    Result := ckBoolean
  else if (LType = 'integer') or (LType = 'int') then
    Result := ckInteger
  else if (LType = 'largeint') or (LType = 'long') or (LType = 'int64') then
    Result := ckLargeInt
  else if (LType = 'decimal') or (LType = 'number') or (LType = 'currency') or
          (LType = 'float') or (LType = 'double') then
    Result := ckDecimal
  else if (LType = 'datetime') or (LType = 'date') then
    Result := ckDateTime
  else if (LType = 'memo') or (LType = 'text') or (LType = 'json') then
    Result := ckMemo
  else
    Result := ckString;
end;

function IntProperty(ANode: TApiJsonNode; const AName: string; ADefault: Integer): Integer;
var
  LValue: TApiJsonNode;
begin
  LValue := ANode.Find(AName);
  if LValue = nil then
    Result := ADefault
  else
    Result := StrToIntDef(LValue.AsString, ADefault);
end;

procedure ColumnsFromMeta(AMeta: TApiJsonNode; var AColumns: TApiColumnInfoArray);
var
  I, LColumn: Integer;
  LItem, LName, LType: TApiJsonNode;
begin
  SetLength(AColumns, 0);
  for I := 0 to AMeta.Count - 1 do
  begin
    LItem := AMeta[I];
    LName := LItem.Find('name');
    if (LName = nil) or (LName.AsString = '') then
      Continue;
    LColumn := AddColumn(AColumns, LName.AsString);
    LType := LItem.Find('type');
    if LType <> nil then
      AColumns[LColumn].Kind := KindFromName(LType.AsString)
    else
      AColumns[LColumn].Kind := ckString;
    AColumns[LColumn].MaxLength := IntProperty(LItem, 'size', 0);
    AColumns[LColumn].MaxScale := IntProperty(LItem, 'scale', 2);
  end;
end;

{ --- Criação dos FieldDefs ------------------------------------------------- }

function StringFieldType: TFieldType;
begin
{$IFDEF UNICODE}
  Result := ftWideString;
{$ELSE}
  Result := ftString;
{$ENDIF}
end;

function MemoFieldType: TFieldType;
begin
{$IFDEF UNICODE}
  Result := ftWideMemo;
{$ELSE}
  Result := ftMemo;
{$ENDIF}
end;

procedure AddFieldDefFromColumn(ADefs: TFieldDefs; const AColumn: TApiColumnInfo);
var
  LDef: TFieldDef;
  LSize: Integer;
begin
  LDef := ADefs.AddFieldDef;
  LDef.Name := AColumn.Name;
  case AColumn.Kind of
    ckBoolean: LDef.DataType := ftBoolean;
    ckInteger: LDef.DataType := ftInteger;
    ckLargeInt: LDef.DataType := ftLargeint;
    ckDateTime: LDef.DataType := ftDateTime;
    ckMemo: LDef.DataType := MemoFieldType;
    ckDecimal:
      begin
        LDef.DataType := ftFMTBcd;
        LDef.Precision := DecimalPrecision;
        LSize := AColumn.MaxScale;
        if LSize < 2 then
          LSize := 2;
        if LSize > MaxDecimalScale then
          LSize := MaxDecimalScale;
        LDef.Size := LSize;
      end;
  else
    // ckString e ckUnknown
    LSize := AColumn.MaxLength;
    if AColumn.Kind = ckUnknown then
      LSize := UnknownStringSize
    else if LSize < 1 then
      LSize := 1;
    if LSize > MaxStringSize then
      LDef.DataType := MemoFieldType
    else
    begin
      LDef.DataType := StringFieldType;
      LDef.Size := LSize;
    end;
  end;
end;

procedure AddFieldDefsFromTemplate(ADefs: TFieldDefs; ATemplate: TFields);
var
  I: Integer;
  LField: TField;
  LDef: TFieldDef;
begin
  for I := 0 to ATemplate.Count - 1 do
  begin
    LField := ATemplate[I];
    if LField.FieldKind <> fkData then
      Continue;
    LDef := ADefs.AddFieldDef;
    LDef.Name := LField.FieldName;
    LDef.DataType := LField.DataType;
    LDef.Size := LField.Size;
    if LField.DataType in [ftBCD, ftFMTBcd] then
      LDef.Precision := DecimalPrecision;
  end;
end;

{ --- Gravação dos valores ------------------------------------------------- }

function ToLocalDecimal(const AValue: string): string;
begin
  Result := StringReplace(AValue, '.', ApiDecimalSeparator, []);
end;

procedure WriteFieldValue(AField: TField; AValue: TApiJsonNode);
var
  LFloat: Double;
  LCode: Integer;
begin
  if (AValue = nil) or AValue.IsNull then
  begin
    AField.Clear;
    Exit;
  end;

  case AField.DataType of
    ftBoolean:
      AField.AsBoolean := AValue.AsBoolean;
    ftDate, ftTime, ftDateTime, ftTimeStamp:
      AField.AsDateTime := ApiIsoToDateTime(AValue.AsString);
    ftSmallint, ftInteger, ftWord, ftLargeint, ftFloat, ftCurrency, ftBCD, ftFMTBcd:
      if (Pos('e', AValue.AsString) > 0) or (Pos('E', AValue.AsString) > 0) then
      begin
        Val(AValue.AsString, LFloat, LCode); // Val sempre usa '.' como separador
        AField.AsFloat := LFloat;
      end
      else
        AField.AsString := ToLocalDecimal(AValue.AsString);
  else
    AField.AsString := AValue.AsString; // arrays/objetos viram texto JSON
  end;
end;

function FieldToJsonValue(AField: TField): string;
begin
  if AField.IsNull then
  begin
    Result := 'null';
    Exit;
  end;
  case AField.DataType of
    ftBoolean:
      if AField.AsBoolean then
        Result := 'true'
      else
        Result := 'false';
    ftDate, ftTime, ftDateTime, ftTimeStamp:
      Result := ApiJsonQuote(ApiDateTimeToIso(AField.AsDateTime));
    ftSmallint, ftInteger, ftWord, ftLargeint, ftAutoInc, ftFloat, ftCurrency, ftBCD, ftFMTBcd:
      Result := StringReplace(AField.AsString, ApiDecimalSeparator, '.', []);
  else
    Result := ApiJsonQuote(AField.AsString);
  end;
end;

{ --- TApiJsonToDataSet ----------------------------------------------------- }

class procedure TApiJsonToDataSet.Fill(ARows, AFieldsMeta: TApiJsonNode;
  ATemplate: TFields; ADataSet: TClientDataSet);
var
  LColumns: TApiColumnInfoArray;
  I, LRowIndex: Integer;
  LRow: TApiJsonNode;
begin
  if (ARows = nil) or (ARows.Kind <> jkArray) then
    raise EApiJsonError.Create('A resposta da API não contém uma lista (array JSON) de registros.');

  ADataSet.Close;
  ADataSet.FieldDefs.Clear;
  ADataSet.Fields.Clear;

  // 1. Campos persistentes
  if ATemplate <> nil then
    AddFieldDefsFromTemplate(ADataSet.FieldDefs, ATemplate);

  // 2. Metadados da API  /  3. Inferência
  if ADataSet.FieldDefs.Count = 0 then
  begin
    if (AFieldsMeta <> nil) and (AFieldsMeta.Kind = jkArray) and (AFieldsMeta.Count > 0) then
      ColumnsFromMeta(AFieldsMeta, LColumns)
    else
      InferColumns(ARows, LColumns);
    for I := 0 to High(LColumns) do
      AddFieldDefFromColumn(ADataSet.FieldDefs, LColumns[I]);
  end;

  { Lista vazia e sem metadados: não há como saber a estrutura.
    Cria um campo técnico só para o DataSet poder abrir vazio.
    Recomendação: a API sempre enviar "fields" ou usar campos persistentes. }
  if ADataSet.FieldDefs.Count = 0 then
    ADataSet.FieldDefs.Add('_empty', ftInteger, 0, False);

  ADataSet.CreateDataSet;
  ADataSet.LogChanges := False;
  ADataSet.DisableControls;
  try
    for LRowIndex := 0 to ARows.Count - 1 do
    begin
      LRow := ARows[LRowIndex];
      ADataSet.Append;
      for I := 0 to ADataSet.FieldCount - 1 do
        WriteFieldValue(ADataSet.Fields[I], LRow.Find(ADataSet.Fields[I].FieldName));
      ADataSet.Post;
    end;
    ADataSet.First;
  finally
    ADataSet.EnableControls;
  end;
end;

class function TApiJsonToDataSet.RecordToJson(ADataSet: TDataSet;
  const AFieldNames: string): string;
var
  LNames: TStringList;
  I: Integer;
  LField: TField;
begin
  Result := '';
  LNames := TStringList.Create;
  try
    LNames.Delimiter := ';';
    LNames.DelimitedText := AFieldNames;
    for I := 0 to ADataSet.FieldCount - 1 do
    begin
      LField := ADataSet.Fields[I];
      if (LField.FieldKind <> fkData) or
         ((LNames.Count > 0) and (LNames.IndexOf(LField.FieldName) < 0)) then
        Continue;
      if Result <> '' then
        Result := Result + ',';
      Result := Result + ApiJsonQuote(LField.FieldName) + ':' + FieldToJsonValue(LField);
    end;
  finally
    LNames.Free;
  end;
  Result := '{' + Result + '}';
end;

end.
