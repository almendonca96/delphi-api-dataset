# API DataSet para Delphi

Componente para consumir APIs REST como um `TDataSet` comum, pensado para
sistemas legados que estão migrando aos poucos para a web.

Funciona do **Delphi 7 ao Delphi 13**, sem dependências externas.

## Estrutura

```
src/
  ApiCompat.pas       Diferenças entre versões (AnsiString x UnicodeString)
  ApiJson.pas         Parser/gerador JSON próprio (D7 não tem System.JSON)
  ApiHttp.pas         Transporte HTTP (interface + implementação WinHttp)
  ApiClient.pas       TApiClient: URL base, token, headers, erros, log
  ApiJsonDataSet.pas  Conversão JSON <-> TClientDataSet
  ApiDataSet.pas      TApiDataSet: leitura (o "select" das telas)
  ApiCommand.pas      TApiCommand: escrita (o "insert/update/delete")
  ApiDataSetReg.pas   Registro na paleta da IDE
packages/D7, D13      Pacotes para instalar na IDE
```

Cada unit tem uma responsabilidade só, e o componente depende de
interfaces (`IApiHttpTransport`), não de implementações concretas.

## Instalando na IDE

Abra `packages/D7/ApiDataSet_D7.dpk` (ou `D13`) → Compile → Install.
Os componentes aparecem na paleta **API DataSet**.

Também dá para usar sem instalar: adicione as units de `src/` ao projeto e
crie os componentes em código. Para colocá-los no form (`.dfm`), como numa tela
com `TADQuery` → `TDataSource` → `TDBGrid`, o pacote precisa estar instalado.

No Delphi 13, se der erro de unit não encontrada (ex.: `ComObj`), confira em
*Project Options → Delphi Compiler → Unit scope names* se existem:
`System;System.Win;Winapi;Data;Datasnap;Vcl`.

## Uso

### Leitura

```pascal
// Antes (banco local)
Qry := TADQuery.Create(nil);
Qry.Connection := DM.Conexao;
Qry.SQL.Text := 'select * from clientes where cidade = :cidade';
Qry.ParamByName('cidade').AsString := 'Campinas';
Qry.Open;

// Depois (API)
Qry := TApiDataSet.Create(nil);
Qry.ApiClient := DM.Api;            // um TApiClient compartilhado
Qry.Resource := 'api/clientes';
Qry.SetApiParam('cidade', 'Campinas');
Qry.Open;
```

Depois do `Open` é um `TClientDataSet`: `Eof`, `FieldByName`, `Locate`,
filtros, índices, `TDataSource`, grids, QuickReport/FastReport, etc.

### Tabelas auxiliares em combos

Mesmo padrão de sempre: abre, percorre e adiciona no combo, guardando o id em
`Items.Objects`:

```pascal
Qry := TApiDataSet.Create(nil);
try
  Qry.ApiClient := DM.Api;
  Qry.Resource := 'api/cidades';      // antes: SELECT ID, NOME, UF FROM CIDADES
  Qry.Open;
  while not Qry.Eof do
  begin
    CbxCidade.Items.AddObject(Qry.FieldByName('nome').AsString,
      TObject(Qry.FieldByName('id').AsInteger));
    Qry.Next;
  end;
finally
  Qry.Free;
end;

// na gravação
Cmd.ParamByName('cidadeId').AsInteger :=
  Integer(CbxCidade.Items.Objects[CbxCidade.ItemIndex]);
```

### Escrita (`TApiCommand`)

Mesmo estilo do `ExecSQL`: `ParamByName` + `Execute` (ou `ExecSQL`, sinônimo).
Os parâmetros viram o corpo JSON; `:param` dentro de `Resource` vira parte da URL.

O verbo HTTP vem da propriedade `Method`: `amPost` (padrão, o INSERT),
`amPut` (UPDATE), `amPatch` (UPDATE parcial) ou `amDelete` (DELETE).

```pascal
// Antes (banco local)
Qry := InstanciarFDQuery(Database);
Qry.SQL.Add('INSERT INTO PESSOAS (NOME) VALUES (:NOME)');
Qry.ParamByName('NOME').AsString := edNome.Text;
Qry.ExecSQL;

// Depois (API)  ->  POST api/pessoas  {"nome":"..."}
Cmd := TApiCommand.Create(nil);
Cmd.ApiClient := DM.Api;
Cmd.Resource := 'api/pessoas';         // Method = amPost (padrão)
Cmd.ParamByName('nome').AsString := edNome.Text;
Cmd.Execute;
ShowMessage(Cmd.ResponseText);         // ex.: registro criado, com o id

// UPDATE  ->  PUT api/pessoas/10  {"nome":"..."}
Cmd.Method := amPut;
Cmd.Resource := 'api/pessoas/:id';
Cmd.ParamByName('id').AsInteger := 10;
Cmd.ParamByName('nome').AsString := edNome.Text;
Cmd.Execute;

// DELETE  ->  DELETE api/pessoas/10
Cmd.Method := amDelete;
Cmd.Resource := 'api/pessoas/:id';
Cmd.ParamByName('id').AsInteger := 10;
Cmd.Execute;
```

