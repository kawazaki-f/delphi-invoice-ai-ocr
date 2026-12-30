unit gemini_invoice_ai_ocr;

interface

uses
  System.SysUtils, System.Classes, System.Rtti, NetEncoding,
  System.JSON, System.JSON.Readers, System.JSON.Builders,
  System.Net.URLClient, System.Net.HttpClient, System.Net.HttpClientComponent,
  System.RegularExpressions;

type
  TInvoiceDetail = record
    TaxRate: string;      // '8', '10', '0', 'RATE_UNKNOWN' など（数値化したい場合は Integer/Double へ）
    ItemName: string;     // 明細
    UnitPrice: Int64;     // 単価
    Quantity: Double;     // 数量（小数対応なら Double、整数固定なら Int64）
    Subtotal: Int64;      // 小計
  end;

  TInvoiceTotal = record
    RowType: string;      // 'RATE' または 'GRAND'
    TaxRate: string;      // '8', '10', 'ALL', 'RATE_UNKNOWN' など
    TaxExcluded: Int64;   // 税抜き対象額
    TaxAmount: Int64;     // 税額
    TaxIncluded: Int64;   // 税込み合計
  end;

  TInvoiceData = record
    RawAnswerText:String;                // AIからの回答のテキスト
    isError:Boolean;                     // エラーの場合はtrue
    ErrResponse: string;                 // エラー内容のテキスト
    IsInvoice: Boolean;                  // '<invoice>請求書である</invoice>' なら True
    IsInvoiceText: string;               // エラーの場合:'' 又は '請求書である' 又は '請求書でない'
    Company: string;                     // 発行元会社名
    // 明細が内税:'INCL'、明細が外税:'EXCL'、明細は内税外税含む:'MIXED' / 不明:''
    TaxClassification: string;
    Details: Array Of TInvoiceDetail;    // 明細一覧
    Totals: Array Of TInvoiceTotal;      // 集計一覧(10%の集計、合計 など)
  end;

  TGeminiInvoiceAiOcr=class(TObject)
    private
      fApiKey:string;
      //Gemini AIへ送り出すJSON文字列の生成
      function CreateJsonString(b64: string): string;
      //レスポンスのJSON文字列からエラー情報を取りｄ素
      function ParseErrorJson(const JsonStr: string): string;
      //AIからの回答(text）をJSONから取り出す
      function GetJsonText(JsonStr: string): string;
      //AIからの回答（text）をTInvoiceData構造体へ保存する
      procedure GetInvoiceDataFromText(InvTxt: string);
      procedure ClearInvoiceData();
    protected
    public
      InvoiceData:TInvoiceData;
      constructor Create(ApiKey:string);
      //請求書pdfファイルを与える
      procedure GetOcrFromInvoice(PdfFilePath:string);
      destructor Destroy();override;
  end;


implementation


constructor TGeminiInvoiceAiOcr.Create(ApiKey: string);
begin
  fApiKey:=ApiKey;
end;

procedure TGeminiInvoiceAiOcr.ClearInvoiceData;
begin
  //初期化
  InvoiceData := Default(TInvoiceData);

//  InvoiceData.RawAnswerText:='';
//  InvoiceData.isError:=False;
//  InvoiceData.IsInvoice:=False;
//  InvoiceData.IsInvoiceText:='';
//  InvoiceData.Company:='';
//  InvoiceData.TaxClassification:='';
//  SetLength(InvoiceData.Details,0);
//  SetLength(InvoiceData.Totals,0);
//  InvoiceData.ErrResponse:='';
end;


(*
  Gemini APIに送信する JSON文字列を生成する
    {
      "contents":[
        {
          "role":"user",
          "parts":[
            {"text":"お願いします"},
            {"inlineData":{
                "mimeType":"application/pdf",
                "data":"Base64エンコードされたPDFファイル"
              }
            }
          ]
        }
      ],
      "systemInstruction":{
        "parts":[
          {
            "text":"指定された出力フォーマットを・・・"
          }
        ]
      }
    }
*)
function TGeminiInvoiceAiOcr.CreateJsonString(b64: string): string;
var
  Body,Parts,inlineData,js:TJsonObject;
  ContArr,JA1:TJsonArray;
