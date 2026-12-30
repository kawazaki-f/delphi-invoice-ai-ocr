unit Unit1;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants, System.Classes,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs, Vcl.Grids, Vcl.StdCtrls,
  Vcl.Clipbrd;


type
  TForm1 = class(TForm)
    OpenDialog1: TOpenDialog;
    Button1: TButton;
    Memo1: TMemo;
    StringGrid1: TStringGrid;
    StringGrid2: TStringGrid;
    procedure FormCreate(Sender: TObject);
    procedure Button1Click(Sender: TObject);
  private
    { Private 宣言 }
  public
    { Public 宣言 }
  end;


var
  Form1: TForm1;

const
  //API Key を設定する
  ApiKey:String='Gemini APIキーを貼り付けます';

implementation

{$R *.dfm}

uses gemini_invoice_ai_ocr;


procedure TForm1.Button1Click(Sender: TObject);
var
  Path:string;
  Gemini:TGeminiInvoiceAiOcr;
  r:integer;

begin
  if OpenDialog1.FileName <> '' then
  begin
    OpenDialog1.InitialDir := ExtractFileDir(OpenDialog1.FileName);
    OpenDialog1.FileName := ExtractFileName(OpenDialog1.FileName);
  end;
  if not OpenDialog1.Execute then exit;

  Screen.Cursor:=crHourGlass;
  Memo1.Lines.Clear;
  StringGrid1.ColCount:=5;
  StringGrid1.RowCount:=2;
  StringGrid1.FixedRows:=1;
  StringGrid1.FixedCols:=0;
  StringGrid1.Rows[0].CommaText:='税区分,明細,単価,数量,小計';
  StringGrid1.DefaultColWidth:=64;
  StringGrid1.ColWidths[1]:=256;

  StringGrid1.Rows[1].CommaText:=',,,,';
  StringGrid2.ColCount:=5;
  StringGrid2.RowCount:=2;
  StringGrid2.FixedRows:=1;
  StringGrid2.FixedCols:=0;
  StringGrid2.Rows[0].CommaText:='種別,税区分,税抜き対象額,税額,税込み合計';
  StringGrid2.Rows[1].CommaText:=',,,,';
  StringGrid2.DefaultColWidth:=64;

  Path:=OpenDialog1.FileName;

  Gemini:=TGeminiInvoiceAiOcr.Create(ApiKey);
  try
    //PDFファイルパスを与えてGemini APIを呼び出し
    Gemini.GetOcrFromInvoice(Path);

    if Gemini.InvoiceData.isError then
    begin
      Memo1.Lines.Add(Gemini.InvoiceData.ErrResponse);
      Exit;
    end;


    //Geminiからの回答をそのまま出力
    Memo1.Lines.Add(Gemini.InvoiceData.RawAnswerText);
    //クリップボードに入れる
    Clipboard.AsText:=Gemini.InvoiceData.RawAnswerText;

    if Gemini.InvoiceData.IsInvoice then
    begin

      if Length(Gemini.InvoiceData.Details)>0 then
      begin
        StringGrid1.RowCount:=Length(Gemini.InvoiceData.Details)+1;
        for r := Low(Gemini.InvoiceData.Details) to High(Gemini.InvoiceData.Details) do
        begin
          StringGrid1.Cells[0,r+1]:=Gemini.InvoiceData.Details[r].TaxRate;
          StringGrid1.Cells[1,r+1]:=Gemini.InvoiceData.Details[r].ItemName;
          StringGrid1.Cells[2,r+1]:=IntToStr(Gemini.InvoiceData.Details[r].UnitPrice);
          StringGrid1.Cells[3,r+1]:=FloatToStr(Gemini.InvoiceData.Details[r].Quantity);
          StringGrid1.Cells[4,r+1]:=IntToStr(Gemini.InvoiceData.Details[r].Subtotal);
        end;
      end;

      if Length(Gemini.InvoiceData.Totals)>0 then
      begin
        StringGrid2.RowCount:=Length(Gemini.InvoiceData.Totals)+1;
        for r := Low(Gemini.InvoiceData.Totals) to High(Gemini.InvoiceData.Totals) do
        begin
          StringGrid2.Cells[0,r+1]:=Gemini.InvoiceData.Totals[r].RowType;
          StringGrid2.Cells[1,r+1]:=Gemini.InvoiceData.Totals[r].TaxRate;
          StringGrid2.Cells[2,r+1]:=IntToStr(Gemini.InvoiceData.Totals[r].TaxExcluded);
          StringGrid2.Cells[3,r+1]:=IntToStr(Gemini.InvoiceData.Totals[r].TaxAmount);
          StringGrid2.Cells[4,r+1]:=IntToStr(Gemini.InvoiceData.Totals[r].TaxIncluded);
        end;
      end;
    end;
  finally
    Gemini.free;
    Screen.Cursor:=crDefault;
  end;

end;



procedure TForm1.FormCreate(Sender: TObject);
begin
  Button1.Caption:='請求書PDFファイルを選択して'+#13+#10+'AI-OCRで解析';
  Memo1.ScrollBars:=ssBoth;
  Button1.WordWrap:=True;
  OpenDialog1.Filter:='pdf|*.pdf';
  OpenDialog1.Options:=[ofFileMustExist,ofEnableSizing];
end;



end.
