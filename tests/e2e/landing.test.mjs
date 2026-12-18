// Testes E2E da landing page (Sprint 5): inicio.html estática, sem fontes/scripts externos,
// SEO (JSON-LD do FAQ), planos lidos de rpc/planos_publicos com fallback "Preço em definição",
// links de termos/privacidade e o link "Conhecer a plataforma" na tela de login do app.
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, SB } from './_infra.mjs';

/* abre inicio.html sem login; planos = resposta de rpc/planos_publicos (null = falha 500) */
async function abrirLanding({ planos = null, url = 'inicio.html' } = {}) {
  const ctx = await env.browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await ctx.newPage();
  const problemas = [], externos = [], rpc = [];
  page.on('console', m => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) problemas.push(m.text()); });
  page.on('pageerror', e => problemas.push(String(e)));
  page.on('request', r => {
    const u = r.url();
    if (u.startsWith(SB + '/rest/v1/rpc/planos_publicos')) rpc.push(u);
    else if (!u.startsWith(env.base) && !u.startsWith('data:')) externos.push(u);
  });
  await page.route(SB + '/**', route => {
    if (planos === null) return route.fulfill({ status: 500, contentType: 'application/json', body: '{"message":"erro simulado"}' });
    return route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(planos) });
  });
  await page.goto(env.base + url);
  return { page, ctx, problemas, externos, rpc };
}