const tab:string=#9;
begin
  Body:=TJSONObject.Create;
  try
    ContArr := TJSONArray.Create; // { "contents":[] 用 }
      Parts:=TJsonObject.Create;
      Parts.AddPair('role','user');
        JA1:=TJSONArray.Create;
        JA1.Add(TJsonObject.Create.AddPair('text',
          'あなたは請求書PDFの抽出器です。前置きや解説、Markdownのコードブロック（```）は一切付けず、'+
          '指定フォーマットのみを出力してください。'+
          '推測で税率や税額を書き換えず、PDFに記載された値と税区分をそのまま抽出してください。'+sLineBreak+
          sLineBreak+
          '請求書でない場合は、次の1行だけを返してください。'+sLineBreak+
          '<invoice>請求書でない</invoice>'+sLineBreak+
          sLineBreak+
          '請求書の場合は、次の形式で返してください。'+sLineBreak+
          '- 数値はカンマ・円記号を除いた半角数字。不明は空欄。'+sLineBreak+
          '- 文字列の不明は空欄。'+sLineBreak+
          '- 明細の単価・小計が税込なら INCL、税抜なら EXCL、混在なら MIXED、不明なら空欄 を tax-classification に入れる。'+sLineBreak+
          '- 送料・代引き手数料・振込手数料などが明細行の外に別途表記されている場合は、'+
          '明細（tsv）の1行として追加してください。'+sLineBreak+
          '- 0円・記載なしの送料/手数料は明細に含めない。'+sLineBreak+
          '- totals-tsv の「税抜き対象額」は税抜、「税額」は消費税額、「税込み合計」は税込合計とする。'+sLineBreak+
          '- totals-tsv の「税抜き対象額」は必ず数値で埋める（不明時のみ空欄）。'+sLineBreak+
          '- tax-classification が INCL の場合、PDFに税抜対象額の記載があればそれを使い、'+
          'なければ「税込み合計 - 税額」または「税込み合計 ÷ (1 + 税率/100)（端数切り捨て）」で算出した値を税抜き対象額に入れる。'+sLineBreak+
          sLineBreak+
          '<invoice>請求書である</invoice>'+sLineBreak+
          '<company>発行元会社名</company>'+sLineBreak+
          '<tax-classification>EXCL</tax-classification>'+sLineBreak+
          '<details-tsv>'+sLineBreak+
          '税区分'+tab+'明細'+tab+'単価'+tab+'数量'+tab+'小計'+sLineBreak+
          '8'+tab+'サンプル品'+tab+'1000'+tab+'1'+tab+'1000'+sLineBreak+
          '10'+tab+'サンプル製品'+tab+'1000'+tab+'1'+tab+'1000'+sLineBreak+
          '</details-tsv>'+sLineBreak+
          '<totals-tsv>'+sLineBreak+
          '種別'+tab+'税区分'+tab+'税抜き対象額'+tab+'税額'+tab+'税込み合計'+sLineBreak+
          'RATE'+tab+'8'+tab+'1000'+tab+'80'+tab+'1080'+sLineBreak+
          'RATE'+tab+'10'+tab+'1000'+tab+'100'+tab+'1100'+sLineBreak+
          'GRAND'+tab+'ALL'+tab+'2000'+tab+'180'+tab+'2180'+sLineBreak+
          '</totals-tsv>'+sLineBreak+
          sLineBreak+
          'TSVのルール:'+sLineBreak+
          '- 区切り文字は必ずタブ（\t）1つ。'+sLineBreak+
          '- セル内に改行やタブを入れない。'+sLineBreak+
          '- details-tsvの税区分、totals-tsvの税区分にはPDF記載の税率を半角数字で入れる（例: 8, 10, 5, 7, 0）。'+sLineBreak+
          '- 非課税・不課税/対象外・0%表記は 0 とする。税率不明は RATE_UNKNOWN とする。'+sLineBreak+
          '- 軽減税率が8%以外でも日本の8%に補正しない。'+sLineBreak+
          '- totals-tsv の種別は、税率・区分ごとの行を RATE、総合計行を GRAND とする。'+sLineBreak+
          '- totals-tsv の RATE 行はPDFに記載された区分のみ出力し、該当がない区分は省略する。'+sLineBreak+
          '- GRAND 行の区分は ALL とする。'
        ));
          inlineData:=TJsonObject.Create;
          js:=TJsonObject.Create;
          js.AddPair('mimeType','application/pdf');
          js.AddPair('data',b64);
          inlineData.AddPair('inlineData',js);
        Ja1.Add(inlineData);
      Parts.AddPair('parts',JA1);

      ContArr.Add(Parts);
    Body.AddPair('contents',ContArr);
    Body.AddPair('systemInstruction',
      TJSONObject.Create.AddPair('parts',
        TJSONArray.Create(
          TJSONObject.Create.AddPair(
            'text',
            '指定された出力フォーマットを厳守してください。'+
            'Markdown記法、コードブロック、挨拶、補足説明は出力しないでください。'
          )
        )
      )
    );
    Result:=Trim(Body.ToJSON());
  finally
    Body.Free; //親オブジェクトが子オブジェクトを破棄するので親だけ破棄
  end;
