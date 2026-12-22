// Testes E2E dos simulados (Sprint 5, migração 0014): criar, responder com autosave
// (clique e teclado), folha de respostas, retomar depois de recarregar, finalizar com
// confirmação, resultado com a penalidade Cebraspe explicada, fim do tempo pelo relógio
// do servidor, erro do servidor no formulário e banco sem a migração (aba some).
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const POOL = [
  { questao_id: 'sq-c1', area: 'Direito', banca: 'Cebraspe', ano: 2024, materia: 'Constitucional', tipo: 'CE', enun: 'Item constitucional 1.', alts: null, gab: 'C', obs: 'Comentário C1' },
  { questao_id: 'sq-c2', area: 'Direito', banca: 'Cebraspe', ano: 2024, materia: 'Constitucional', tipo: 'CE', enun: 'Item constitucional 2.', alts: null, gab: 'C', obs: '' },
  { questao_id: 'sq-c3', area: 'Direito', banca: 'Cebraspe', ano: 2024, materia: 'Constitucional', tipo: 'CE', enun: 'Item constitucional 3.', alts: null, gab: 'E', obs: '' },
  { questao_id: 'sq-p1', area: 'Direito', banca: 'FGV', ano: 2023, materia: 'Penal', tipo: 'ME', enun: 'Questão penal 1?', alts: { A: 'Alfa', B: 'Beta', C: 'Gama', D: 'Delta' }, gab: 'A', obs: 'Comentário P1' },
  { questao_id: 'sq-p2', area: 'Direito', banca: 'FGV', ano: 2023, materia: 'Penal', tipo: 'ME', enun: 'Questão penal 2?', alts: { A: 'Alfa', B: 'Beta', C: 'Gama', D: 'Delta' }, gab: 'B', obs: '' }
];
const REGRAS = [
  { codigo: 'padrao', nome: 'Padrão (sem penalidade)', penalidade: 0, em_branco_permitido: true },
  { codigo: 'cebraspe', nome: 'Cebraspe (um erro anula um acerto)', penalidade: 1, em_branco_permitido: true }
];

