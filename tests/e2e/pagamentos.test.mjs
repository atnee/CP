// Testes E2E da assinatura paga (Sprint 6, migração 0016): seção em "Minha conta",
// geração da cobrança, cancelamento em 2 cliques, aviso de limite, banco sem a
// 0016 e o bloco "Pagamentos (Asaas)" do painel. Nada sai para o Asaas.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, env, irPara } from './_infra.mjs';

const LINK = 'https://sandbox.asaas.com/i/abc';
const BASE = { checkout_ativo: true, ambiente: 'sandbox', pode_assinar: true, situacao: 'nenhuma', renova: false, pendente: null };
const PLANOS = [{ id: 'gratis', nome: 'Grátis', preco_mensal_centavos: 0 }, { id: 'premium', nome: 'Premium', preco_mensal_centavos: 2990, preco_anual_centavos: 29900 }, { id: 'premium_ia', nome: 'Premium IA', preco_mensal_centavos: null, preco_anual_centavos: null }];
const PENDENTE = { pedido_id: 'p1', plano: 'premium', plano_nome: 'Premium', ciclo: 'anual', valor_centavos: 29900, primeira_cobranca: '2026-12-22', vencida: false, link: LINK };
const ATIVA = { ...BASE, pode_assinar: false, situacao: 'ativa', renova: true, plano: 'premium', plano_nome: 'Premium', ciclo: 'mensal', valor_centavos: 2990, periodo_fim: '2099-01-22T03:00:00Z', fim: '2099-01-25T03:00:00Z' };
const GRATIS = { plano: 'gratis', nome: 'Grátis', limites: { questoes_por_dia: 30 }, beta: false, ilimitado: false, uso_hoje: {} };

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' };
function extras(st) {
  return async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/rpc/minha_assinatura' && st.ass) return json(route, 200, st.ass);
    if (p === '/rest/v1/rpc/planos_publicos') return json(route, 200, PLANOS);
    if (p === '/rest/v1/rpc/plano_atual') return json(route, 200, GRATIS);
    if (p === '/rest/v1/rpc/responder' && st.limite) return json(route, 400, { code: 'P0001', message: 'limite_plano: questoes_por_dia — limite de 30 no plano Grátis.' });
    if (p === '/functions/v1/asaas-checkout') {
      st.funcao.push(body);
      const r = st.resposta(body);
      await route.fulfill({ status: r.status || 200, headers: CORS, contentType: 'application/json', body: JSON.stringify(r.corpo) });
      return true;
    }
    return undefined;
  };
}
async function abrirConta(st) {
  st.funcao = [];
  const r = await abrir({ extras: [extras(st)] });
  await r.page.click('.acct [data-act="conta-abrir"]');
  await r.page.locator('[data-conta="painel"]').waitFor();
  return r;
}

test('assinatura: gerar cobrança (preço, CPF só na função) e abrir o link em nova aba', async () => {
  const st = { ass: BASE, resposta: () => { st.ass = { ...BASE, pendente: PENDENTE }; return { corpo: { link: LINK, ambiente: 'sandbox' } }; } };
  const { page, ctx, fake, problemas, externos } = await abrirConta(st);
  const box = page.locator('#assBox');
  assert.match(await box.innerText(), /Ambiente de testes/);
  assert.match(await box.innerText(), /Não guardamos seu CPF/);
  assert.equal(await box.locator('.ass-op').count(), 2, 'plano sem preço não aparece');
  assert.match(await box.innerText(), /Premium anual\s*R\$\s?299,00 por ano/);
  await box.locator('.ass-op', { hasText: 'anual' }).click();
  await page.fill('#assNome', 'Pessoa de Teste');
  await page.fill('#assCpf', '123');
  await page.click('#assForm button[type=submit]');
  assert.match(await page.innerText('#assMsg'), /CPF/);
  assert.equal(st.funcao.length, 0);
  await page.fill('#assCpf', '529.982.247-25');
  await page.click('#assForm button[type=submit]');
  const link = box.locator('[data-ass="pagar"]'); await link.waitFor();
  assert.deepEqual(st.funcao, [{ acao: 'assinar', plano: 'premium', ciclo: 'anual', nome: 'Pessoa de Teste', cpf: '529.982.247-25' }]);
  assert.equal(await link.getAttribute('href'), LINK);
  assert.equal(await link.getAttribute('target'), '_blank');
  assert.match(await link.getAttribute('rel'), /noopener/);
  assert.ok(await link.evaluate(e => e === document.activeElement), 'foco no link');
  assert.doesNotMatch(await page.evaluate(() => JSON.stringify(localStorage) + JSON.stringify(window.__estudos.state)), /529\.?982/);
  assert.equal(fake.db.chamadas.filter(c => !c.p.startsWith('/functions') && /529\.?982/.test(JSON.stringify(c.body || ''))).length, 0);
  assert.deepEqual(externos, []); assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assinatura: link fora do asaas.com é recusado e erro da função aparece', async () => {
  const st = { ass: BASE, resposta: () => ({ corpo: { link: 'https://asaas.com.mal.test/x' } }) };
  const { page, ctx } = await abrirConta(st);
  await page.fill('#assNome', 'Pessoa de Teste'); await page.fill('#assCpf', '52998224725');
  await page.click('#assForm button[type=submit]');
  await page.locator('#assMsg.err', { hasText: /não é válido/ }).waitFor();
  st.resposta = () => ({ status: 400, corpo: { erro: 'CPF ou CNPJ inválido. Confira os números.' } });
  await page.click('#assForm button[type=submit]');
  await page.locator('#assMsg.err', { hasText: /Confira os números/ }).waitFor();
  assert.equal(await page.inputValue('#assNome'), 'Pessoa de Teste', 'não perde o que foi digitado');
  assert.equal(await page.locator('[data-ass="pagar"]').count(), 0);
  await ctx.close();
});