end;


destructor TGeminiInvoiceAiOcr.Destroy;
begin
  inherited Destroy();
end;

function TGeminiInvoiceAiOcr.GetJsonText(JsonStr: string): string;
var
  sr:TStringReader;
  JsonTr:TJsonTextReader;
  JsonIt:TJsonIterator;
begin
  Result:='';
  sr:=TStringReader.Create(JsonStr);
  JsonTr:=TJsonTextReader.Create(sr);
  JsonIt:=TJsonIterator.Create(JsonTr);
  try
  JsonIt.Next('candidates');
    JsonIt.Recurse;//配列の中に入る
    JsonIt.Next;
      JsonIt.Recurse;//連想配列の中に入る
      JsonIt.Next('content');
        JsonIt.Recurse;//連想配列の中に入る
        JsonIt.Next('parts');
          JsonIt.Recurse;//配列の中に入る
          while JsonIt.Next do
          begin
            JsonIt.Recurse;//連想配列の中に入る
            JsonIt.Next('text');
              Result:=AdjustLineBreaks(JsonIt.AsString);
            JsonIt.Return;
          end;
          JsonIt.Return;
        JsonIt.Return;
      JsonIt.Return;
    JsonIt.Return;
  finally
    JsonIt.Free;
    JsonTr.Free;
    sr.Free;
  end;
end;



procedure TGeminiInvoiceAiOcr.GetOcrFromInvoice(PdfFilePath: string);
var
  strm:TMemoryStream;
  bt:Array Of Byte;
  b64:string;
  SendJsonStr:string;
  ASource:TStringStream;
  NetHTTPClient:TNetHTTPClient;
  HTTPRes:IHTTPResponse;
  ResStr, {ResText,} ParseErr:string;
