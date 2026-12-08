unit ApiDataSetReg;

{ Registro dos componentes na paleta da IDE. }

interface

procedure Register;

implementation

uses
  Classes, ApiClient, ApiDataSet, ApiCommand;

procedure Register;
begin
  RegisterComponents('API DataSet', [TApiClient, TApiDataSet, TApiCommand]);
end;

end.
