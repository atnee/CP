// Testes E2E da revisão (Sprint 4, migração 0011): aba "Revisão" com a sessão
// "Revisar hoje" (questões uma a uma, resposta sempre pelo rpc/responder),
// caderno de erros com filtros e motivo do erro, resumo por matéria e banco
// sem a 0011 (aba some, nada quebra).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const AGORA = () => new Date().toISOString();
const ITENS = [
  { questao_id: 'fgv-t-1', materia: 'Ética', banca: 'FGV', orgao: 'OAB', ano: 2025, tipo: 'ME', enun: 'Qual alternativa está correta?', gab: 'B',
    estado: 'reaprendendo', reps: 3, lapsos: 2, ultima_nota: 1, proxima_revisao: AGORA(), ultima_revisao: AGORA(),
    motivo_erro: null, nota_motivo: null, recorrente: true, acertada_depois: false, dominada: false, devida: true },
  { questao_id: 'ceb-t-1', materia: 'Circuitos', banca: 'Cebraspe', orgao: 'CNJ', ano: 2024, tipo: 'CE', enun: 'A lei de Ohm relaciona tensão, corrente e resistência.', gab: 'C',
    estado: 'revisao', reps: 2, lapsos: 1, ultima_nota: 3, proxima_revisao: new Date(Date.now() + 5 * 864e5).toISOString(), ultima_revisao: AGORA(),
    motivo_erro: 'distracao', nota_motivo: 'li rápido', recorrente: false, acertada_depois: true, dominada: false, devida: false }
];
const RESUMO = [
  { materia: 'Ética', total: 1, recorrentes: 1, acertadas_depois: 0, dominadas: 0, devidas: 1 },
  { materia: 'Circuitos', total: 1, recorrentes: 0, acertadas_depois: 1, dominadas: 0, devidas: 1 }
];

/* st.devidas = ids devolvidos por revisoes_hoje */
function revExtras(st) {
  return async ({ route, p, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/rpc/resumo_erros') return json(route, 200, RESUMO);
    if (p === '/rest/v1/rpc/revisoes_hoje') {
      const rows = st.devidas.map(id => {
        const q = db.oficiais.find(x => x.id === id);
        return { ...q, situacao: 'ativa', marcada: 'A', acertou: false, acertos: 0, erros: 1, favorita: false, estado: 'aprendendo', lapsos: id === 'fgv-t-1' ? 2 : 1, reps: 1, recuperabilidade: 0.5, total_devidas: st.devidas.length };
      });
      return json(route, 200, rows);
    }
    if (p === '/rest/v1/rpc/caderno_erros') {
      const f = body.p_filtros || {};
      let itens = ITENS.filter(i => (!f.recorrentes || i.recorrente) && (!f.acertada_depois || i.acertada_depois) && (!f.materia || i.materia === f.materia)
        && (!f.motivo || (f.motivo === 'sem_motivo' ? !i.motivo_erro : i.motivo_erro === f.motivo)));
      return json(route, 200, { itens, total: itens.length, proximo_cursor: null, contagens: { total: 2, recorrentes: 1, acertadas_depois: 1, devidas: 1, dominadas: 0 } });
    }
    if (p === '/rest/v1/rpc/definir_motivo_erro') return json(route, 200, { questao_id: body.p_questao, motivo_erro: body.p_motivo, nota_motivo: body.p_nota });
    return undefined;
  };
}
const chamadas = (fake, rpc) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + rpc);