begin
  ClearInvoiceData();

  if not FileExists(PdfFilePath) then
  begin
    InvoiceData.isError:=True;
    InvoiceData.IsInvoice:=False;
    InvoiceData.ErrResponse:='PDFファイルが存在しません';
    exit;
  end;

  //PDFファイルを読み込みBase64エンコードした文字列に変換する
  strm:=TMemoryStream.Create;
  try
    strm.LoadFromFile(PdfFilePath);
    strm.Position:=0;
    SetLength(bt,strm.Size);
    strm.Read(bt[0],strm.Size);
  finally
    strm.Free
  end;
  b64:=TNetEncoding.Base64.EncodeBytesToString(bt);
  b64:=StringReplace(b64,sLineBreak,'',[rfReplaceAll]);

  //Gemini API へ送るJSON文字列を生成
  SendJsonStr:=CreateJsonString(b64);

  //Gemini APIへJSON文字列を送信する
  ASource := TStringStream.Create(SendJsonStr, TEncoding.UTF8);
  NetHTTPClient:=TNetHTTPClient.Create(nil);
  try
    NetHTTPClient.ConnectionTimeout:=10000;
    NetHTTPClient.ResponseTimeout:=30000;
    NetHTTPClient.ContentType:='application/json';
    try
      HTTPRes:=NetHTTPClient.Post(
        'https://generativelanguage.googleapis.com/v1beta/models/'+
        'gemini-3.5-flash-lite:generateContent?key='+fApiKey,
        ASource, nil, nil
      );
    except
      on E: Exception do
      begin
        InvoiceData.isError := True;
        InvoiceData.IsInvoice := False;
        InvoiceData.ErrResponse := Format('通信エラー (%s): %s', [E.ClassName, E.Message]);
        Exit;
      end;
    end;
  finally
    ASource.Free;
    NetHTTPClient.Free;
  end;

  //Gemini APIからの応答を取得
  ResStr:=HTTPRes.ContentAsString(TEncoding.UTF8);

  if HTTPRes.StatusCode = 200 then
  begin
    InvoiceData.RawAnswerText:=GetJsonText(ResStr);
    GetInvoiceDataFromText(InvoiceData.RawAnswerText);
  end
  else
  begin
    InvoiceData.isError:=True;
    InvoiceData.IsInvoice:=False;
    ParseErr:=ParseErrorJson(ResStr);
    if ParseErr <> '' then
    begin
      InvoiceData.ErrResponse:=
        Format('エラー: %s (%d)', [HTTPRes.StatusText, HTTPRes.StatusCode])+
        sLineBreak+ParseErr;
      //InvoiceData.ErrResponse:=ResStr;
    end
    else
    begin
      InvoiceData.ErrResponse:=ResStr;
    end;
  end;
end;

(*
エラーの場合は以下のようなJSONとなる
{
  "error": {
    "code": 400,
    "message": "API key not valid. Please pass a valid API key.",
    "status": "INVALID_ARGUMENT",
    "details": [
      {
        "@type": "type.googleapis.com/google.rpc.ErrorInfo",
        "reason": "API_KEY_INVALID",
        "domain": "googleapis.com",
        "metadata": {
          "service": "generativelanguage.googleapis.com"
        }
      },
      {
        "@type": "type.googleapis.com/google.rpc.LocalizedMessage",
        "locale": "en-US",
        "message": "API key not valid. Please pass a valid API key."
      }
    ]
  }
}


*)

function TGeminiInvoiceAiOcr.ParseErrorJson(const JsonStr: string): string;
var
  RootVal, ErrorVal,ErrorCodeVal, ErrorMessageVal, ErrorStatusVal, ErrorDetailsVal, ErrorDetailVal: TJSONValue;
  ErrorDetailsArr: TJSONArray;
  i: Integer;
  st, CodeStr, MessageStr, StatusStr, ReasonStr: string;