test('landing: carrega sem erros nem pedidos externos, um h1, pt-BR, SEO e svgs decorativos ocultos', async () => {
  const { page, ctx, problemas, externos, rpc } = await abrirLanding();
  try {
    await page.waitForSelector('#planosLista[data-origem="local"]');
    assert.equal(await page.getAttribute('html', 'lang'), 'pt-BR');
    assert.equal(await page.locator('h1').count(), 1, 'uma única h1');
    assert.match(await page.title(), /concursos/i);
    assert.ok((await page.getAttribute('meta[name="description"]', 'content')).length > 50);
    assert.equal(await page.getAttribute('link[rel="canonical"]', 'href'), 'https://atnee.github.io/CP/inicio.html');
    assert.ok(await page.getAttribute('meta[property="og:title"]', 'content'));
    assert.match(await page.getAttribute('meta[http-equiv="Content-Security-Policy"]', 'content'), /default-src 'self'/);
    // JSON-LD: FAQPage com as mesmas perguntas do <details>; SoftwareApplication sem avaliações
    const ld = await page.$$eval('script[type="application/ld+json"]', ss => ss.map(s => s.textContent));
    const objs = ld.map(t => JSON.parse(t));
    const faq = objs.find(o => o['@type'] === 'FAQPage');
    assert.ok(faq && faq.mainEntity.length >= 4, 'FAQPage com perguntas');
    const perguntas = await page.$$eval('#perguntas summary', s => s.map(x => x.textContent.trim()));
    assert.deepEqual(faq.mainEntity.map(q => q.name), perguntas, 'JSON-LD igual ao FAQ visível');
    const app = objs.find(o => o['@type'] === 'SoftwareApplication');
    assert.ok(app && !app.aggregateRating && !app.review, 'sem avaliações inventadas');
    // nada de fonte, script ou imagem de fora; o único pedido externo é a RPC dos planos
    assert.deepEqual(externos, []);
    assert.equal(rpc.length, 1);
    assert.equal(await page.locator('link[rel="stylesheet"], script[src], img[src^="http"]').count(), 0);
    // todo svg é decorativo e fica fora da árvore de acessibilidade
    const svgs = await page.$$eval('svg', s => s.map(x => x.getAttribute('aria-hidden')));
    assert.ok(svgs.length >= 5 && svgs.every(a => a === 'true'), 'svgs com aria-hidden');
    // CTA leva ao app
    assert.ok(await page.locator('a.btn-primary[href="index.html"]', { hasText: 'Criar conta grátis' }).count() >= 1);
    // sem números inventados: nenhuma porcentagem nem contagem de usuários/aprovações
    const texto = await page.locator('body').innerText();
    assert.doesNotMatch(texto, /\d+\s*%|\d[\d.]*\s*(usuári|aprovad|aluno|estudante)/i);
    assert.match(texto, /canal de suporte em definição/i);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});

test('landing: RPC dos planos falhando mostra Grátis/Premium/Premium IA com "Preço em definição"', async () => {
  const { page, ctx, problemas } = await abrirLanding();
  try {
    await page.waitForSelector('#planosLista[data-origem="local"]');
    const nomes = await page.$$eval('#planosLista .plan h3', h => h.map(x => x.textContent.trim()));
    assert.deepEqual(nomes, ['Grátis', 'Premium', 'Premium IA']);
    const precos = await page.$$eval('#planosLista .price', p => p.map(x => x.textContent.trim()));
    assert.deepEqual(precos, ['Preço em definição', 'Preço em definição', 'Preço em definição']);
    assert.doesNotMatch(await page.locator('#planos').innerText(), /R\$/);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});

test('landing: planos ao vivo de planos_publicos; preço só quando o banco tem valor (texto escapado)', async () => {
  const planos = [
    { id: 'gratis', nome: 'Grátis', descricao: 'Para conhecer.', preco_mensal_centavos: null, preco_anual_centavos: null, recursos: ['30 questões por dia'], ordem: 1 },
    { id: 'premium', nome: 'Premium <b>x</b>', descricao: null, preco_mensal_centavos: 1990, preco_anual_centavos: null, recursos: ['Questões ilimitadas'], ordem: 2 }
  ];
  const { page, ctx, problemas } = await abrirLanding({ planos });
  try {
    await page.waitForSelector('#planosLista[data-origem="servidor"]');
    const nomes = await page.$$eval('#planosLista .plan h3', h => h.map(x => x.textContent.trim()));
    assert.deepEqual(nomes, ['Grátis', 'Premium <b>x</b>'], 'nomes do banco, escapados');
    const precos = await page.$$eval('#planosLista .price', p => p.map(x => x.textContent.replace(/\s/g, ' ').trim()));
    assert.equal(precos[0], 'Preço em definição');
    assert.match(precos[1], /R\$ 19,90 por mês/);
    assert.equal(await page.locator('#planosLista b').count(), 0);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});

test('landing: links de termos e privacidade abrem os rascunhos; login do app tem "Conhecer a plataforma"', async () => {
  const { page, ctx, problemas } = await abrirLanding();
  try {
    await page.click('footer a[href="termos.html"]');
    await page.waitForURL(/termos\.html$/);
    assert.match(await page.locator('h1').innerText(), /Termos de uso/);
    assert.match(await page.locator('body').innerText(), /pendente de revisão jurídica/i);
    await page.goBack();
    await page.click('footer a[href="privacidade.html"]');
    await page.waitForURL(/privacidade\.html$/);
    assert.match(await page.locator('h1').innerText(), /privacidade/i);
    assert.match(await page.locator('body').innerText(), /pendente de revisão jurídica/i);
    // tela de login do app → landing
    await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
    await page.goto(env.base);
    await page.waitForSelector('#authForm');
    const link = page.locator('#auth a[href="inicio.html"]', { hasText: 'Conhecer a plataforma' });
    assert.equal(await link.count(), 1);
    await link.click();
    await page.waitForURL(/inicio\.html$/);
    assert.equal(await page.locator('h1').count(), 1);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});

test('landing: sitemap.xml e robots.txt na raiz do repositório', async () => {
  const ctx = await env.browser.newContext();
  try {
    const sm = await ctx.request.get(env.base + 'sitemap.xml');
    assert.equal(sm.status(), 200);
    assert.match(await sm.text(), /<loc>https:\/\/atnee\.github\.io\/CP\/inicio\.html<\/loc>/);
    const rb = await ctx.request.get(env.base + 'robots.txt');
    assert.equal(rb.status(), 200);
    assert.match(await rb.text(), /Sitemap: https:\/\/atnee\.github\.io\/CP\/sitemap\.xml/);
  } finally { await ctx.close(); }
});
