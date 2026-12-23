// Testes E2E do painel de desempenho (Sprint 4): KPIs de 1ª tentativa x repetições,
// gráficos SVG com tabela, calendário de estudo, grupos do pior para o melhor com
// aviso de amostra pequena, seletor de período, estado vazio e banco sem a migração 0012.
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const addDias = (s, n) => { const d = new Date(s + 'T12:00:00'); d.setDate(d.getDate() + n); return d.toISOString().slice(0, 10); };

/* payload no formato de meu_desempenho() (0012), coerente com o período pedido */
function payload(body, vazio = false) {
  const de = body.p_de, ate = body.p_ate, dias = Math.round((new Date(ate) - new Date(de)) / 864e5) + 1;
  const grupo = (nome, n, n1, ac1, ic, peq) => ({ nome, n, questoes: n1, acertos: ac1, taxa_geral: +(ac1 / n).toFixed(4), primeiras: n1, acertos_primeira: ac1, taxa_primeira: +(ac1 / n1).toFixed(4), ic95_primeira: ic, amostra_pequena: peq });
  if (vazio) return {
    versao: 1, fuso: 'America/Sao_Paulo', teto_tempo_ms: 600000, amostra_minima: 10, hoje: ate, periodo: { de, ate, dias },
    totais: { tentativas: 0, questoes_unicas: 0, acertos: 0, erros: 0, taxa_acerto: null, primeira: { n: 0, acertos: 0, taxa: null, ic95: null }, repeticao: { n: 0, acertos: 0, taxa: null, ic95: null }, tempo: { n_com_tempo: 0, medio_ms: null, mediana_ms: null }, horas_estudo: 0 },
    estado_atual: { questoes_respondidas: 0, ultima_certa: 0, ultima_errada: 0 }, por_dia: [], calendario: { de: addDias(ate, -118), ate, dias: [] },
    por_materia: [], por_banca: [], por_area: [], sequencia: { atual: 0, maior: 0, estudou_hoje: false, dias_estudados_30: 0 },
    comparacao: { anterior: { tentativas: 0, taxa_acerto: null, taxa_primeira: null }, atual: {}, delta: { tentativas: 0, taxa_acerto_pp: null, taxa_primeira_pp: null } }
  };
  return {
    versao: 1, fuso: 'America/Sao_Paulo', teto_tempo_ms: 600000, amostra_minima: 10, hoje: ate, periodo: { de, ate, dias },
    totais: { tentativas: 18, questoes_unicas: 16, acertos: 14, erros: 4, taxa_acerto: 0.7778,
      primeira: { n: 13, acertos: 9, taxa: 0.6923, ic95: [0.4237, 0.8732] }, repeticao: { n: 5, acertos: 5, taxa: 1, ic95: [0.5655, 1] },
      tempo: { n_com_tempo: 11, medio_ms: 109091, mediana_ms: 60000 }, horas_estudo: 0.33 },
    estado_atual: { questoes_respondidas: 20, ultima_certa: 17, ultima_errada: 3 },
    por_dia: [
      { dia: ate, tentativas: 10, acertos: 7, primeiras: 10, acertos_primeira: 7, taxa_primeira: 0.7 },
      { dia: addDias(ate, -2), tentativas: 8, acertos: 7, primeiras: 3, acertos_primeira: 2, taxa_primeira: 0.6667 }
    ],
    calendario: { de: addDias(ate, -118), ate, dias: [{ dia: addDias(ate, -2), n: 8 }, { dia: ate, n: 10 }, { dia: addDias(ate, -100), n: 2 }] },
    por_materia: [   // fora de ordem de propósito: o site ordena do pior para o melhor
      grupo('Português', 4, 1, 1, [0.2065, 1], true),
      grupo('Matemática', 10, 10, 7, [0.3968, 0.8922], false),
      grupo('Direito Constitucional', 4, 2, 1, [0.0945, 0.9055], true)
    ],
    por_banca: [grupo('FGV', 4, 1, 1, [0.2065, 1], true), grupo('CESPE', 4, 2, 1, [0.0945, 0.9055], true)],
    por_area: [grupo('Exatas', 10, 10, 7, [0.3968, 0.8922], false)],
    sequencia: { atual: 3, maior: 5, estudou_hoje: true, dias_estudados_30: 8 },
    comparacao: { anterior: { de: addDias(de, -dias), ate: addDias(de, -1), tentativas: 2, taxa_acerto: 0, primeiras: 2, taxa_primeira: 0 },
      atual: {}, delta: { tentativas: 16, taxa_acerto_pp: 77.8, taxa_primeira_pp: 69.2 } }
  };
}
function backend(est = {}) {
  est.pedidos = [];
  const handler = async ({ route, p, body, json, opts }) => {
    if (p === '/rest/v1/rpc/meu_desempenho_edital' && !est.sem0027) {
      est.pedidos.push(body); const nomes = body.p_disciplinas, mat = nomes.includes('Matemática') ? ['Matemática'] : [];
      await json(route, 200, { ...payload(body, !mat.length), edital: { materias: mat, sem_correspondencia: nomes.filter(n => !mat.includes(n)) } });
      return true;
    }
    if (p !== '/rest/v1/rpc/meu_desempenho' || opts.semMigracao) return undefined;   // sem a 0012: o padrão responde 404
    est.pedidos.push(body);
    await json(route, 200, payload(body, est.vazio));
    return true;
  };
  return { est, extras: [handler] };
}
async function abrirDes(est = {}, opts = {}) {
  const b = backend(est);
  const r = await abrir({ ...opts, extras: b.extras });
  await irPara(r.page, 'desempenho');
  return { ...r, est: b.est };
}