begin
  Result := '';
  if Trim(JsonStr) = '' then Exit;

  RootVal := TJSONObject.ParseJSONValue(Trim(JsonStr));
  if RootVal = nil then Exit; // JSONではない（HTMLやプレーンテキスト等）
  if not (RootVal is TJSONObject) then
  begin
    RootVal.Free;
    Exit;
  end;

  try
    CodeStr := '';
    MessageStr := '';
    StatusStr := '';
    ReasonStr := '';

    ErrorVal := TJSONObject(RootVal).GetValue('error');
    if ErrorVal=nil then Exit;
    
    ErrorCodeVal := TJSONObject(ErrorVal).GetValue('code');
    if ErrorCodeVal <> nil then CodeStr := ErrorCodeVal.Value;

    ErrorMessageVal := TJSONObject(ErrorVal).GetValue('message');
    if ErrorMessageVal <> nil then MessageStr := ErrorMessageVal.Value;

    ErrorStatusVal := TJSONObject(ErrorVal).GetValue('status');
    if ErrorStatusVal <> nil then StatusStr := ErrorStatusVal.Value;

    ErrorDetailsVal := TJSONObject(ErrorVal).GetValue('details');
    if ErrorDetailsVal is TJSONArray then
    begin
      ErrorDetailsArr := TJSONArray(ErrorDetailsVal);
      for i := 0 to ErrorDetailsArr.Count - 1 do
      begin
        ErrorDetailVal := ErrorDetailsArr.Items[i];
        if ErrorDetailVal is TJSONObject then
        begin
          st := TJSONObject(ErrorDetailVal).GetValue<string>('reason', '');
          if st <> '' then ReasonStr := st;
        end;
      end;
    end;

    Result := Format('code=%s / status=%s', [CodeStr, StatusStr]);
    if ReasonStr <> '' then
      Result := Result + sLineBreak + 'reason: ' + ReasonStr;
    if MessageStr <> '' then
      Result := Result + sLineBreak + 'message: ' + AdjustLineBreaks(MessageStr);
  finally
    RootVal.Free;
  end;
end;


function {TGeminiInvoiceAiOcr.}ParseErrorJson2(const JsonStr: string): string;
var
  RootVal, ErrVal, DetailItem: TJSONValue;
  ErrObj, DetailObj: TJSONObject;
  DetailsArr: TJSONArray;
  CodeStr, StatusStr, MsgStr, ReasonStr: string;
  i: Integer;
begin
  Result := '';
  if Trim(JsonStr) = '' then Exit;

  RootVal := TJSONObject.ParseJSONValue(Trim(JsonStr));
  if RootVal = nil then Exit; // JSONではない（HTMLやプレーンテキスト等）
  try
    if not (RootVal is TJSONObject) then Exit;
    ErrVal := TJSONObject(RootVal).GetValue('error');
    if not (ErrVal is TJSONObject) then Exit;
    ErrObj := TJSONObject(ErrVal);
    CodeStr := '';
    if ErrObj.GetValue('code') <> nil then
      CodeStr := ErrObj.GetValue('code').Value;
    StatusStr := ErrObj.GetValue<string>('status', '');
    MsgStr := ErrObj.GetValue<string>('message', '');

    ReasonStr := '';
    if (ErrObj.GetValue('details') is TJSONArray) then
    begin
      DetailsArr := TJSONArray(ErrObj.GetValue('details'));
      for i := 0 to DetailsArr.Count - 1 do
      begin
        DetailItem := DetailsArr.Items[i];
        if DetailItem is TJSONObject then
        begin
          DetailObj := TJSONObject(DetailItem);
          if DetailObj.GetValue<string>('reason', '') <> '' then
          begin
            if ReasonStr <> '' then ReasonStr := ReasonStr + ', ';
            ReasonStr := ReasonStr + DetailObj.GetValue<string>('reason', '');
          end;
        end;
      end;
    end;

    Result := Format('code=%s / status=%s', [CodeStr, StatusStr]);
    if ReasonStr <> '' then
      Result := Result + sLineBreak + 'reason: ' + ReasonStr;
    if MsgStr <> '' then
      Result := Result + sLineBreak + 'message: ' + AdjustLineBreaks(MsgStr);
  finally
    RootVal.Free;
  end;
end;

procedure TGeminiInvoiceAiOcr.GetInvoiceDataFromText(InvTxt: string);
var
  opt:TRegExOptions;
  mm:TMatchCollection;
  i,RowIdx:integer;
  st:string;
  Stl1,Stl2:TStringList;
