/// Fixture sanitizado que preserva a estrutura observada no cupom real do QA:
/// CNPJ e razão social na mesma linha, endereço separado, código interno,
/// descrição/quantidade-preço em linhas adjacentes, descontos e totais fiscais.
///
/// O texto bruto integral capturado no Galaxy S20 não foi persistido; por isso
/// este fixture não reproduz valores ou produtos não fornecidos na evidência.
const receiptCondorOcrSanitized = r'''
CNPJ: 00.000.000/0001-00 SUPERMERCADO EXEMPLO LTDA
R RUA EXEMPLO, 100 CENTRO PINHAIS PR 80000-000
DOCUMENTO AUXILIAR DA NOTA FISCAL DE CONSUMIDOR ELETRÔNICA
001 7001 LEITE TIROL
1 UN X 7,99 7,99
DESCONTO
1,00
002 7002 CREME DE LEITE 200G
1 UN X 19,99 19,99
003 7003 ARROZ TIPO 1
1 UN X 16,99 16,99
QTDE TOTAL DE ITENS 3
SUBTOTAL R$ 44,97
DESCONTO R$ 1,00
VALOR TOTAL DA NF-E R$ 43,97
FORMA DE PAGAMENTO CARTAO DE DEBITO
VALOR PAGO R$ 43,97
CHAVE DE ACESSO 00000000000000000000000000000000000000000000
PROTOCOLO DE AUTORIZACAO 000000000000000
TRIBUTOS APROXIMADOS R$ 0,00
''';