| Parâmetro                         | No JSON               |
|-----------------------------------|-----------------------|
| `AsString`                        | `"texto"`             |
| `AsInteger` / `AsFloat` / `AsCurrency` | `123` / `1500.5` (sempre com ponto) |
| `AsBoolean`                       | `true` / `false`      |
| `AsDateTime` / `AsDate`           | `"2025-01-31T10:00:00"` |
| `Clear`                           | `null`                |

`ParamByName` cria o parâmetro se ele não existir (não precisa declarar antes).
O `TApiCommand` também pode ficar no form, com `Params` editados no Object Inspector.
Para reaproveitar a mesma instância com outros campos, chame `ClearParams`.

Também dá para chamar o `TApiClient` direto, montando o JSON à mão:

```pascal
DM.Api.Put('api/clientes/10', TApiJsonToDataSet.RecordToJson(Qry, 'nome;cidade'));
```

Regras e validações ficam na API. `ApplyUpdates` não é usado de propósito.

### Erros

```pascal
try
  Qry.Open;
except
  on E: EApiError do            // HTTP 4xx/5xx
    ShowMessage(Format('%d - %s', [E.StatusCode, E.Message]));
  on E: EApiConnectionError do  // servidor fora, timeout, DNS
    ShowMessage(E.Message);
end;
```

### Autenticação e log

```pascal
DM.Api.BaseUrl := 'https://api.suaempresa.com.br';
DM.Api.Token := TokenObtidoNoLogin;   // envia "Authorization: Bearer ..."
DM.Api.OnLog := DM.ApiLog;            // método, URL, status e tempo
```

## Contrato esperado da API

A lista pode vir direto (`[...]`) ou dentro de um envelope:

```json
{
  "data":   [ { "id": 1, "nome": "João", "limiteCredito": 1500.50 } ],
  "fields": [ { "name": "id", "type": "integer" },
              { "name": "nome", "type": "string", "size": 100 },
              { "name": "limiteCredito", "type": "decimal", "scale": 2 } ],
  "page": 1, "pageSize": 50, "total": 1
}
```

Erros: `{ "code": "validation", "message": "O nome é obrigatório." }`

| JSON                       | Campo no Delphi            |
|----------------------------|----------------------------|
| número inteiro             | `ftInteger` / `ftLargeint` |
| número com casas decimais  | `ftFMTBcd` (sem erro de arredondamento) |
| `true` / `false`           | `ftBoolean`                |
| texto ISO `2025-01-31T10:00:00` | `ftDateTime`          |
| texto                      | `ftString` (D7) / `ftWideString` (D2009+) |
| objeto / array             | Memo com o JSON            |

Os campos são definidos, em ordem de prioridade, por: campos persistentes
(Fields Editor) → `fields` enviados pela API → inferência pelos dados.
`DataPath` e `FieldsPath` permitem outros formatos de envelope (ex.: `result.items`).

### O mesmo contrato no front-end

A API não é feita "para o Delphi". O front-end web usa as mesmas rotas:

```javascript
const resp = await fetch('/api/clientes?cidade=Campinas');
if (!resp.ok) {
  const erro = await resp.json();   // { code, message }
  alert(erro.message);
} else {
  const { data, total } = await resp.json();
  renderizarTabela(data);           // mesmo "data" que vira o DataSet no Delphi
}
```

## Limitações conhecidas

- **Delphi 7 e Unicode**: textos fora da code page do Windows (ex.: emojis) viram `?`.
- **Datas**: o fuso (`Z`, `-03:00`) é ignorado; a data é usada como veio.
  Combine com a API um padrão (ex.: sempre horário local, ou sempre UTC).
- **Lista vazia sem `fields`**: não há como saber a estrutura; é criado um campo
  técnico `_empty`. Envie `fields` na API ou use campos persistentes.
- **Threads**: o WinHttp é COM; em threads secundárias chame `CoInitialize`.
- **Volume**: tudo é carregado em memória. Use paginação (`page`/`pageSize`)
  para listas grandes.
- Cada chamada HTTP custa dezenas a centenas de milissegundos. Evite abrir um
  `TApiDataSet` por registro dentro de loops; prefira endpoints que devolvam em lote.

## Próximos passos

- Testes unitários (DUnit) com um transporte fake.
- Paginação automática (buscar a próxima página ao chegar no fim do grid).
- Cache opcional para tabelas auxiliares.
- Requisições assíncronas.

## Licença

MIT. Veja [LICENSE](LICENSE).
