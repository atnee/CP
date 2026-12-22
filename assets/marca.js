/* Configuração de marca: único lugar para trocar nome, assinatura e arquivos da logo no aplicativo e no painel.
   As páginas públicas (inicio.html, termos.html, privacidade.html) têm o nome escrito no HTML por causa dos
   buscadores: numa troca de marca, atualize também esses arquivos (busque por "Gabariva").
   A assinatura é só para divulgação; não a repita dentro do aplicativo. */
window.MARCA = Object.freeze({
  nome: 'Gabariva',
  assinatura: 'Do edital à próxima questão.',
  logo: { src: 'assets/logo-gabariva.png', largura: 600, altura: 130 },
  simbolo: { src: 'assets/simbolo-gabariva.png', largura: 192, altura: 192 }
});