begin
  opt:=[roSingleLine,roIgnoreCase];

  mm:=TRegEx.Matches(InvTxt, '<invoice>(.*?)</invoice>', opt);
  if mm.Count>0 then
  begin
    InvoiceData.IsInvoiceText:=mm.Item[0].Groups.Item[1].Value;
    if InvoiceData.IsInvoiceText='請求書でない' then
      InvoiceData.IsInvoice:=False
    else
      InvoiceData.IsInvoice:=True;
  end;
  mm:=TRegEx.Matches(InvTxt, '<company>(.*?)</company>', opt);
  if mm.Count>0 then
  begin
    InvoiceData.Company:=mm.Item[0].Groups.Item[1].Value;
  end;
  mm:=TRegEx.Matches(InvTxt, '<tax-classification>(.*?)</tax-classification>', opt);
  if mm.Count>0 then
  begin
    InvoiceData.TaxClassification:=mm.Item[0].Groups.Item[1].Value;
  end;

  mm:=TRegEx.Matches(InvTxt, '<details-tsv>(.*?)</details-tsv>', opt);
  if mm.Count>0 then
  begin
    st:=Trim(mm.Item[0].Groups.Item[1].Value);
    Stl1:=TStringList.Create;
    Stl2:=TStringList.Create;
    try
      stl2.Delimiter:=#9;
      stl2.StrictDelimiter:=True;
      stl1.Text:=st;
      if stl1.Count>1 then
      begin
        SetLength(InvoiceData.Details,stl1.Count-1);
        RowIdx:=0;
        for i := 1 to stl1.Count-1 do
        begin
          stl2.DelimitedText:=Trim(stl1[i]);
          if stl2.Count < 5 then Continue;
          InvoiceData.Details[RowIdx].TaxRate:=stl2[0];
          InvoiceData.Details[RowIdx].ItemName:=stl2[1];
          InvoiceData.Details[RowIdx].UnitPrice:=StrToIntDef(stl2[2],0);
          InvoiceData.Details[RowIdx].Quantity:=StrToFloatDef(stl2[3],0);
          InvoiceData.Details[RowIdx].Subtotal:=StrToIntDef(stl2[4],0);
          inc(RowIdx);
        end;
        SetLength(InvoiceData.Details,RowIdx);
      end;
    finally
      FreeAndNil(Stl1);
      FreeAndNil(Stl2);
    end;
  end;
  mm:=TRegEx.Matches(InvTxt, '<totals-tsv>(.*?)</totals-tsv>', opt);
  if mm.Count>0 then
  begin
    st:=Trim(mm.Item[0].Groups.Item[1].Value);
    Stl1:=TStringList.Create;
    Stl2:=TStringList.Create;
    try
      stl2.Delimiter:=#9;
      stl2.StrictDelimiter:=True;
      stl1.Text:=st;
      if stl1.Count>1 then
      begin
        SetLength(InvoiceData.Totals,stl1.Count-1);
        RowIdx:=0;
        for i := 1 to stl1.Count-1 do
        begin
          stl2.DelimitedText:=Trim(stl1[i]);
          if stl2.Count < 5 then Continue;
          InvoiceData.Totals[RowIdx].RowType:=stl2[0];
          InvoiceData.Totals[RowIdx].TaxRate:=stl2[1];
          InvoiceData.Totals[RowIdx].TaxExcluded:=StrToIntDef(stl2[2],0);
          InvoiceData.Totals[RowIdx].TaxAmount:=StrToIntDef(stl2[3],0);
          InvoiceData.Totals[RowIdx].TaxIncluded:=StrToIntDef(stl2[4],0);
          inc(RowIdx);
        end;
        SetLength(InvoiceData.Totals,RowIdx);
      end;
    finally
      FreeAndNil(Stl1);
      FreeAndNil(Stl2);
    end;
  end;
end;




end.
