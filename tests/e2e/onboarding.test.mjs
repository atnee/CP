// Testes E2E do onboarding (Sprint 5): cartão de 3 passos na primeira entrada de uma conta
// sem respostas e sem editais; área de interesse (opcoes_filtros ou banco local), meta diária
// no perfil (sincroniza) e "Resolver minhas primeiras questões" abrindo Questões filtrada.
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, env } from './_infra.mjs';

/* RPCs mínimas da 0004 (busca no servidor) para o modo servidor */
function rpcsBusca(est) {
  est.filtros = [];
  return async ({ route, p, body, db, json }) => {
    const filtrar = f => db.oficiais.filter(q => !f.area || q.area === f.area);
    if (p === '/rest/v1/rpc/opcoes_filtros') {
      await json(route, 200, db.oficiais.map(q => ({ src: 'oficial', area: q.area, banca: q.banca, prova: q.prova, materia: q.materia, ano: q.ano, tipo: q.tipo, total: 1, respondidas: 0, acertadas: 0 })));
      return true;
    }
    if (p === '/rest/v1/rpc/buscar_questoes') {
      est.filtros.push(body.p_filtros);
      await json(route, 200, filtrar(body.p_filtros || {}).map(q => ({ ...q, gab: null, obs: null, marcada: null, acertou: null, acertos: null, erros: null, favorita: false, proximo_cursor: q.id })));
      return true;
    }
    if (p === '/rest/v1/rpc/contar_questoes') { await json(route, 200, filtrar(body.p_filtros || {}).length); return true; }
    return undefined;
  };
}
const syncOk = page => page.waitForSelector('#syncState[data-st="ok"]');

test('onboarding: aparece na primeira entrada, conclui, aplica o filtro e não volta depois de recarregar', async () => {
  const est = {};
  const { page, ctx, fake, problemas, externos } = await abrir({ extras: [rpcsBusca(est)] });
  try {
    await page.waitForSelector('#onbCard');
    // continua com as boas-vindas de antes (importar edital) e uma só h1
    assert.equal(await page.locator('[data-act="go-import"]').count(), 1);
    assert.equal(await page.locator('#view h1').count(), 1);
    // áreas vêm de opcoes_filtros (modo servidor)
    const areas = await page.$$eval('input[name="onbArea"]', i => i.map(x => x.value));
    assert.deepEqual(areas, ['', 'Direito', 'Engenharia Elétrica']);
    // só teclado: escolhe Direito, define a meta e inicia
    await page.focus('input[name="onbArea"][value=""]');
    await page.keyboard.press('ArrowRight');
    assert.equal(await page.locator('input[name="onbArea"][value="Direito"]').isChecked(), true);
    await page.fill('#onbMeta', '15');
    await page.focus('[data-act="onb-iniciar"]');
    await page.keyboard.press('Enter');
    await page.waitForSelector('#onbCard', { state: 'detached' });
    const st = await page.evaluate(() => ({ tab: window.__estudos.ui.tab, qf: window.__estudos.ui.qf, pr: window.__estudos.state.profile }));
    assert.equal(st.tab, 'questoes');
    assert.equal(st.qf.area, 'Direito');
    assert.equal(st.pr.metaQuestoesDia, 15);
    assert.equal(st.pr.areaInteresse, 'Direito');
    assert.ok(await esperar(() => est.filtros.some(f => f && f.area === 'Direito')), 'busca enviada com a área escolhida');
    assert.ok(await esperar(() => fake.db.estado && fake.db.estado.dados.profile.metaQuestoesDia === 15), 'meta sincronizada no estado_usuario');
    const marca = await page.evaluate(id => localStorage.getItem('estudosConcurso.onboarding.' + id), '11111111-1111-1111-1111-111111111111');
    assert.match(marca, /concluido/);
    // recarrega no Dashboard: não aparece mais
    await page.goto(env.base + '#dashboard');
    await syncOk(page);
    await page.waitForSelector('[data-act="go-import"]');
    await page.waitForTimeout(300);
    assert.equal(await page.locator('#onbCard').count(), 0);
    assert.deepEqual(problemas, []);
    assert.deepEqual(externos, []);
  } finally { await ctx.close(); }
});

test('onboarding: sem a 0004 usa as áreas do banco local; dispensar pelo teclado não mostra de novo', async () => {
  const { page, ctx, problemas } = await abrir();   // sem opcoes_filtros: modo antigo (banco inteiro)
  try {
    await page.waitForSelector('#onbCard');
    const areas = await page.$$eval('input[name="onbArea"]', i => i.map(x => x.value));
    assert.deepEqual(areas, ['', 'Direito', 'Engenharia Elétrica']);
    await page.focus('#onbCard .onb-foot [data-act="onb-dispensar"]');
    await page.keyboard.press('Enter');
    await page.waitForSelector('#onbCard', { state: 'detached' });
    assert.equal(await page.evaluate(() => document.activeElement && document.activeElement.dataset.act), 'go-import', 'foco volta para a ação principal');
    assert.equal(await page.evaluate(() => window.__estudos.state.profile.metaQuestoesDia), undefined, 'dispensar não grava meta');
    await page.reload();
    await syncOk(page);
    await page.waitForSelector('[data-act="go-import"]');
    await page.waitForTimeout(300);
    assert.equal(await page.locator('#onbCard').count(), 0);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});

test('onboarding: conta que já tem respostas no servidor não vê o cartão', async () => {
  const est = {};
  const { page, ctx, problemas } = await abrir({
    extras: [rpcsBusca(est), async ({ db }) => {
      if (!db.respostas.size) db.respostas.set('fgv-t-1', { questao_id: 'fgv-t-1', marcada: 'B', acertou: true, acertos: 1, erros: 0, respondida_em: new Date().toISOString() });
      return undefined;
    }]
  });
  try {
    await syncOk(page);
    await page.waitForSelector('[data-act="go-import"]');
    await page.waitForTimeout(400);
    assert.equal(await page.evaluate(() => Object.keys(window.__estudos.state.qb.ans).length), 1);
    assert.equal(await page.locator('#onbCard').count(), 0);
    assert.deepEqual(problemas, []);
  } finally { await ctx.close(); }
});