test('revisão: aba mostra resumo por matéria, caderno com recorrente e filtros', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [revExtras({ devidas: ['fgv-t-1'] })] });
  await page.locator('#side [data-act="tab"][data-tab="revisao"]').waitFor();
  await irPara(page, 'revisao');
  await page.locator('[data-rev="resumo"]').waitFor();
  const resumo = await page.locator('[data-rev="resumo"] tbody').innerText();
  assert.match(resumo, /Ética\s+1\s+1\s+0\s+1/);
  assert.match(await page.locator('[data-act="rev-iniciar"]').innerText(), /Revisar hoje \(2\)/);
  await page.locator('#rv-fgv-t-1').waitFor();
  assert.match(await page.locator('#rv-fgv-t-1').innerText(), /Recorrente · 2 erros/);
  assert.match(await page.locator('#rv-ceb-t-1').innerText(), /Acertou depois/);
  assert.equal(await page.locator('#rvm-ceb-t-1').inputValue(), 'distracao');
  assert.equal(await page.locator('#rvn-ceb-t-1').inputValue(), 'li rápido');
  // filtro "Só recorrentes" vai para o servidor
  await page.check('#revfRec');
  assert.ok(await esperar(() => chamadas(fake, 'caderno_erros').some(c => c.body.p_filtros.recorrentes === true)));
  await page.locator('#revLista #rv-fgv-t-1').waitFor();
  assert.equal(await page.locator('#revLista .rev-item').count(), 1);
  // filtro por motivo
  await page.uncheck('#revfRec');
  await page.selectOption('#revfMot', 'sem_motivo');
  assert.ok(await esperar(() => chamadas(fake, 'caderno_erros').some(c => c.body.p_filtros.motivo === 'sem_motivo')));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: motivo do erro e observação são gravados pelo definir_motivo_erro', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [revExtras({ devidas: [] })] });
  await irPara(page, 'revisao');
  await page.locator('#rvm-fgv-t-1').waitFor();
  assert.match(await page.locator('[data-act="rev-iniciar"]').innerText(), /Revisar hoje \(2\)/);
  await page.selectOption('#rvm-fgv-t-1', 'pegadinha');
  assert.ok(await esperar(() => chamadas(fake, 'definir_motivo_erro').length === 1));
  assert.deepEqual(chamadas(fake, 'definir_motivo_erro')[0].body, { p_questao: 'fgv-t-1', p_motivo: 'pegadinha', p_nota: null });
  await page.fill('#rvn-fgv-t-1', 'troquei sempre por nunca');
  await page.click('[data-act="rev-salvar"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'definir_motivo_erro').length === 2));
  assert.deepEqual(chamadas(fake, 'definir_motivo_erro')[1].body, { p_questao: 'fgv-t-1', p_motivo: 'pegadinha', p_nota: 'troquei sempre por nunca' });
  await page.locator('#rvs-fgv-t-1', { hasText: 'Salvo.' }).waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: observação salva durante uma gravação lenta não se perde', async () => {
  let lenta = true;
  const devagar = async ({ p }) => { if (p === '/rest/v1/rpc/definir_motivo_erro' && lenta) { lenta = false; await new Promise(r => setTimeout(r, 800)); } return undefined; };
  const { page, ctx, fake, problemas } = await abrir({ extras: [devagar, revExtras({ devidas: [] })] });
  await irPara(page, 'revisao');
  await page.locator('#rvm-fgv-t-1').waitFor();
  await page.selectOption('#rvm-fgv-t-1', 'pegadinha');          // começa a 1ª gravação (lenta)
  await page.fill('#rvn-fgv-t-1', 'texto novo');
  await page.click('[data-act="rev-salvar"][data-id="fgv-t-1"]');  // enquanto a 1ª não terminou
  assert.ok(await esperar(() => chamadas(fake, 'definir_motivo_erro').length === 2), 'grava de novo ao terminar a 1ª');
  assert.equal(chamadas(fake, 'definir_motivo_erro')[1].body.p_nota, 'texto novo');
  await page.locator('#rvs-fgv-t-1', { hasText: 'Salvo.' }).waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: "Revisar hoje" mostra uma questão por vez e responde pelo servidor', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [revExtras({ devidas: ['fgv-t-1', 'ceb-t-1'] })] });
  // já respondida antes (errada) na aba Questões: na revisão aparece de novo para responder
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="A"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.locator('#q-fgv-t-1 .qres').waitFor();
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 1));
  await irPara(page, 'revisao');
  await page.click('[data-act="rev-iniciar"]');
  await page.locator('#revSessao #q-fgv-t-1').waitFor();
  assert.match(await page.locator('#revSessao').innerText(), /Questão 1 de 2/);
  assert.equal(await page.locator('#revSessao .qres').count(), 0, 'questão aparece sem a resposta anterior');
  assert.equal(await page.locator('#revSessao #q-ceb-t-1').count(), 0, 'uma questão por vez');
  // erra de novo: corrigida no servidor (mesmo com gabarito no navegador) e pede o motivo
  await page.click('#revSessao [data-act="q-pick"][data-id="fgv-t-1"][data-l="C"]');
  await page.click('#revSessao [data-act="q-answer"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 2), 'resposta foi para rpc/responder');
  assert.deepEqual(chamadas(fake, 'responder')[1].body.p_resposta, 'C');
  await page.locator('#revSessao .qres.bad').waitFor();
  await page.locator('#revSessao #rvm-fgv-t-1').waitFor();
  await page.click('[data-act="rev-proxima"]');
  await page.locator('#revSessao #q-ceb-t-1').waitFor();
  assert.match(await page.locator('#revSessao').innerText(), /Questão 2 de 2/);
  await page.click('#revSessao [data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
  await page.click('#revSessao [data-act="q-answer"][data-id="ceb-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 3));
  await page.locator('#revSessao .qres.ok').waitFor();
  assert.equal(await page.locator('#revSessao [data-rev-motivo]').count(), 0, 'acerto não pede motivo');
  const resumos = chamadas(fake, 'resumo_erros').length;
  await page.click('[data-act="rev-proxima"]');
  await page.locator('#revSessao').waitFor({ state: 'detached' });
  assert.ok(await esperar(() => chamadas(fake, 'resumo_erros').length > resumos), 'resumo recarregado ao concluir');
  await page.locator('[data-rev="resumo"]').waitFor();
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['ceb-t-1'].ok), true);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: anotação e favorito do servidor aparecem na sessão sem passar por Questões', async () => {
  const pessoal = async ({ route, p, m, json }) => {
    if (p === '/rest/v1/anotacoes' && m === 'GET') { await json(route, 200, [{ questao_id: 'fgv-t-1', texto: 'nota antiga do servidor', atualizado_em: new Date().toISOString() }]); return true; }
    if (p === '/rest/v1/favoritos' && m === 'GET') { await json(route, 200, [{ questao_id: 'fgv-t-1' }]); return true; }
    return undefined;
  };
  const { page, ctx, fake, problemas } = await abrir({ extras: [pessoal, revExtras({ devidas: ['fgv-t-1'] })] });
  await irPara(page, 'revisao');
  await page.click('[data-act="rev-iniciar"]');
  await page.locator('#revSessao #q-fgv-t-1').waitFor();
  await page.click('#revSessao [data-act="v2-nota"][data-id="fgv-t-1"]');
  assert.equal(await page.inputValue('#qn-fgv-t-1 textarea'), 'nota antiga do servidor', 'anotação carregada antes de mostrar o cartão');
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/anotacoes' && c.m === 'POST').length, 0, 'não sobrescreve a anotação do servidor');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: resposta na aba Questões atualiza resumo e caderno ao voltar para Revisão', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [revExtras({ devidas: [] })] });
  await irPara(page, 'revisao');
  await page.locator('[data-rev="resumo"]').waitFor();
  const r0 = chamadas(fake, 'resumo_erros').length, c0 = chamadas(fake, 'caderno_erros').length;
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="A"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 1));
  await page.locator('#q-fgv-t-1 .qres').waitFor();
  await irPara(page, 'revisao');
  assert.ok(await esperar(() => chamadas(fake, 'resumo_erros').length > r0), 'resumo pedido de novo');
  assert.ok(await esperar(() => chamadas(fake, 'caderno_erros').length > c0), 'caderno pedido de novo');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('revisão: banco sem a migração 0011 esconde a aba e não quebra', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  assert.ok(await esperar(() => chamadas(fake, 'resumo_erros').length >= 1));
  await page.locator('#side [data-act="tab"][data-tab="revisao"]').waitFor({ state: 'detached' });
  await page.evaluate(() => { location.hash = '#revisao'; });
  await page.locator('[data-rev="indisponivel"]').waitFor();
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.locator('#q-fgv-t-1 .qres.ok').waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});
