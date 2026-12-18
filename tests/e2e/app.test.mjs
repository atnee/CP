// Testes E2E de regressão do app (index.html) com o Supabase simulado.
// Rodar: node --test tests/e2e/   (precisa do pacote "playwright" e do Chromium)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFile, mkdtemp } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { env, abrir, esperar, irPara } from './_infra.mjs';

test('login, banco de questões e filtros', async () => {
  const { page, ctx, problemas, externos } = await abrir();
  await irPara(page, 'questoes');
  await page.waitForSelector('.qcard');
  assert.equal(await page.locator('.qcard').count(), 2);
  await page.selectOption('select[data-qf="banca"]', 'Cebraspe');
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 1);
  assert.match(await page.locator('.qcard').first().innerText(), /lei de Ohm/);
  assert.deepEqual(problemas, []); assert.deepEqual(externos, [], 'nenhum script/CDN de terceiros');
  await ctx.close();
});

test('responder usa a correção do servidor (responder)', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você acertou/);
  await page.waitForFunction(() => window.__estudos.state.qb.ans['fgv-t-1']?.c === 1);
  const rpc = fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/responder');
  assert.equal(rpc.length, 1);
  const { p_tempo_ms, ...corpo } = rpc[0].body;   // resolução v2: tempo gasto vai junto (parâmetro opcional desde a 0002)
  assert.deepEqual(corpo, { p_questao_id: 'fgv-t-1', p_resposta: 'B' }); assert.ok(Number.isInteger(p_tempo_ms) && p_tempo_ms >= 0);
  await page.waitForTimeout(1800);   // deixa a sincronização rodar
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/respostas' && c.m === 'POST').length, 0, 'não grava respostas direto');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('resposta lenta do servidor não conta em dobro', async () => {
  const { page, ctx, fake, problemas } = await abrir({ atrasoResponder: 3000 });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => fake.db.respostas.has('fgv-t-1'), 8000));
  await page.waitForTimeout(2500);
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/sincronizar_respostas').length, 0, 'resposta em andamento não vai pela sincronização');
  assert.equal(fake.db.respostas.get('fgv-t-1').acertos, 1);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['fgv-t-1'].c), 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

for (const [nome, opts] of [['servidor lento', { atrasoResponder: 2500 }], ['correção termina no meio da sincronização', { atrasoResponder: 2000, atrasoEstado: 2000 }]])
test(`refazer e responder de novo (${nome}): nada se perde`, async () => {
  const { page, ctx, fake, problemas } = await abrir(opts);
  await irPara(page, 'questoes');
  for (let i = 0; i < 2; i++) {
    await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
    await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
    if (i === 0) await page.click('[data-act="q-redo"][data-id="fgv-t-1"]');
  }
  assert.ok(await esperar(() => (fake.db.respostas.get('fgv-t-1')?.acertos || 0) === 2, 10000), 'servidor fica com 2 acertos');
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/responder').length, 1, 'segunda resposta vai pela sincronização');
  await page.waitForTimeout(3000);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['fgv-t-1'].c), 2, 'resposta antiga do servidor não sobrescreve a nova');
  assert.equal(fake.db.respostas.get('fgv-t-1').acertos, 2);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('compatível com banco ainda sem a migração 0002', async () => {
  const { page, ctx, fake, problemas } = await abrir({ semMigracao: true });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="E"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  assert.match(await page.locator('#q-ceb-t-1 .qres').innerText(), /Você errou/);
  assert.ok(await esperar(() => fake.db.respostas.has('ceb-t-1')), 'sincronizou pela tabela antiga');
  assert.equal(fake.db.respostas.get('ceb-t-1').acertou, false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('importar questão própria (ID u-…) e sincronizar', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await irPara(page, 'questoes');
  await page.click('[data-act="q-imp-toggle"]');
  await page.fill('#qImpText', 'Banca: FGV | Matéria: Teste\nQuanto é 2 + 2?\nA) 3\nB) 4\nC) 5\nGabarito: B');
  await page.click('#qImpSave:not([disabled])');
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 3);
  assert.ok(await esperar(() => fake.db.minhas.length === 1), 'questão própria sincronizada'); assert.match(fake.db.minhas[0].id, /^u-/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('importar edital em PDF (pdf.js do próprio site, com CSP)', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'edital-'));
  const gerador = await env.browser.newPage();
  await gerador.setContent(`<pre style="font:14px sans-serif">LÍNGUA PORTUGUESA
1 Compreensão e interpretação de textos.
2 Ortografia oficial.
CIRCUITOS ELÉTRICOS
1 Leis de Kirchhoff.
2 Teoremas de Thévenin e Norton.</pre>`);
  const pdf = join(dir, 'edital.pdf'); await writeFile(pdf, await gerador.pdf()); await gerador.close();
  const { page, ctx, problemas, externos } = await abrir();
  await irPara(page, 'editais');
  await page.click('[data-act="imp-toggle"]');
  await page.setInputFiles('#edFile', pdf);
  await page.waitForSelector('#impSave:not([disabled])', { timeout: 15000 });
  const prev = await page.locator('#impPreview').innerText();
  assert.match(prev, /2 disciplinas e 4 assuntos/); assert.match(prev, /CIRCUITOS ELÉTRICOS/);
  assert.deepEqual(problemas, []); assert.deepEqual(externos, []);
  await ctx.close();
});
