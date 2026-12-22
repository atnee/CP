// Testes E2E do relatório de simulado (Sprint 7, migração 0020): refazer com as mesmas
// questões (aviso das que saíram), comparação entre tentativas, troca da tentativa
// comparada, rever questão, evolução entre provas diferentes, impressão, celular,
// erros do servidor e banco sem a migração (tela de resultado como antes).
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const CEB = { codigo: 'cebraspe', nome: 'Cebraspe (um erro anula um acerto)', penalidade: 1, em_branco_permitido: true };
const PAD = { codigo: 'padrao', nome: 'Padrão (sem penalidade)', penalidade: 0, em_branco_permitido: true };
const Q = [1, 2, 3, 4, 5].map(n => ({ questao_id: 'rq' + n, area: 'Direito', banca: 'Cebraspe', ano: 2024, materia: n < 4 ? 'Constitucional' : 'Penal', tipo: 'CE',
  enun: n === 2 ? 'Item 2 <img src=x onerror="window.__xss=1"> com HTML.' : `Item ${n} do banco.`, alts: null, gab: 'C', obs: 'Comentário ' + n, img: [] }));
const T = d => new Date(Date.UTC(2026, 11, d, 15)).toISOString();

/* servidor simulado no formato das RPCs da 0014 + 0020. resp: letras por questão ('-' = em branco) */
function backend(est = {}) {
  est.chamadas = []; est.sims = new Map(); est.saiu = est.saiu || new Set();
  const novo = (id, { dia, resp, regra = CEB, grupo = null, titulo = 'Treino', ordem = Q.map(q => q.questao_id), status = 'finalizado' }) => {
    const s = { id, titulo, regra, grupo, status, iniciado_em: T(dia), qs: ordem.map((qid, i) => ({ ...Q.find(q => q.questao_id === qid), ordem: i + 1, resposta: resp && resp[qid] !== '-' ? resp[qid] || null : null, marcada_revisao: false })) };
    est.sims.set(id, s); return s;
  };
  est.novo = novo;
  const sit = q => !q.resposta ? 'branco' : q.resposta === q.gab ? 'certa' : 'errada';
  const cab = s => ({ id: s.id, titulo: s.titulo, status: s.status, regra: s.regra.codigo, regra_nome: s.regra.nome, penalidade: s.regra.penalidade, em_branco_permitido: true, pesos: {}, proporcional: false,
    quantidade: s.qs.length, duracao_min: null, prazo_em: null, iniciado_em: s.iniciado_em, finalizado_em: s.status === 'finalizado' ? s.iniciado_em : null, agora: new Date().toISOString(), ...(est.antigo ? {} : { grupo_id: s.grupo }) });
  const conta = qs => ({ total: qs.length, acertos: qs.filter(q => sit(q) === 'certa').length, erros: qs.filter(q => sit(q) === 'errada').length, brancos: qs.filter(q => sit(q) === 'branco').length });
  const res = s => {
    const c = conta(s.qs), liq = c.acertos - s.regra.penalidade * c.erros;
    return { versao: 1, regra: s.regra, ...c, nota_bruta: c.acertos, nota_liquida: liq, nota_maxima: c.total, percentual_liquido: +(liq / c.total).toFixed(4), nota_ponderada: liq, nota_ponderada_maxima: c.total,
      percentual_ponderado: +(liq / c.total).toFixed(4), tempo_s: 600, encerrado_por: 'usuario', contabilizadas: c.total, nao_contabilizadas: 0,
      por_materia: [...new Set(s.qs.map(q => q.materia))].sort().map(m => { const k = conta(s.qs.filter(q => q.materia === m)); const l = k.acertos - s.regra.penalidade * k.erros; return { materia: m, peso: 1, ...k, nota_liquida: l, nota_ponderada: l, maximo_ponderado: k.total }; }) };
  };
  const resumo = s => { const r = res(s); return { id: s.id, titulo: s.titulo, iniciado_em: s.iniciado_em, finalizado_em: s.iniciado_em, regra: r.regra, total: r.total, acertos: r.acertos, erros: r.erros, brancos: r.brancos,
    nota_liquida: r.nota_liquida, nota_maxima: r.nota_maxima, percentual_liquido: r.percentual_liquido, percentual_bruto: +(r.acertos / r.total).toFixed(4), tempo_s: r.tempo_s }; };
  const grupo = s => s.grupo || s.id;
  const relatorio = (s, com) => {
    const fin = [...est.sims.values()].filter(x => x.status === 'finalizado').sort((a, b) => a.iniciado_em < b.iniciado_em ? -1 : 1);
    const ts = fin.filter(x => grupo(x) === grupo(s)), i = ts.indexOf(s);
    const c = com ? est.sims.get(com) : ts[i - 1] || ts[i + 1];
    let comparacao = null;
    if (c) {
      const [a, d] = ts.indexOf(c) < i ? [c, s] : [s, c];
      const questoes = a.qs.filter(q => d.qs.some(x => x.questao_id === q.questao_id)).map(q => {
        const o = d.qs.find(x => x.questao_id === q.questao_id), x = sit(q), y = sit(o);
        return { questao_id: q.questao_id, tipo: 'CE', materia: q.materia, trecho: q.enun, ordem: s === a ? q.ordem : o.ordem, ordem_antes: q.ordem, ordem_depois: o.ordem, antes: x, depois: y,
          mudanca: y === 'certa' ? (x === 'certa' ? 'manteve_certo' : 'melhorou') : x === 'certa' ? 'piorou' : x === 'errada' && y === 'errada' ? 'manteve_errado' : 'branco' };
      }).sort((m, n) => m.ordem - n.ordem);
      const n = m => questoes.filter(q => q.mudanca === m).length, lado = (qs, k) => ({ acertos: qs.filter(q => q[k] === 'certa').length, erros: qs.filter(q => q[k] === 'errada').length, brancos: qs.filter(q => q[k] === 'branco').length });
      comparacao = { id_antes: a.id, id_depois: d.id, mesma_regra: est.regraMudou ? false : a.regra === d.regra, comuns: questoes.length, anuladas: 0, so_antes: a.qs.length - questoes.length, so_depois: d.qs.length - questoes.length,
        contagem: { melhorou: n('melhorou'), piorou: n('piorou'), manteve_certo: n('manteve_certo'), manteve_errado: n('manteve_errado'), branco: n('branco') },
        por_materia: [...new Set(questoes.map(q => q.materia))].sort().map(m => { const qs = questoes.filter(q => q.materia === m); return { materia: m, total: qs.length, antes: lado(qs, 'antes'), depois: lado(qs, 'depois') }; }), questoes };
    }
    return { versao: 1, amostra_minima: 10, simulado: cab(s), resultado: res(s), resumo: resumo(s), questoes_removidas: 0, questoes_anuladas: est.anuladas || 0, gabarito_mudou: false,
      por_assunto: est.assuntos || [], sem_assunto: est.assuntos ? 2 : s.qs.length, tentativas: ts.map((t, k) => ({ ...resumo(t), numero: k + 1, atual: t === s })),
      tentativas_em_andamento: [...est.sims.values()].filter(x => x.status === 'em_andamento' && x.grupo === grupo(s)).length, comparacao,
      evolucao: s.grupo ? null : fin.filter(x => !x.grupo && x.iniciado_em <= s.iniciado_em).map(x => ({ ...resumo(x), atual: x === s, ic95: [0.2, 0.9] })) };
  };
  const handler = async ({ route, p, m, body, json }) => {
    if (p === '/rest/v1/regras_banca' && m === 'GET') { await json(route, 200, [PAD, CEB]); return true; }
    if (!p.startsWith('/rest/v1/rpc/')) return undefined;
    const nome = p.slice(13), erro = async (st, code, message) => { await json(route, st, { code, message, details: null, hint: null }); return true; };
    const s = body && est.sims.get(body.p_id);
    if (/simulado/.test(nome)) est.chamadas.push({ nome, body });
    const ok = async x => { await json(route, 200, x); return true; };
    switch (nome) {
      case 'meus_simulados': return ok([...est.sims.values()].reverse().map(x => ({ ...cab(x), respondidas: x.qs.filter(q => q.resposta).length, marcadas: 0, total_questoes: x.qs.length, resumo: x.status === 'finalizado' ? resumo(x) : null })));
      case 'resultado_simulado': return ok({ simulado: cab(s), resultado: res(s), questoes: s.qs.map(q => ({ ...q, situacao: sit(q), contabilizada: true })) });
      case 'simulado_questoes_lista': return ok({ simulado: cab(s), questoes: s.qs.map(({ gab, obs, ...q }) => q) });
      case 'responder_simulado': s.qs.find(q => q.questao_id === body.p_questao).resposta = body.p_resposta || null; return ok({ ok: true, respondidas: 1, prazo_em: null, agora: new Date().toISOString() });
      case 'finalizar_simulado': s.status = 'finalizado'; return ok(res(s));
      case 'refazer_simulado': {
        if (est.semRpc) return erro(404, 'PGRST202', 'Could not find the function public.refazer_simulado');
        if (est.erroRefazer) return erro(400, 'P0001', est.erroRefazer);
        const ids = s.qs.map(q => q.questao_id).filter(x => !est.saiu.has(x)).reverse(), id = 'n' + (est.sims.size + 1);
        novo(id, { dia: 20, grupo: grupo(s), regra: s.regra, titulo: s.titulo, ordem: ids, status: 'em_andamento' });
        return ok({ id, grupo_id: grupo(s), quantidade: ids.length, removidas: s.qs.length - ids.length, retomada: false });
      }
      case 'relatorio_simulado':
        if (est.semRpc) return erro(404, 'PGRST202', 'Could not find the function public.relatorio_simulado');
        if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        if (s.status !== 'finalizado') return erro(500, '55000', 'O simulado ainda está em andamento.');
        return ok(relatorio(s, body.p_comparar));
    }
    return undefined;
  };
  return { est, extras: [handler] };
}
const chamadas = (est, nome) => est.chamadas.filter(c => c.nome === nome);
const r5 = (a, b, c, d, e) => ({ rq1: a, rq2: b, rq3: c, rq4: d, rq5: e });
async function abrirCom(est, monta, opts = {}) {
  const b = backend(est); monta(b.est);
  const r = await abrir({ ...opts, extras: b.extras });
  await irPara(r.page, 'simulados');
  await r.page.waitForSelector('#simHist');
  return { ...r, est: b.est };
}
const semRolagem = page => page.evaluate(() => document.documentElement.scrollWidth <= innerWidth);

