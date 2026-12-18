// Testes E2E de planos e cotas (Sprint 3, migração 0009): plano em "Minha conta"
// (beta gratuito), aviso de limite diário vindo do responder() e banco sem a 0009.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const BETA = { plano: 'gratis', nome: 'Grátis', limites: { questoes_por_dia: 30 }, status: null, beta: true, ilimitado: true, uso_hoje: {} };
const GRATIS = { ...BETA, beta: false, ilimitado: false, uso_hoje: { questoes_por_dia: 30 } };
const LIMITE = { code: 'P0001', message: 'limite_plano: questoes_por_dia — limite de 30 no plano Grátis.', details: null, hint: '{"recurso": "questoes_por_dia", "limite": 30, "plano": "gratis"}' };

/* st.plano = resposta de rpc/plano_atual; st.limite = responder recusa com limite_plano;
   st.semGabarito = questões oficiais chegam sem gabarito (correção só no servidor). */
function planosExtras(st) {
  return async ({ route, p, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/auth/v1/token' && st.semGabarito) for (const q of db.oficiais) delete q.gab;
    if (p === '/rest/v1/rpc/plano_atual' && st.plano) return json(route, 200, st.plano);
    if (p === '/rest/v1/rpc/responder' && st.limite) { if (st.atraso) await new Promise(r => setTimeout(r, st.atraso)); return json(route, 400, LIMITE); }
    return undefined;
  };
}
const chamadas = (fake, rpc) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + rpc);

async function abrirConta(page) {
  await page.click('.acct [data-act="conta-abrir"]');
  await page.locator('[data-conta="painel"]').waitFor();
  return page.locator('#contaPlano').innerText();
}

test('planos: Minha conta mostra o beta gratuito (plano_atual chamado após o login)', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [planosExtras({ plano: BETA })] });
  assert.ok(await esperar(() => chamadas(fake, 'plano_atual').length >= 1), 'plano_atual chamado depois do login');
  assert.equal(await abrirConta(page), 'Beta gratuito — todos os recursos liberados');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: com cobrança ligada, Minha conta mostra o plano e o limite diário', async () => {
  const { page, ctx, problemas } = await abrir({ extras: [planosExtras({ plano: GRATIS })] });
  assert.match(await abrirConta(page), /^Grátis \(30 questões por dia\)$/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: limite diário do responder mostra aviso amigável e a resposta não conta', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [planosExtras({ plano: GRATIS, limite: true })] });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  const dlg = page.locator('[data-plano="limite"][role="dialog"]');
  await dlg.waitFor();
  assert.match(await dlg.innerText(), /Limite diário atingido/);
  assert.match(await dlg.innerText(), /30 questões novas/);
  assert.match(await dlg.innerText(), /não foi contada/);
  assert.equal(await dlg.locator('a').count(), 0, 'sem link de pagamento');
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['fgv-t-1']), undefined, 'resposta desfeita');
  assert.equal(await page.locator('#q-fgv-t-1 .qres').count(), 0);
  await page.click('[data-plano="limite"] [data-v2dlg="fechar"]');
  await dlg.waitFor({ state: 'detached' });
  await page.waitForTimeout(2000);   // a sincronização não manda a resposta recusada por outro caminho
  const sinc = chamadas(fake, 'sincronizar_respostas').flatMap(c => c.body.p_itens || []);
  assert.equal(sinc.filter(x => x.questao_id === 'fgv-t-1').length, 0);
  assert.equal(fake.db.respostas.size, 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: limite também na correção só pelo servidor (questão sem gabarito)', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [planosExtras({ plano: GRATIS, limite: true, semGabarito: true, atraso: 600 })] });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  assert.match(await page.locator('[data-act="q-answer"][data-id="ceb-t-1"]').innerText(), /Corrigindo/, 'caminho da correção no servidor');
  await page.locator('[data-plano="limite"][role="dialog"]').waitFor();
  assert.equal(chamadas(fake, 'responder').length, 1);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['ceb-t-1']), undefined);
  assert.equal(await page.locator('.toast.err').count(), 0, 'sem o aviso genérico de erro');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: banco sem a migração 0009 (plano_atual ausente) não quebra nada', async () => {
  const { page, ctx, fake, problemas } = await abrir({ semMigracao: true });
  assert.ok(await esperar(() => chamadas(fake, 'plano_atual').length >= 1));
  assert.equal(await abrirConta(page), 'Beta gratuito — todos os recursos liberados');
  assert.equal(chamadas(fake, 'plano_atual').length, 1, 'não insiste numa RPC ausente');
  await page.keyboard.press('Escape');
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres.ok');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: sincronização v2 grava o que cabe e mantém as pendentes da cota neste aparelho', async () => {
  const bloquear = new Set(['ceb-t-1']);
  const { page, ctx, fake } = await abrir({ v2: { bloquear }, extras: [planosExtras({ plano: GRATIS })] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  await page.evaluate(() => {   // duas respostas feitas sem passar pelo responder (ex.: backup importado)
    const S = window.__estudos.state, t = Date.now();
    S.qb.ans['fgv-t-1'] = { a: 'A', ok: false, ts: t, c: 0, e: 1 };
    S.qb.ans['ceb-t-1'] = { a: 'C', ok: false, ts: t, c: 0, e: 1 };
    window.__estudos.save();
  });
  await page.evaluate(() => window.__estudos.syncAguardar(8000));   // não fica esperando as pendentes da cota
  assert.ok(fake.db.respostas.has('fgv-t-1'), 'a que cabe na cota foi gravada');
  assert.ok(!fake.db.respostas.has('ceb-t-1'), 'a pendente não foi gravada');
  await page.locator('.toast', { hasText: /Limite diário do plano atingido: 1 resposta/ }).first().waitFor();
  assert.ok(await page.evaluate(() => !!window.__estudos.state.qb.ans['ceb-t-1']), 'continua neste aparelho');
  bloquear.clear();   // cota renovou
  const antes = fake.db.chamadasV2;
  await page.evaluate(() => { window.__estudos.state.profile = { ...(window.__estudos.state.profile || {}), nota: 'x' }; window.__estudos.save(); });
  await esperar(() => fake.db.respostas.has('ceb-t-1'), 8000);
  assert.ok(fake.db.chamadasV2 > antes);
  await ctx.close();
});