/* servidor simulado com as mesmas regras da 0014 (sem gabarito antes de finalizar) */
function backend(est = {}) {
  est.sims = est.sims || new Map(); est.chamadas = [];
  const cab = s => ({ id: s.id, titulo: s.titulo, status: s.status, regra: s.regra, regra_nome: s.r.nome, penalidade: s.r.penalidade,
    em_branco_permitido: s.r.em_branco_permitido, quantidade: s.qs.length, duracao_min: s.duracao_min, iniciado_em: s.iniciado_em,
    prazo_em: s.prazo_em, finalizado_em: s.finalizado_em, agora: new Date().toISOString(), pesos: {}, proporcional: false });
  const vencido = s => s.status === 'em_andamento' && s.prazo_em && Date.now() > Date.parse(s.prazo_em) + 2000;
  const finalizar = s => {
    if (s.status === 'finalizado') return s.resultado;
    const pen = s.r.penalidade, mats = {};
    let a = 0, e = 0, b = 0;
    for (const q of s.qs) {
      const m = mats[q.materia] ||= { materia: q.materia, peso: 1, total: 0, acertos: 0, erros: 0, brancos: 0 };
      m.total++;
      if (!q.resposta) { b++; m.brancos++; } else if (q.resposta === q.gab) { a++; m.acertos++; } else { e++; m.erros++; }
    }
    const pm = Object.values(mats).sort((x, y) => x.materia.localeCompare(y.materia)).map(m => ({ ...m, nota_liquida: m.acertos - pen * m.erros, nota_ponderada: m.acertos - pen * m.erros, maximo_ponderado: m.total }));
    const liq = a - pen * e;
    s.status = 'finalizado'; s.finalizado_em = new Date().toISOString();
    s.resultado = { versao: 1, regra: { codigo: s.regra, nome: s.r.nome, penalidade: pen, em_branco_permitido: true }, total: s.qs.length, acertos: a, erros: e, brancos: b,
      nota_bruta: a, nota_liquida: liq, nota_maxima: s.qs.length, percentual_liquido: +(liq / s.qs.length).toFixed(4), nota_ponderada: liq, nota_ponderada_maxima: s.qs.length,
      percentual_ponderado: +(liq / s.qs.length).toFixed(4), por_materia: pm, tempo_s: 75, encerrado_por: s.prazo_em && Date.now() > Date.parse(s.prazo_em) ? 'prazo' : 'usuario', contabilizadas: a + e, nao_contabilizadas: 0 };
    return s.resultado;
  };
  const semGab = ({ gab, obs, ...q }) => q;
  const handler = async ({ route, p, m, url, body, json, opts }) => {
    if (opts.semMigracao) return undefined;
    if (p === '/rest/v1/regras_banca' && m === 'GET') { await json(route, 200, REGRAS); return true; }
    if (!p.startsWith('/rest/v1/rpc/')) return undefined;
    const nome = p.slice('/rest/v1/rpc/'.length);
    const erro = async (status, code, message) => { await json(route, status, { code, message, details: null, hint: null }); return true; };
    const doUsuario = () => est.sims.get(body.p_id);
    switch (nome) {
      case 'meus_simulados': {
        est.chamadas.push({ nome, body });
        for (const s of est.sims.values()) if (vencido(s)) finalizar(s);
        await json(route, 200, [...est.sims.values()].reverse().map(s => ({ ...cab(s), respondidas: s.qs.filter(q => q.resposta).length, total_questoes: s.qs.length,
          resumo: s.resultado ? { acertos: s.resultado.acertos, erros: s.resultado.erros, brancos: s.resultado.brancos, nota_liquida: s.resultado.nota_liquida, nota_maxima: s.resultado.nota_maxima, percentual_liquido: s.resultado.percentual_liquido } : null })));
        return true;
      }
      case 'criar_simulado': {
        est.chamadas.push({ nome, body });
        if (est.erroCriar) return erro(400, 'P0001', est.erroCriar);
        const id = 'sim-' + (est.sims.size + 1), agora = Date.now();
        const s = { id, titulo: body.p_titulo, regra: body.p_regra, r: REGRAS.find(r => r.codigo === body.p_regra), status: 'em_andamento', duracao_min: body.p_duracao_min,
          iniciado_em: new Date(agora).toISOString(), finalizado_em: null,
          prazo_em: body.p_duracao_min ? new Date(agora + (est.prazoMs ?? body.p_duracao_min * 60000)).toISOString() : null,
          qs: POOL.slice(0, body.p_quantidade).map((q, i) => ({ ...q, ordem: i + 1, resposta: null, marcada_revisao: false, img: [] })) };
        est.sims.set(id, s);
        await json(route, 200, id); return true;
      }
      case 'simulado_questoes_lista': {
        est.chamadas.push({ nome, body });
        const s = doUsuario(); if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        if (vencido(s)) finalizar(s);
        await json(route, 200, { simulado: cab(s), questoes: s.qs.map(q => s.status === 'finalizado' ? q : semGab(q)) }); return true;
      }
      case 'responder_simulado': {
        est.chamadas.push({ nome, body });
        if (est.falharResponder) return erro(503, 'XX000', 'Serviço indisponível.');
        const s = doUsuario(); if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        if (s.status !== 'em_andamento') return erro(500, '55000', 'Este simulado já foi encerrado.');
        if (vencido(s)) return erro(500, '55000', 'Tempo esgotado: a resposta não foi gravada.');
        const q = s.qs.find(x => x.questao_id === body.p_questao); if (!q) return erro(500, 'P0002', 'Questão não faz parte deste simulado.');
        const r = (body.p_resposta || '').toUpperCase() || null;
        if (r && (q.tipo === 'CE' ? !['C', 'E'].includes(r) : !(r in q.alts))) return erro(400, '22023', 'Resposta inválida.');
        q.resposta = r; if (body.p_marcada !== null && body.p_marcada !== undefined) q.marcada_revisao = body.p_marcada;
        await json(route, 200, { ok: true, respondidas: s.qs.filter(x => x.resposta).length, prazo_em: s.prazo_em, agora: new Date().toISOString() }); return true;
      }
      case 'finalizar_simulado': {
        est.chamadas.push({ nome, body });
        if (est.falharFinalizar) return erro(503, 'XX000', 'Serviço indisponível.');
        const s = doUsuario(); if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        await json(route, 200, finalizar(s)); return true;
      }
      case 'resultado_simulado': {
        est.chamadas.push({ nome, body });
        const s = doUsuario(); if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        if (vencido(s)) finalizar(s);
        if (s.status !== 'finalizado') return erro(500, '55000', 'O simulado ainda está em andamento.');
        await json(route, 200, { simulado: cab(s), resultado: s.resultado, questoes: s.qs.map(q => ({ ...q, situacao: !q.resposta ? 'branco' : q.resposta === q.gab ? 'certa' : 'errada', contabilizada: q.resposta ? true : null })) });
        return true;
      }
      case 'abandonar_simulado': {
        est.chamadas.push({ nome, body });
        const s = doUsuario(); if (!s) return erro(500, 'P0002', 'Simulado não encontrado.');
        s.status = 'abandonado'; await json(route, 200, { status: 'abandonado' }); return true;
      }
    }
    return undefined;
  };
  return { est, extras: [handler] };
}
const chamadas = (est, nome) => est.chamadas.filter(c => c.nome === nome);
async function abrirSim(est = {}, opts = {}) {
  const b = backend(est);
  const r = await abrir({ ...opts, extras: b.extras });
  await irPara(r.page, 'simulados');
  return { ...r, est: b.est };
}