test('assinatura: ativa → cancelar em 2 cliques → cancelada com acesso até o fim', async () => {
  const st = { ass: ATIVA, resposta: () => { st.ass = { ...ATIVA, situacao: 'cancelada', renova: false }; return { corpo: { cancelado: true } }; } };
  const { page, ctx, problemas } = await abrirConta(st);
  assert.match(await page.innerText('#assBox'), /Premium — R\$\s?29,90 por mês\. Renova em 22\/01\/2099/);
  assert.equal(await page.locator('#assForm').count(), 0);
  await page.click('[data-act="ass-cancelar"]');
  assert.equal(st.funcao.length, 0);
  await page.click('[data-act="ass-cancelar-ok"]');
  await page.locator('#assT[data-situacao="cancelada"]').waitFor();
  assert.deepEqual(st.funcao, [{ acao: 'cancelar' }]);
  assert.match(await page.innerText('#assBox'), /acesso vai até 22\/01\/2099/);
  assert.equal(await page.locator('[data-act="ass-cancelar"]').count(), 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assinatura: pendente, vencida e quem já tem assinatura com checkout desligado', async () => {
  const st = { ass: { ...BASE, pendente: PENDENTE }, resposta: () => ({ corpo: {} }) };
  const { page, ctx } = await abrirConta(st);
  assert.match(await page.innerText('[data-ass="pendente"]'), /Aguardando pagamento: Premium/);
  st.ass = { ...ATIVA };
  await page.click('[data-act="ass-atualizar"]');
  await page.locator('#assT[data-situacao="ativa"]').waitFor();
  const reabrir = async ass => { st.ass = ass; await page.keyboard.press('Escape'); await page.click('.acct [data-act="conta-abrir"]'); await page.locator('[data-conta="painel"]').waitFor(); };
  await reabrir({ ...BASE, pendente: { ...PENDENTE, vencida: true } });
  assert.equal(await page.locator('[data-ass="pagar"]').count(), 0, 'não oferece cobrança vencida');
  assert.ok(await page.locator('#assForm').isVisible());
  await reabrir({ ...ATIVA, checkout_ativo: false, situacao: 'inadimplente', link_regularizar: LINK });
  assert.ok(await page.locator('[data-act="ass-cancelar"]').isVisible(), 'cancelar continua possível');
  assert.equal(await page.locator('[data-ass="pagar"]').getAttribute('href'), LINK);
  for (const ass of [{ ...BASE, checkout_ativo: false, pode_assinar: false }, { ...BASE, pode_assinar: false }]) {
    await reabrir(ass);
    assert.equal(await page.locator('#assBox').count(), 0, 'seção escondida');
  }
  await ctx.close();
});

test('assinatura: banco sem a migração 0016 não mostra nem quebra nada', async () => {
  const { page, ctx, problemas } = await abrirConta({ ass: null });
  assert.equal(await page.locator('#assBox').count(), 0);
  assert.ok(await page.locator('[data-act="conta-baixar"]').isVisible());
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('limite diário: "Ver planos" só para quem pode assinar', async () => {
  for (const pode of [true, false]) {
    const st = { ass: { ...BASE, pode_assinar: pode }, limite: true, funcao: [] };
    const { page, ctx } = await abrir({ extras: [extras(st)] });
    await irPara(page, 'questoes');
    await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
    await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
    await page.locator('[data-plano="limite"]').waitFor();
    const b = page.locator('[data-ass="ver-planos"]');
    if (pode) { await b.click(); await page.locator('#assForm').waitFor(); assert.equal(await page.locator('[data-plano="limite"]').count(), 0); }
    else { await page.waitForTimeout(500); assert.equal(await b.count(), 0); }
    await ctx.close();
  }
});

test('assinatura: cabe no celular, sem rolagem lateral', async () => {
  const st = { ass: { ...BASE, pendente: PENDENTE }, funcao: [] };
  const { page, ctx } = await abrir({ extras: [extras(st)], contexto: { viewport: { width: 360, height: 740 } } });
  await page.locator('[data-act="conta-abrir"]:visible').first().click();
  await page.locator('#assBox').waitFor();
  await page.click('[data-act="ass-trocar"]');
  await page.locator('#assForm').waitFor();
  const vistos = new Set();   // Tab percorre o diálogo inteiro sem travar
  for (let i = 0; i < 25; i++) { await page.keyboard.press('Tab'); vistos.add(await page.evaluate(() => document.activeElement.id || document.activeElement.dataset.act || document.activeElement.dataset.ass || '')); }
  for (const x of ['assNome', 'assCpf', 'pagar', 'conta-fechar', 'conta-excluir']) assert.ok(vistos.has(x), 'foco chega em ' + x);
  const [sw, cw] = await page.locator('.conta-dlg').evaluate(e => [e.scrollWidth, e.clientWidth]);
  assert.ok(sw <= cw, `${sw} > ${cw}`);
  if (process.env.FOTO) await page.locator('#assBox').screenshot({ path: process.env.FOTO + '-conta.png' });
  await ctx.close();
});

/* ---------- painel ---------- */
async function abrirPainel(st) {
  const ex = async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: 'admin', versao_termos: '2026-12-18-rascunho' }]);
    if (p === '/rest/v1/rpc/configuracoes_publicas') return json(route, 200, { cobranca_ativa: false });
    if (p === '/rest/v1/rpc/admin_planos') return json(route, 200, []);
    if (p === '/rest/v1/rpc/admin_pagamentos') return st.pag ? json(route, 200, st.pag) : json(route, 404, { code: 'PGRST202', message: 'Could not find the function' });
    if (p === '/rest/v1/rpc/admin_definir_configuracao') { st.configs.push(body); st.pag.checkout_ativo = body.p_valor; return json(route, 200, { chave: body.p_chave, valor: body.p_valor }); }
  };
  st.configs = [];
  const r = await abrir({ extras: [ex] });
  await r.page.waitForSelector('#navAdmin');
  await r.page.goto(env.base + 'admin.html#planos');
  await r.page.waitForSelector('#blocoPagamentos');
  return r;
}
test('painel: ambiente, ligar/desligar checkout com confirmação e últimos avisos', async () => {
  const st = { pag: { ambiente: 'sandbox', checkout_ativo: false, assinaturas_renovando: 1, pedidos_pendentes: 2, eventos: [
    { id: 2, tipo: 'PAYMENT_CONFIRMED', resultado: 'valor_divergente', recebido_em: '2026-12-22T12:00:00Z', valor_centavos: 100, pagamento: 'pay_<b>', assinatura: 'sub_1' },
    { id: 1, tipo: 'PAYMENT_CREATED', resultado: 'registrado', recebido_em: '2026-12-22T11:00:00Z', pagamento: 'pay_1' }] } };
  const { page, ctx, problemas } = await abrirPainel(st);
  await page.waitForSelector('#pagSwitch');
  assert.equal(await page.getAttribute('#pagAmbiente', 'data-ambiente'), 'sandbox');
  assert.match(await page.innerText('#pagEventos tbody tr:first-child'), /Atenção: Valor menor que o do plano/);
  assert.match(await page.innerText('#pagEventos'), /pay_<b>/);
  await page.click('#pagSwitch'); await page.click('[data-dlg=nao]');
  assert.equal(st.configs.length, 0);
  await page.click('#pagSwitch');
  assert.match(await page.innerText('[role=dialog]'), /nenhum plano ativo tem preço/);
  await page.click('[data-dlg=sim]');
  await page.waitForSelector('#pagSwitch[aria-checked=true]');
  await page.click('#pagSwitch'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#pagSwitch[aria-checked=false]');
  assert.deepEqual(st.configs.map(c => [c.p_chave, c.p_valor]), [['checkout_ativo', true], ['checkout_ativo', false]]);
  assert.equal(await page.locator('#blocoPagamentos button').count(), 2, 'sem botão para produção');
  if (process.env.FOTO) await page.locator('#blocoPagamentos').screenshot({ path: process.env.FOTO + '-admin.png' });
  assert.deepEqual(problemas, []);
  await ctx.close();
});
test('painel: banco sem a 0016 explica o que falta', async () => {
  const { page, ctx, problemas } = await abrirPainel({ pag: null });
  await page.waitForSelector('#pagSem');
  assert.ok(await page.locator('#blocoCobranca').isVisible());
  assert.deepEqual(problemas, []);
  await ctx.close();
});
