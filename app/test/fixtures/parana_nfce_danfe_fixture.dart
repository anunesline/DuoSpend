const paranaNfceAccessKey = '41261040789271000192651230002640871004981130';

String paranaNfceDanfeFixture({int itemCount = 26, bool invalidTotal = false}) {
  const prices = [
    '7,89',
    '7,89',
    '4,99',
    '4,99',
    '4,99',
    '4,99',
    '4,99',
    '4,99',
    '19,99',
    '16,99',
    '9,49',
    '12,99',
    '3,99',
    '13,99',
    '21,99',
    '18,99',
    '9,99',
    '7,99',
    '2,99',
    '2,99',
    '14,49',
    '7,99',
    '7,99',
    '12,49',
    '23,99',
    '23,99',
  ];
  final items = List.generate(itemCount, (index) {
    final number = index + 1;
    final price = prices[index];
    return '''<tr id="Item + $number"><td><span class="txtTit2">Produto $number</span><span class="RCod">(Código: ${1000000 + number})</span><span class="Rqtd"><strong>Qtde.:</strong>1</span><span class="RUN"><strong>UN: </strong>UN</span><span class="RvlUnit"><strong>Vl. Unit.:</strong>$price</span></td><td><span class="valor">$price</span></td></tr>''';
  }).join();
  const subtotal = '279,04';
  const discount = '25,78';
  final payable = invalidTotal ? '999,99' : '253,26';
  return '''<html><body><div id="conteudo"><div class="txtCenter"><div id="u20">Mercado Exemplo Ltda</div><div class="text">CNPJ: 40.789.271/0001-92</div><div class="text">Rua Exemplo, 123, Pinhais, PR</div></div><table id="tabResult">$items</table><div id="totalNota"><div id="linhaTotal"><label>Qtd. total de itens:</label><span class="totalNumb">$itemCount</span></div><div id="linhaTotal"><label>Valor total R\$:</label><span class="totalNumb">$subtotal</span></div><div id="linhaTotal"><label>Descontos R\$:</label><span class="totalNumb">$discount</span></div><div id="linhaTotal"><label>Valor a pagar R\$:</label><span class="totalNumb">$payable</span></div><div id="linhaForma"><label>Forma de pagamento:</label></div><div id="linhaTotal"><label class="tx">Cartão de Débito</label><span class="totalNumb">$payable</span></div></div></div><div data-role="collapsible"><h4>Informações gerais da Nota</h4><strong>Emissão: </strong>01/10/2026 20:28:42 <strong>Número: </strong>264087 <strong>Série: </strong>123 <strong>Protocolo de Autorização: </strong>141261624679463</div><div data-role="collapsible"><h4>Chave de acesso</h4><span class="chave">4126 1040 7892 7100 0192 6512 3000 2640 8710 0498 1130</span></div></body></html>''';
}