test('relatório: refazer do resultado avisa o que saiu, finaliza e compara as tentativas; rever volta à questão', async () => {
  const { page, ctx, est, problemas } = await abrirCom({ saiu: new Set(['rq5']) }, e => e.novo('a', { dia: 1, resp: r5('C', 'E', 'C', '-', 'E') }));
  await page.click('#simHist [data-act="sim-resultado"]');
  await page.waitForSelector('#simNotaLiq');
  await page.click('#simRefazerBtn');
  assert.match(await page.textContent('#dlgM'), /mesmas questões.*outra ordem.*mesma regra.*Sem limite de tempo.*Conta como um simulado do seu plano/s);
  await page.click('[data-dlg=no]');
  assert.equal(chamadas(est, 'refazer_simulado').length, 0, 'cancelar não cria');
  await page.click('#simRefazerBtn');
  await page.click('[data-dlg=yes]');
  await page.waitForSelector('#simQ');
  assert.deepEqual(chamadas(est, 'refazer_simulado').map(c => c.body), [{ p_id: 'a' }]);
  assert.match(await page.textContent('#simAvisoProva'), /1 questão do simulado anterior ficou de fora porque foi anulada.*4 questões/);
  assert.doesNotMatch(await page.textContent('#view'), /Gabarito|Comentário/);
  // ordem nova: rq4, rq3, rq2, rq1 → certa, errada, certa, certa
  for (const r of ['c', 'e', 'c', 'c']) { await page.focus('#simQ'); await page.keyboard.press(r); await page.keyboard.press('ArrowRight'); }
  assert.ok(await esperar(() => est.sims.get('n2').qs.every(q => q.resposta)));
  await page.click('#simFinalizarBtn'); await page.click('[data-dlg=yes]');
  await page.waitForSelector('#simNotaLiq');
  await page.click('[data-act="sim-relatorio"]');
  await page.waitForSelector('#simRel');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'simRelT', 'foco no título');
  assert.deepEqual(chamadas(est, 'relatorio_simulado')[0].body, { p_id: 'n2', p_comparar: null });
  assert.match(await page.textContent('#simRelBruto'), /75%\s*3 de 4 questões/);
  assert.equal(await page.locator('#simRelGrafT rect').count(), 2);
  assert.ok(await page.getAttribute('#simRelGrafT', 'aria-labelledby'));
  const linhas = await page.$$eval('#simRelCmp tbody tr', t => t.map(x => [...x.cells].map(c => c.textContent.trim())));
  assert.deepEqual(linhas[0], ['Acertos (%)', '40%', '75%', '+35 p.p.']);
  assert.deepEqual(linhas[1], ['Nota líquida (%)', '0%', '50%', '+50 p.p.']);
  assert.equal(linhas[3][3], '–', 'totais diferentes: não subtrai contagens');
  assert.match(await page.textContent('#simRel'), /quantidades diferentes de questões/);
  assert.match(await page.textContent('#simRelCont'), /2 melhoraram1 piorou1 certa nas duas/);
  assert.match(await page.textContent('#simRel'), /São só 4 questões: poucas mudanças podem ser acaso/);
  assert.equal(await page.locator('#simRelMud li').count(), 3);
  assert.equal(await page.evaluate(() => window.__xss), undefined, 'trecho da questão escapado');
  assert.equal(await page.locator('#simRelEvT').count(), 0, 'refeito não entra na evolução');
  // rever a questão que piorou (rq3 é a nº 2 desta tentativa)
  await page.click('#simRelMud li:has-text("Piorou") button');
  await page.waitForSelector('#simR-2');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'simR-2');
  assert.match(await page.textContent('#simR-2'), /Errada.*Item 3 do banco/s);
  await page.click('[data-act="sim-relatorio"]');
  await page.waitForSelector('#simRel');
  await page.click('.rel [data-act="sim-voltar"]');
  await page.waitForSelector('#simHist tr[data-sim="n2"]');
  assert.match(await page.textContent('#simHist tr[data-sim="n2"]'), /Refeito.*Relatório/s);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('relatório: escolhe a tentativa a comparar mantendo o foco; regra alterada não vira diferença de nota; assuntos; tentativa em andamento só na contagem', async () => {
  const est = { regraMudou: true, anuladas: 1, assuntos: [{ assunto_id: 1, materia: 'Constitucional', assunto: 'Direitos › Remédios', total: 3, acertos: 1, erros: 2, brancos: 0, percentual_bruto: 0.3333, ic95: [0.06, 0.79] }] };
  const { page, ctx, problemas } = await abrirCom(est, e => {
    e.novo('a', { dia: 1, resp: r5('E', 'E', 'E', 'E', 'E') });
    e.novo('b', { dia: 2, grupo: 'a', resp: r5('C', 'E', 'C', '-', 'E') });
    e.novo('c', { dia: 3, grupo: 'a', resp: r5('C', 'C', 'C', 'C', 'E') });
    e.novo('d', { dia: 4, grupo: 'a', status: 'em_andamento' });
  });
  await page.click('#simHist tr[data-sim="c"] [data-act="sim-relatorio"]');
  await page.waitForSelector('#simRelCmp');
  assert.match(await page.textContent('#simRelCmpT'), /Tentativa 2 → tentativa 3/);
  assert.equal(await page.inputValue('#simRelCom'), 'b');
  assert.equal(await page.locator('#simRelTent tbody tr').count(), 3, 'a em andamento não aparece');
  assert.equal(await page.locator('#simRelGrafT rect.outra').count(), 2);
  await page.focus('#simRelCom');
  await page.selectOption('#simRelCom', 'a');
  await page.locator('#simRelCmpT:has-text("Tentativa 1 → tentativa 3")').waitFor();
  assert.equal(await page.evaluate(() => document.activeElement.id), 'simRelCom');
  assert.equal(await page.inputValue('#simRelCom'), 'a');
  assert.deepEqual(chamadas(est, 'relatorio_simulado').at(-1).body, { p_id: 'c', p_comparar: 'a' });
  const liq = await page.$$eval('#simRelCmp tbody tr', t => t.slice(1, 3).map(x => x.cells[3].textContent));
  assert.deepEqual(liq, ['regra diferente', 'regra diferente']);
  assert.match(await page.textContent('#simRel'), /A regra de correção mudou entre as duas tentativas/);
  assert.match(await page.textContent('#simRel'), /1 questão foi anulada depois da prova/);
  assert.match(await page.textContent('#simRelAss'), /Direitos › Remédios.*poucas questões.*33,3%/s);
  await page.click('#simRelTodas summary');
  assert.equal(await page.locator('#simRelTodas tbody tr').count(), 5);
  // rever e voltar mantém a tentativa escolhida
  await page.click('#simRelMud button >> nth=0');
  await page.waitForSelector('#simNotaLiq');
  await page.click('[data-act="sim-relatorio"]');
  await page.locator('#simRelCmpT:has-text("Tentativa 1 → tentativa 3")').waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('relatório: avulso mostra evolução entre provas diferentes, com aviso de regra e de poucos simulados; impressão e celular', async () => {
  const { page, ctx, est, problemas } = await abrirCom({}, e => {
    e.novo('a', { dia: 1, titulo: 'Prova A', regra: PAD, resp: r5('C', 'C', 'C', 'C', 'E') });
    e.novo('b', { dia: 5, titulo: 'Prova B com um título bem comprido para ver se a tabela aguenta no celular', resp: r5('C', 'C', 'E', 'E', '-') });
  });
  await page.setViewportSize({ width: 390, height: 800 });
  await page.click('#simHist tr[data-sim="b"] [data-act="sim-relatorio"]');
  await page.waitForSelector('#simRelEvo');
  assert.match(await page.textContent('#simRelSo'), /Refaça o simulado para comparar/);
  assert.match(await page.textContent('[aria-labelledby="simRelEvT"]'), /São provas diferentes/);
  assert.match(await page.textContent('#simRelEvNota'), /menos de 3 simulados.*regras de correção não são iguais/s);
  assert.deepEqual(await page.$$eval('#simRelEvo tbody tr', t => t.map(x => x.cells[2].textContent.replace(/\s+/g, ' ').trim())), ['80% (4 de 5; margem 20–90%)', '40% (2 de 5; margem 20–90%)']);
  assert.match(await page.textContent('#simRelSemAss'), /ainda não têm assunto/);
  assert.ok(await semRolagem(page), 'sem rolagem horizontal no celular');
  // imprimir: chama o navegador; no papel somem menu e botões e o texto fica escuro
  await page.evaluate(() => { window.print = () => { window.__imprimiu = 1; }; });
  await page.click('[data-act="sim-imprimir"]');
  assert.equal(await page.evaluate(() => window.__imprimiu), 1);
  await page.emulateMedia({ media: 'print' });
  assert.equal(await page.locator('#side').isVisible(), false);
  assert.equal(await page.locator('[data-act="sim-imprimir"]').isVisible(), false);
  assert.ok(await page.locator('#simRelEvo').isVisible());
  assert.equal(await page.evaluate(() => getComputedStyle(document.getElementById('simRelT')).color), 'rgb(17, 17, 17)');
  await page.emulateMedia({ media: 'screen' });
  // o primeiro simulado não tem com o que comparar
  await page.click('.rel [data-act="sim-voltar"]');
  await page.click('#simHist tr[data-sim="a"] [data-act="sim-relatorio"]');
  await page.waitForSelector('#simRelEvo1');
  // recusa do servidor ao refazer aparece como aviso e a tela fica como estava
  est.erroRefazer = 'limite_plano: simulados_por_mes — limite de 1 no plano Grátis.';
  await page.click('#simRefazerBtn'); await page.click('[data-dlg=yes]');
  await page.locator('.toast.err:has-text("limite do seu plano")').waitFor();
  assert.equal(await page.locator('#simRel').count(), 1);
  assert.equal(await page.isDisabled('#simRefazerBtn'), false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('relatório: banco sem a migração 0020 mantém histórico e resultado como antes; RPC ausente avisa e esconde os botões', async () => {
  const antigo = await abrirCom({ antigo: true }, e => e.novo('a', { dia: 1, resp: r5('C', 'C', 'C', 'C', 'E') }));
  assert.equal(await antigo.page.locator('[data-act="sim-relatorio"]').count(), 0);
  await antigo.page.click('#simHist [data-act="sim-resultado"]');
  await antigo.page.waitForSelector('#simNotaLiq');
  assert.equal(await antigo.page.locator('[data-act="sim-relatorio"], [data-act="sim-refazer"]').count(), 0);
  assert.deepEqual(antigo.problemas, []);
  await antigo.ctx.close();
  const { page, ctx, problemas } = await abrirCom({ semRpc: true }, e => e.novo('a', { dia: 1, resp: r5('C', 'C', 'C', 'C', 'E') }));
  await page.click('#simHist [data-act="sim-relatorio"]');
  await page.locator('.toast.err:has-text("ainda não está disponível")').waitFor();
  await page.locator('[data-act="sim-relatorio"]').waitFor({ state: 'detached' });
  assert.equal(await page.locator('#simHist [data-act="sim-resultado"]').count(), 1, 'os simulados continuam funcionando');
  assert.equal(await page.locator('[data-act="tab"][data-tab="simulados"]').count(), 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