test('desempenho: KPIs de 1ª tentativa x repetições, calendário e grupos do pior para o melhor', async () => {
  const { page, ctx, est, problemas } = await abrirDes({}, { contexto: { timezoneId: 'America/Sao_Paulo' } });   // mesmo dia do banco a qualquer hora
  await page.waitForSelector('#desKpis');
  const hoje = await page.evaluate(() => window.__estudos.today());
  assert.deepEqual(est.pedidos[0], { p_de: addDias(hoje, -29), p_ate: hoje }, 'padrão: 30 dias até hoje');
  assert.match(await page.textContent('#desKpiPrimeira'), /69%.*9 de 13 questões inéditas.*IC 95% 42–87%/s);
  assert.match(await page.textContent('#desKpiPrimeira'), /↑ \+69,2 p\.p\. vs\. 30 dias anteriores/);
  assert.match(await page.textContent('#desKpiRepeticao'), /100%.*5 de 5 respostas repetidas/s);
  assert.match(await page.textContent('#desKpiTempo'), /1 min 00 s/);
  assert.match(await page.textContent('#desKpiSeq'), /3 dias.*recorde 5 dias/s);
  assert.match(await page.textContent('#desKpiRevisar'), /3/);
  // calendário: 119 dias, níveis pela quantidade, rótulo acessível
  assert.equal(await page.locator('#desHeat span[data-dia]').count(), 119);
  assert.equal(await page.getAttribute(`#desHeat span[data-dia="${hoje}"]`, 'class'), 'l4 hoje');
  assert.equal(await page.getAttribute(`#desHeat span[data-dia="${addDias(hoje, -2)}"]`, 'aria-label'), `${addDias(hoje, -2).split('-').reverse().join('/')}: 8 respostas`);
  assert.equal(await page.getAttribute(`#desHeat span[data-dia="${addDias(hoje, -1)}"]`, 'data-n'), '0');
  // grupos: pior acerto em 1ª primeiro, aviso de amostra pequena, intervalo
  const nomes = await page.$$eval('#desTabGrupos tbody tr', trs => trs.map(t => t.dataset.nome));
  assert.deepEqual(nomes, ['Direito Constitucional', 'Matemática', 'Português']);
  const linhas = await page.$$eval('#desTabGrupos tbody tr', trs => trs.map(t => t.textContent.replace(/\s+/g, ' ')));
  assert.match(linhas[0], /50% \(9–91%\).*amostra pequena/);
  assert.doesNotMatch(linhas[1], /amostra pequena/);
  assert.match(linhas[1], /70% \(40–89%\)/);
  await page.click('[data-act="des-grupo"][data-v="banca"]');
  assert.deepEqual(await page.$$eval('#desTabGrupos tbody tr', trs => trs.map(t => t.dataset.nome)), ['CESPE', 'FGV']);
  // gráficos acessíveis + tabela
  assert.equal(await page.getAttribute('#desGrafVol', 'role'), 'img');
  assert.match(await page.textContent('#desGrafVol title#desGvT'), /Respostas por dia/);
  assert.equal(await page.locator('#desGrafVol rect.des-bar').count(), 2);
  assert.equal(await page.locator('#desGrafTaxa circle.pt').count(), 2);
  assert.equal(await page.locator('#desTabDias').count(), 0);
  await page.click('[data-act="des-tabela"]');
  assert.equal(await page.getAttribute('[data-act="des-tabela"]', 'aria-expanded'), 'true');
  assert.equal(await page.locator('#desTabDias tbody tr').count(), 2);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: seletor de período pede ao servidor as datas certas', async () => {
  const { page, ctx, est, problemas } = await abrirDes();
  await page.waitForSelector('#desKpis');
  // o banco agrupa por dia de Brasília: o período usa a data de lá, não a do navegador
  const hoje = await page.evaluate(() => new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Sao_Paulo', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date()));
  assert.equal(est.pedidos[0].p_ate, hoje);
  await page.click('[data-act="des-periodo"][data-v="7"]');
  assert.ok(await esperar(() => est.pedidos.length === 2));
  assert.deepEqual(est.pedidos[1], { p_de: addDias(hoje, -6), p_ate: hoje });
  await page.waitForFunction(() => /vs\. 7 dias anteriores/.test(document.querySelector('#desKpiPrimeira')?.textContent || ''));
  assert.equal(await page.getAttribute('[data-act="des-periodo"][data-v="7"]', 'aria-pressed'), 'true');
  assert.equal(await page.locator('#desGrafVol rect.des-bar').count(), 2);
  await page.click('[data-act="des-periodo"][data-v="90"]');
  assert.ok(await esperar(() => est.pedidos.length === 3));
  assert.deepEqual(est.pedidos[2], { p_de: addDias(hoje, -89), p_ate: hoje });
  await page.waitForFunction(() => /vs\. 90 dias anteriores/.test(document.querySelector('#desKpiPrimeira')?.textContent || ''));
  // voltar para um período já visto pede de novo (dados podem ter mudado), sem erros
  await page.click('[data-act="des-periodo"][data-v="30"]');
  assert.ok(await esperar(() => est.pedidos.length === 4));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: datas em Brasília mesmo com o navegador em outro fuso', async () => {
  const { page, ctx, est, problemas } = await abrirDes({}, { contexto: { timezoneId: 'Pacific/Kiritimati' } });
  await page.waitForSelector('#desKpis');
  const br = await page.evaluate(() => new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Sao_Paulo', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date()));
  assert.equal(est.pedidos[0].p_ate, br);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: recarregar a página mantém a aba, mesmo sem edital', async () => {
  const { page, ctx, est, problemas } = await abrirDes();
  await page.waitForSelector('#desKpis');
  assert.equal(await page.evaluate(() => window.__estudos.state.editais.length), 0);
  await page.reload();
  await page.waitForSelector('#desKpis');
  assert.match(page.url(), /#desempenho$/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: nova resposta faz o painel pedir os números de novo', async () => {
  const { page, ctx, est, fake, problemas } = await abrirDes();
  await page.waitForSelector('#desKpis');
  const n0 = est.pedidos.length;
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.locator('#q-fgv-t-1 .qres').waitFor();
  await irPara(page, 'desempenho');
  assert.ok(await esperar(() => est.pedidos.length > n0), 'pediu meu_desempenho de novo');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: sem tentativas mostra estado vazio, sem números inventados', async () => {
  const { page, ctx, problemas } = await abrirDes({ vazio: true });
  await page.waitForSelector('#desVazio');
  assert.match(await page.textContent('#desVazio'), /ainda não respondeu questões/);
  assert.equal(await page.locator('#desKpis').count(), 0);
  assert.equal(await page.locator('#desGrafVol').count(), 0);
  await page.click('#desVazio [data-act="tab"][data-tab="questoes"]');
  assert.equal(await page.evaluate(() => window.__estudos.ui.tab), 'questoes');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho: banco sem a migração 0012 mostra aviso e o resumo local', async () => {
  const { page, ctx, problemas } = await abrirDes({}, { semMigracao: true });
  await page.waitForSelector('#desAusente');
  assert.match(await page.textContent('#desAusente'), /ainda indisponível/);
  assert.match(await page.textContent('#desAusente'), /ainda não respondeu questões neste navegador/);
  // responde uma questão (fluxo antigo) e o resumo local passa a contar
  await page.evaluate(() => { window.__estudos.state.qb.ans['fgv-t-1'] = { a: 'A', ok: false, ts: Date.now(), c: 0, e: 1 }; window.__estudos.render(); });
  await page.waitForSelector('#desAusente .des-kpis');
  assert.match(await page.textContent('#desAusente'), /Para revisar\s*1/);
  assert.equal(await page.evaluate(() => window.__estudos.des.ausente), true);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

/* edital mínimo, como o importador grava */
const porEdital = (page, id, nome, disciplinas) => page.evaluate(([id, nome, ds]) => {
  const { state, render } = window.__estudos;
  if (!state.editais.some(e => e.id === id)) state.editais.push({ id, name: nome, cargo: '', banca: '', examDate: '', createdAt: Date.now(), disciplinas: ds.map(n => ({ nome: n, bloco: '' })), assuntos: ds.map((n, i) => ({ key: 'k' + i, texto: 'Assunto ' + i, d: i })), prog: {}, notes: {}, errs: [] });
  state.activeId = id; render();
}, [id, nome, disciplinas]);

test('desempenho por edital: recorte pelas matérias, troca de edital e volta para a conta inteira', async () => {
  const { page, ctx, est, problemas } = await abrirDes();
  await page.waitForSelector('#desKpis');
  assert.equal(await page.locator('[data-act="des-escopo"]').count(), 0, 'sem edital não há o que escolher');
  assert.match(await page.textContent('#desEscopo'), /todas as questões da sua conta/);
  await porEdital(page, 'e1', 'TJ <b>Teste</b>', ['Matemática', 'Culinária']);
  assert.equal(await page.textContent('[data-act="des-escopo"][data-v="edital"]'), 'TJ <b>Teste</b>');
  assert.equal(await page.getAttribute('[data-act="des-escopo"][data-v="conta"]', 'aria-pressed'), 'true');
  const n = est.pedidos.length;
  await page.click('[data-act="des-escopo"][data-v="edital"]');
  await page.waitForSelector('#desMats');
  assert.equal(est.pedidos.length, n + 1);
  assert.deepEqual(est.pedidos.at(-1).p_disciplinas, ['Matemática', 'Culinária']);
  assert.match(await page.textContent('#desEscopo'), /Conta 1 matéria do banco/);
  assert.match(await page.textContent('#desMats'), /Contadas: Matemática\..*Sem matéria igual no banco: Culinária\./s);
  assert.match(await page.textContent('#desKpiSeq'), /seguidos nestas matérias/);
  await porEdital(page, 'e2', 'Outro', ['Culinária']);
  await page.waitForSelector('#desVazio');
  assert.deepEqual(est.pedidos.at(-1).p_disciplinas, ['Culinária']);
  assert.match(await page.textContent('#desView'), /Nenhuma disciplina deste edital tem o nome.*Sem matéria em comum/s);
  await page.click('[data-act="des-escopo"][data-v="conta"]');
  await page.waitForSelector('#desKpis');
  assert.ok(!('p_disciplinas' in est.pedidos.at(-1)));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('desempenho por edital: banco sem a 0027 volta para a conta inteira e avisa', async () => {
  const { page, ctx, problemas } = await abrirDes({ sem0027: true });
  await page.waitForSelector('#desKpis');
  await porEdital(page, 'e1', 'TJ', ['Matemática']);
  await page.click('[data-act="des-escopo"][data-v="edital"]');
  await page.waitForFunction(() => /ainda não está disponível/.test(document.body.textContent));
  await page.waitForSelector('#desKpis');
  assert.equal(await page.locator('[data-act="des-escopo"]').count(), 0);
  assert.equal(await page.evaluate(() => window.__estudos.des.ausente), false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