test('simulados: criar, responder com autosave (clique e teclado), retomar após recarregar, finalizar e ver a penalidade Cebraspe', async () => {
  const { page, ctx, est, problemas } = await abrirSim();
  await page.waitForSelector('#simForm');
  await page.locator('#simHistVazio').waitFor();
  // formulário: escolher aqui, 5 questões, regra Cebraspe, 30 minutos
  await page.check('input[name="simOrigem"][value="escolher"]');
  await page.locator('#simTipo').waitFor();
  await page.fill('#simTitulo', 'Treino TRF');
  await page.fill('#simQtd', '5');
  await page.selectOption('#simRegra', 'cebraspe');
  assert.match(await page.textContent('#simRegraD'), /Cada erro anula um acerto/);
  await page.fill('#simDur', '30');
  await page.click('#simCriarBtn');
  await page.waitForSelector('#simQ');
  const criar = chamadas(est, 'criar_simulado')[0].body;
  assert.equal(criar.p_titulo, 'Treino TRF'); assert.equal(criar.p_quantidade, 5); assert.equal(criar.p_regra, 'cebraspe');
  assert.equal(criar.p_duracao_min, 30); assert.equal(criar.p_proporcional, false); assert.deepEqual(criar.p_filtros, {});
  // prova: relógio do servidor, sem gabarito na tela
  assert.match(await page.textContent('#simRelogio'), /^(29|30):\d\d$/);
  assert.equal(await page.getAttribute('#simRelogio', 'role'), 'timer');
  assert.match(await page.textContent('#simQT'), /Item 1 de 5/);
  assert.doesNotMatch(await page.textContent('#view'), /Gabarito|Comentário C1/);
  // 1) clique em Certo → autosave
  await page.click('#simQ label.sim-op:has-text("Certo")');
  assert.ok(await esperar(() => chamadas(est, 'responder_simulado').length === 1));
  assert.deepEqual(chamadas(est, 'responder_simulado')[0].body, { p_id: 'sim-1', p_questao: 'sq-c1', p_resposta: 'C', p_marcada: false });
  await page.locator('#simSalvo:has-text("Respostas salvas")').waitFor();
  // 2) teclado: → vai para a 2, E responde Errado, M marca para revisar
  await page.focus('#simQ');
  await page.keyboard.press('ArrowRight');
  await page.locator('#simQT:has-text("Item 2 de 5")').waitFor();
  await page.keyboard.press('e');
  await page.keyboard.press('m');
  assert.ok(await esperar(() => chamadas(est, 'responder_simulado').length >= 3));
  assert.ok(await esperar(() => { const q = est.sims.get('sim-1').qs[1]; return q.resposta === 'E' && q.marcada_revisao === true; }));
  // 3) folha de respostas: vai para a 4 (múltipla escolha) e marca A
  assert.match(await page.getAttribute('#simFolha li:nth-child(2) button', 'aria-label'), /Item 2: respondida \(Errado\), marcada para revisar/);
  await page.click('#simFolha li:nth-child(4) button');
  await page.locator('#simQT:has-text("Questão 4 de 5")').waitFor();
  await page.click('#simQ label.sim-op:has-text("Alfa")');
  assert.ok(await esperar(() => est.sims.get('sim-1').qs[3].resposta === 'A'));
  await page.locator('#simProgresso:has-text("3 de 5 respondidas")').waitFor();
  assert.equal(await page.getAttribute('#simFolha li:nth-child(4) button', 'aria-current'), 'true');
  assert.match(await page.getAttribute('#simFolha li:nth-child(3) button', 'class'), /branco/);
  assert.match(await page.getAttribute('#simFolha li:nth-child(2) button', 'class'), /resp marc/);
  // recarregar: retoma a prova na primeira em branco, com as respostas e marcações do servidor
  await page.reload();
  await page.waitForSelector('#simQ');
  await page.locator('#simProgresso:has-text("3 de 5 respondidas")').waitFor();
  assert.match(await page.textContent('#simQT'), /Item 3 de 5/);
  assert.match(await page.getAttribute('#simFolha li:nth-child(2) button', 'class'), /resp marc/);
  // finalizar com confirmação (avisa as em branco e a regra)
  await page.click('#simFinalizarBtn');
  await page.locator('#dlgM').waitFor();
  assert.match(await page.textContent('#dlgM'), /2 questões em branco.*1 questão está marcada/s);
  await page.click('[data-dlg=yes]');
  await page.waitForSelector('#simNotaLiq');
  assert.equal(chamadas(est, 'finalizar_simulado').length, 1);
  assert.equal(await page.evaluate(() => { try { return localStorage.getItem('estudos-simulado-atual'); } catch (e) { return 'x'; } }), null);
  // resultado: 2 certas, 1 errada, 2 brancos → líquida 2 − 1 × 1 = 1
  assert.match(await page.textContent('#simNotaLiq'), /1\s*de 5 \(20%\)/);
  assert.match(await page.textContent('#simNotaBruta'), /2/);
  assert.match(await page.textContent('#simContagem'), /2 · 1 · 2/);
  assert.match(await page.textContent('#simRegraExp'), /Cada erro anula um acerto\..*Nota líquida = acertos − 1 × erros = 2 − 1 × 1 = 1\./s);
  const linhas = await page.$$eval('#simPorMateria tbody tr', trs => trs.map(t => [...t.cells].map(c => c.textContent.trim())));
  assert.deepEqual(linhas.map(l => l[0]), ['Constitucional', 'Penal']);
  assert.deepEqual(linhas[0].slice(2, 7), ['3', '1', '1', '1', '0']);
  assert.match(await page.textContent('#simR-2'), /Errada.*Sua resposta: Errado · Gabarito: Certo/s);
  assert.match(await page.textContent('#simR-1'), /Comentário C1/);
  assert.match(await page.textContent('#simR-3'), /Em branco/);
  // histórico
  await page.click('[data-act="sim-voltar"]');
  await page.locator('#simHist tr[data-sim="sim-1"]').waitFor();
  assert.match(await page.textContent('#simHist tr[data-sim="sim-1"]'), /Treino TRF.*Finalizado.*1 de 5/s);
  await page.click('#simHist tr[data-sim="sim-1"] [data-act="sim-resultado"]');
  await page.waitForSelector('#simNotaLiq');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('simulados: mudar a largura da tela não perde a prova, o tempo nem a resposta', async () => {
  const { page, ctx, est, problemas } = await abrirSim();
  await page.waitForSelector('#simForm'); await page.fill('#simQtd', '5'); await page.fill('#simDur', '30');
  await page.click('#simCriarBtn'); await page.waitForSelector('#simQ');
  await page.locator('#simQ label.sim-op').first().click();
  assert.ok(await esperar(() => chamadas(est, 'responder_simulado').length === 1));
  const titulo = await page.textContent('#simQT');
  for (const width of [360, 768, 1366]) {
    await page.setViewportSize({ width, height: 740 }); await page.waitForTimeout(150);
    assert.equal(await page.textContent('#simQT'), titulo);
    assert.ok(await page.locator('#simQ label.sim-op input').first().isChecked());
    assert.match(await page.textContent('#simRelogio'), /^(29|30):\d\d$/);
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `sem rolagem lateral em ${width}`);
  }
  assert.equal(chamadas(est, 'criar_simulado').length, 1);
  assert.deepEqual(problemas, []); await ctx.close();
});

test('simulados: o tempo acaba pelo relógio do servidor e o simulado é finalizado sozinho', async () => {
  const { page, ctx, est, problemas } = await abrirSim({ prazoMs: 2500 });
  await page.waitForSelector('#simForm');
  await page.fill('#simQtd', '5');
  await page.click('#simCriarBtn');
  await page.waitForSelector('#simQ').catch(async e => {   // falhou 1 vez no CI sem causa achada: registra o estado da tela
    throw new Error(`${e.message}\nchamadas: ${est.chamadas.map(c => c.nome)}\nproblemas: ${problemas}\ntela: ${(await page.innerText('main')).slice(0, 600)}`);
  });
  assert.deepEqual(chamadas(est, 'criar_simulado')[0].body.p_filtros, {}, 'usa os filtros da aba Questões (nenhum)');
  await page.click('#simQ label.sim-op:has-text("Certo")');
  await page.waitForSelector('#simNotaLiq', { timeout: 10000 });
  assert.equal(chamadas(est, 'finalizar_simulado').length, 1);
  assert.match(await page.textContent('#simResT + p'), /encerrado pelo fim do tempo/);
  assert.match(await page.textContent('#simRegraExp'), /Nota líquida = acertos = 1/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('simulados: erro do servidor aparece no formulário e abandonar volta ao início', async () => {
  const est = { erroCriar: 'Só há 3 questões com esses filtros (pedidas: 20).' };
  const { page, ctx, problemas } = await abrirSim(est);
  await page.waitForSelector('#simForm');
  await page.click('#simCriarBtn');
  await page.locator('#simCriarErro').waitFor();
  assert.match(await page.textContent('#simCriarErro'), /Só há 3 questões/);
  await page.fill('#simQtd', '2');
  await page.click('#simCriarBtn');
  assert.match(await page.textContent('#simCriarErro'), /de 5 a 120/);
  est.erroCriar = null;
  await page.fill('#simQtd', '5');
  await page.check('#simSemTempo');
  await page.click('#simCriarBtn');
  await page.waitForSelector('#simQ');
  assert.equal(await page.locator('#simRelogio').count(), 0, 'sem cronômetro');
  await page.click('[data-act="sim-abandonar"]');
  await page.click('[data-dlg=yes]');
  await page.locator('#simHist tr[data-sim="sim-1"]').waitFor();
  assert.match(await page.textContent('#simHist tr[data-sim="sim-1"]'), /Abandonado/);
  assert.equal(await page.locator('#simHist tr[data-sim="sim-1"] button').count(), 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('simulados: com resposta não salva, sair e finalizar ficam bloqueados até gravar', async () => {
  const est = {};
  const { page, ctx, problemas } = await abrirSim(est);
  await page.waitForSelector('#simForm');
  await page.fill('#simQtd', '5');
  await page.check('#simSemTempo');
  await page.click('#simCriarBtn');
  await page.waitForSelector('#simQ');
  est.falharResponder = true;
  await page.click('#simQ label.sim-op:has-text("Certo")');
  await page.click('[data-act="sim-sair"]');
  await page.locator('.toast.err:has-text("não salvas")').first().waitFor({ timeout: 15000 });
  assert.equal(await page.locator('#simQ').count(), 1, 'continua na prova');
  await page.click('[data-act="sim-finalizar"]');
  await page.click('[data-dlg=yes]');
  await page.locator('.toast.err:has-text("continua aberto")').waitFor({ timeout: 15000 });
  assert.equal(chamadas(est, 'finalizar_simulado').length, 0, 'não finalizou com resposta pendente');
  assert.equal(await page.locator('#simQ').count(), 1);
  est.falharResponder = false;
  await page.click('[data-act="sim-sair"]');
  await page.waitForSelector('#simForm', { timeout: 15000 });
  assert.equal(est.sims.get('sim-1').qs[0].resposta, 'C', 'a resposta pendente foi gravada antes de sair');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('simulados: se finalizar falhar, o relógio volta a correr e finaliza sozinho no prazo', async () => {
  const est = { prazoMs: 6000 };
  const { page, ctx, problemas } = await abrirSim(est);
  await page.waitForSelector('#simForm');
  await page.fill('#simQtd', '5');
  await page.click('#simCriarBtn');
  await page.waitForSelector('#simQ');
  est.falharFinalizar = true;
  await page.click('[data-act="sim-finalizar"]');
  await page.click('[data-dlg=yes]');
  await page.locator('.toast.err').first().waitFor();
  assert.equal(await page.locator('#simQ').count(), 1, 'a prova continua aberta');
  const r1 = await page.textContent('#simRelogio');
  await page.waitForFunction(r => document.getElementById('simRelogio') && document.getElementById('simRelogio').textContent !== r, r1, { timeout: 4000 });
  est.falharFinalizar = false;
  await page.waitForSelector('#simNotaLiq', { timeout: 15000 });
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('simulados: banco sem a migração 0014 esconde a aba e mostra aviso pelo endereço', async () => {
  const { page, ctx, fake, problemas } = await abrir({ semMigracao: true });
  assert.ok(await esperar(() => fake.db.chamadas.some(c => c.p === '/rest/v1/rpc/meus_simulados')));
  await page.locator('#side [data-act="tab"][data-tab="simulados"]').waitFor({ state: 'detached' });
  await page.evaluate(() => { location.hash = '#simulados'; });
  await page.locator('#simIndisponivel').waitFor();
  await irPara(page, 'questoes');
  await page.locator('[data-act="q-pick"]').first().waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});
