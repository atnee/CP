// Testes E2E do cadastro de questões no painel (Sprint 7, migração 0019): lista e filtros,
// criar com pré-visualização e assuntos, erros por campo, edição não salva, fluxo de revisão,
// gabarito de questão respondida, conflito, importação CSV/JSON, papéis e banco sem a 0019.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, abrir, esperar } from './_infra.mjs';

const VERSAO = '2026-12-18-rascunho';
const PNG = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
const TRANS = { rascunho: ['em_revisao'], em_revisao: ['ativa', 'rascunho', 'anulada', 'desatualizada'], ativa: ['em_revisao', 'anulada', 'desatualizada'], anulada: ['ativa', 'em_revisao', 'desatualizada'], desatualizada: ['ativa', 'em_revisao', 'anulada'] };
const VAZIA = { area: null, materia: null, banca: null, orgao: null, ano: null, cargo: null, prova: null, num: null, tipo: null, ctx: null, enun: null, alts: null, gab: null, img: [], fonte: null, obs: null, origem: 'oficial_publica', licenca: 'a_validar' };

/* imita as RPCs da 0019 (mesmos nomes, formatos e erros) */
function banco(st) {
  Object.assign(st, { seq: 0, chamou: [], fig: { 'fig-1': PNG },
    disciplinas: [{ id: 1, area: 'Direito', nome: 'Penal', ativo: true, ordem: 0, apelidos: [] }, { id: 2, area: 'Direito', nome: 'Civil', ativo: true, ordem: 0, apelidos: ['D. Civil'] }],
    assuntos: [{ id: 10, disciplina_id: 1, pai_id: null, nome: 'Patrimônio' }, { id: 11, disciplina_id: 1, pai_id: 10, nome: 'Furto' }, { id: 20, disciplina_id: 2, pai_id: null, nome: 'Contratos' }],
    q: st.q || [] });
  const uso = q => ({ respostas: 0, tentativas: 0, favoritos: 0, cadernos: 0, simulados: 0, simulados_em_andamento: 0, anotacoes: 0, denuncias: 0, denuncias_abertas: 0, ...q.uso });
  const erros = d => {
    const e = [];
    for (const [k, r] of [['area', 'Área'], ['materia', 'Matéria'], ['enun', 'Enunciado'], ['tipo', 'Tipo'], ['gab', 'Gabarito']]) if (!d[k]) e.push({ campo: k, erro: r + ': obrigatório.' });
    for (const k of Object.keys(d)) if (!(k in VAZIA)) e.push({ campo: k, erro: `Campo desconhecido: "${k}".` });
    if (d.tipo === 'ME') { const l = Object.keys(d.alts || {}).sort().join(''); if (!/^AB(C(DE?)?)?$/.test(l)) e.push({ campo: 'alts', erro: 'Alternativas: de 2 a 5, em sequência a partir da A (sem pular letra).' }); else if (d.gab && !(d.gab in d.alts)) e.push({ campo: 'gab', erro: 'Gabarito: a letra não está entre as alternativas.' }); }
    if (d.origem === 'oficial_publica' && !d.ano) e.push({ campo: 'ano', erro: 'Ano: obrigatório para questão de prova oficial.' });
    return e;
  };
  const versao = q => 'v' + q.v;
  const disc = d => { const x = st.disciplinas.find(x => x.area === d.area && [x.nome, ...x.apelidos].includes(d.materia)); return x ? x.id : (st.disciplinas.push({ id: 50 + ++st.seq, area: d.area, nome: d.materia, ativo: true, ordem: 0, apelidos: [] }), 50 + st.seq); };
  const painel = q => ({ id: q.id, situacao: q.situacao, versao: versao(q), disciplina_id: disc(q.d), dados: q.d, pendencias: erros(q.d), avisos: q.d.licenca === 'a_validar' ? [{ campo: 'licenca', erro: 'Licença ainda a validar.' }] : [],
    transicoes: TRANS[q.situacao], uso: uso(q), pode_excluir: q.situacao === 'rascunho' && !uso(q).respostas, iguais: q.iguais || [], assuntos: (q.ass || []).map(id => st.assuntos.find(a => a.id === id)),
    edicao: { no_painel: true, criada_em: '2026-12-20T10:00:00Z', editada_em: null, revisada_em: null, nota: q.nota || null, criada_por: st.papel === 'admin' ? 'ed@x' : null, editada_por: null, revisada_por: null },
    historico: (q.hist || []).slice().reverse() });
  const log = (q, h) => { q.v++; (q.hist = q.hist || []).push({ ocorrido_em: '2026-12-21T10:00:00Z', voce: true, ator_email: null, ...h }); };
  return async ({ route, p, m, body, url, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    const erro = (code, message, hint) => json(route, 400, { code, message, hint: hint ?? null });
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel, versao_termos: VERSAO, aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    if (p === '/rest/v1/imagens' && m === 'GET') return json(route, 200, Object.entries(st.fig).filter(([id]) => decodeURIComponent(url.search).includes(`"${id}"`)).map(([id, dados]) => ({ id, dados })));
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : '';
    if (rpc === 'admin_denuncias') return json(route, 200, { itens: st.denuncias || [], proximo: null, contagem: {} });
    if (rpc === 'admin_taxonomia') return json(route, 200, { areas: [...new Set(st.disciplinas.map(d => d.area))], disciplinas: st.disciplinas.map(d => ({ ...d, total: 1, sem_assunto: 0 })), assuntos: st.assuntos.map(a => ({ ...a, total: 0, diretas: 0 })), bancas: [{ id: 1, nome: 'FGV', total: 1 }], orgaos: [{ id: 1, nome: 'TJ', total: 1 }] });
    if (rpc === 'admin_classificar_questoes') {
      st.chamou.push({ rpc, body });
      if (st.falhaAss) return erro('22023', 'Assunto recusado.');
      for (const q of st.q) if (body.p_questoes.includes(q.id)) q.ass = body.p_remover ? q.ass.filter(a => a !== body.p_assunto) : [...(q.ass || []), body.p_assunto];
      return json(route, 200, { alteradas: 1, sem_mudanca: 0 });
    }
    if (!/^admin_(questoes|questao|salvar_questao|situacao_questao|excluir_questao|importar_questoes)$/.test(rpc)) return undefined;
    if (st.sem0019) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (!['admin', 'editor'].includes(st.papel)) return json(route, 403, { code: '42501', message: 'Acesso negado' });
    st.chamou.push({ rpc, body });
    if (st.espera && /salvar|situacao/.test(rpc)) await st.espera;
    if (rpc === 'admin_questoes') {
      const f = body.p_filtros, base = st.q.filter(q => (!f.texto || q.d.enun.toLowerCase().includes(f.texto.toLowerCase()) || q.id === f.texto) && (!f.disciplina || String(disc(q.d)) === f.disciplina));
      const cont = {}; for (const q of base) cont[q.situacao] = (cont[q.situacao] || 0) + 1;
      const l = base.filter(q => !f.situacao || q.situacao === f.situacao), i = body.p_cursor ? l.findIndex(q => ':' + q.id === body.p_cursor) + 1 : 0, pg = l.slice(i, i + body.p_limite);
      return json(route, 200, { itens: pg.map(q => ({ id: q.id, situacao: q.situacao, ...q.d, enun: q.d.enun.slice(0, 300), respostas: uso(q).respostas, denuncias_abertas: 0, pendencias: erros(q.d).length, nota: q.nota || null, cursor: ':' + q.id })),
        contagem: cont, total: l.length, proximo: pg.length === body.p_limite ? ':' + pg.at(-1).id : null });
    }
    if (rpc === 'admin_importar_questoes') {
      const n = t => String(t || '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
      const linhas = body.p_itens.map((d, i) => ({ linha: i + 1, erros: erros({ ...VAZIA, ...d, gab: String(d.gab || '').toUpperCase() }), avisos: st.disciplinas.some(x => x.nome === d.materia) ? [] : [{ campo: 'materia', erro: `Matéria nova: "${d.materia}" será criada em ${d.area}.` }],
        iguais: st.q.filter(q => n(q.d.enun) === n(d.enun)).map(q => q.id), iguais_linhas: body.p_itens.slice(0, i).flatMap((o, j) => n(o.enun) === n(d.enun) ? [j + 1] : []) }));
      const ruins = linhas.filter(l => l.erros.length).length, rep = linhas.filter(l => l.iguais.length + l.iguais_linhas.length).length, ids = [];
      if (!body.p_simular) {
        if (ruins) return erro('22023', ruins + ' questão(ões) com erro. Nada foi gravado.');
        if (rep && !body.p_repetidas) return erro('P0001', 'repetidas: ' + rep + ' questão(ões) têm o mesmo enunciado de outra. Nada foi gravado.');
        for (const d of body.p_itens) { const id = 'q-' + ++st.seq; ids.push(id); st.q.push({ id, situacao: 'rascunho', v: 1, d: { ...VAZIA, ...d } }); }
      }
      return json(route, 200, { total: linhas.length, com_erro: ruins, repetidas: rep, gravadas: ids.length, ids, linhas });
    }
    if (rpc === 'admin_salvar_questao' && !body.p_id) {
      const d = { ...VAZIA, ...body.p_dados }, e = erros(d);
      if (e.length) return erro('22023', e.map(x => x.erro).join(' '), JSON.stringify(e));
      const q = { id: 'q-' + ++st.seq, situacao: 'rascunho', v: 1, d }; st.q.push(q); log(q, { acao: 'questao_criada', campos: null });
      return json(route, 200, { ...painel(q), criada: true, campos: [], saiu_do_ar: false });
    }
    const q = st.q.find(x => x.id === body.p_id);
    if (!q) return erro('P0002', 'Questão não encontrada.');
    if (rpc === 'admin_questao') return json(route, 200, painel(q));
    if (body.p_versao !== versao(q)) return erro('P0001', 'conflito: a questão foi alterada por outra pessoa depois que você a abriu. Nada foi gravado; recarregue para ver a versão atual.');
    if (rpc === 'admin_excluir_questao') { st.q = st.q.filter(x => x !== q); return json(route, 200, { id: q.id, excluida: true }); }
    if (rpc === 'admin_situacao_questao') {
      if (!TRANS[q.situacao].includes(body.p_situacao)) return erro('22023', 'Não dá para passar.');
      if (body.p_situacao === 'rascunho' && !body.p_nota) return erro('22023', 'Para devolver, escreva uma nota.');
      log(q, { acao: 'questao_situacao', situacao_anterior: q.situacao, situacao: body.p_situacao, nota: body.p_nota }); q.situacao = body.p_situacao; q.nota = body.p_nota;
      return json(route, 200, painel(q));
    }
    const d = { ...q.d, ...body.p_dados }, e = erros(d), campos = Object.keys(body.p_dados).sort();
    if (e.length) return erro('22023', e.map(x => x.erro).join(' '), JSON.stringify(e));
    if (campos.includes('gab') && uso(q).respostas && !body.p_ciente) return erro('P0001', 'ciente: pessoas já responderam. Confirme para mudar o gabarito.', JSON.stringify(uso(q)));
    const sai = campos.some(k => ['tipo', 'ctx', 'enun', 'alts', 'gab', 'img'].includes(k)) && ['ativa', 'anulada', 'desatualizada'].includes(q.situacao);
    log(q, { acao: 'questao_editada', campos, gab_antes: campos.includes('gab') ? q.d.gab : null, gab_depois: campos.includes('gab') ? d.gab : null });
    if (disc(q.d) !== disc(d)) q.ass = [];
    q.d = d; if (sai) q.situacao = 'em_revisao';
    return json(route, 200, { ...painel(q), criada: false, campos, saiu_do_ar: sai });
  };
}
const base = (id, extra = {}, dados = {}) => ({ id, situacao: 'ativa', v: 1, ...extra, d: { ...VAZIA, area: 'Direito', materia: 'Penal', banca: 'FGV', ano: 2024, num: '7', tipo: 'ME', enun: 'Enunciado ' + id, alts: { A: 'um', B: 'dois', C: 'três' }, gab: 'A', ...dados } });
async function abrirQuestoes(st) {
  const r = await abrir({ extras: [banco(st)], ...(st.contexto ? { contexto: st.contexto } : {}) });
  await r.page.goto(env.base + 'admin.html#questoes');
  await r.page.waitForSelector('#painel, #semAcesso');
  return r;
}
const chamou = (st, rpc) => st.chamou.filter(c => c.rpc === rpc).map(c => c.body);
const foco = page => page.evaluate(() => document.activeElement.id);

test('questões: criar com pré-visualização, erros por campo e assuntos', async () => {
  const st = { papel: 'editor' };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  assert.match(await page.textContent('#aba-questoes'), /Questões/);
  await page.waitForSelector('#qstDisc option[value="1"]', { state: 'attached' });
  await page.click('[data-act=qst-nova]');
  assert.equal(await foco(page), 'qstT');
  // salvar vazio: erros do servidor por campo
  await page.click('#qstSalvar');
  await page.waitForSelector('#qstErro li');
  assert.match(await page.textContent('#qstErro'), /Área: obrigatório[\s\S]*Enunciado: obrigatório/);
  assert.equal(await page.getAttribute('#qstF-enun', 'aria-invalid'), 'true');
  assert.equal(await foco(page), 'qstErro');
  // preencher; a prévia acompanha e escapa o HTML
  await page.fill('#qstF-area', 'Direito'); await page.fill('#qstF-materia', 'Outra');
  assert.match(await page.textContent('#qstMatDica'), /Matéria nova/);
  await page.fill('#qstF-materia', 'penal');
  assert.match(await page.textContent('#qstMatDica'), /Será salva como “Penal”/);
  await page.fill('#qstF-materia', 'Penal');
  assert.equal(await page.textContent('#qstMatDica'), '');
  await page.fill('#qstF-ano', '2024'); await page.fill('#qstF-banca', 'FGV');
  await page.fill('#qstF-enun', 'Qual?\n<img src=x onerror=alert(1)>');
  assert.equal(await foco(page), 'qstF-enun');
  await page.fill('#qstF-alt-A', 'primeira'); await page.fill('#qstF-alt-B', '<b>segunda</b>');
  assert.match(await page.textContent('#qstPrevia'), /Qual\?\s*<img src=x[\s\S]*A\s*primeira[\s\S]*<b>segunda<\/b>/);
  assert.equal(await page.locator('#qstPrevia img').count(), 0);
  await page.check('#qstF-gab-B');
  assert.match(await page.textContent('#qstPrevia'), /Gabarito: B/);
  // assuntos só da matéria, com foco preservado
  assert.deepEqual(await page.$$eval('#qstAss label', l => l.map(x => x.textContent.trim())), ['Patrimônio', 'Furto']);
  await page.check('#qstA-11');
  assert.equal(await page.textContent('#qstSujo'), 'Alterações não salvas.');
  await page.click('#qstSalvar');
  await page.waitForSelector('#qstSit[data-st=rascunho]');
  const s = chamou(st, 'admin_salvar_questao').at(-1);
  assert.deepEqual([s.p_id, s.p_versao, s.p_ciente], [null, null, false]);
  assert.deepEqual(s.p_dados.alts, { A: 'primeira', B: '<b>segunda</b>' }, 'letras em branco no fim não vão');
  assert.equal(s.p_dados.gab, 'B'); assert.equal(s.p_dados.ctx, null);
  assert.deepEqual(chamou(st, 'admin_classificar_questoes'), [{ p_questoes: ['q-1'], p_assunto: 11, p_remover: false }]);
  assert.ok(await page.isChecked('#qstA-11'));
  assert.equal(await page.textContent('#qstSujo'), '');
  assert.equal(await foco(page), 'qstSalvar');
  // trocar assunto e tipo; CE manda alts nulo e o gabarito antigo não serve
  await page.uncheck('#qstA-11'); await page.check('#qstA-10');
  await page.check('#qstF-tipo-CE');
  assert.equal(await foco(page), 'qstF-tipo-CE');
  assert.equal(await page.locator('input[name=gab]:checked').count(), 0);
  await page.check('#qstF-gab-E');
  await page.click('#qstSalvar');
  await esperar(() => chamou(st, 'admin_classificar_questoes').length === 3);
  await page.waitForFunction(() => document.querySelector('#qstSujo')?.textContent === '' && !document.querySelector('#qstSalvar').disabled);
  assert.deepEqual(chamou(st, 'admin_salvar_questao').at(-1), { p_id: 'q-1', p_dados: { tipo: 'CE', gab: 'E', alts: null }, p_versao: 'v2', p_ciente: false }, 'só o que mudou');
  assert.deepEqual(st.q[0].ass, [10]);
  // salvar sem mudança não chama o servidor
  const n = chamou(st, 'admin_salvar_questao').length;
  await page.click('#qstSalvar');
  assert.equal(chamou(st, 'admin_salvar_questao').length, n);
  // assunto recusado: a questão fica salva e o aviso aparece
  st.falhaAss = true; await page.check('#qstA-11'); await page.click('#qstSalvar');
  await page.waitForSelector('#qstErro:has-text("mas os assuntos não")');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: figura esconde o texto do aluno na prévia; código inexistente é recusado', async () => {
  const st = { papel: 'editor', q: [base('a-1', { situacao: 'rascunho' }, { img: ['fig-1'], ctx: 'contexto' })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-abrir]');
  await page.waitForSelector('#qstPrevia img');
  const t = await page.textContent('#qstPrevia');
  assert.match(t, /Escolha a alternativa conforme a imagem/); assert.doesNotMatch(t, /Enunciado a-1|contexto|dois/);
  await page.fill('#qstFigId', 'nada'); await page.click('[data-act=qst-fig-por]');
  await page.waitForSelector('.toast.err:has-text("Não há figura")');
  await page.click('[data-act=qst-fig-tirar]');
  assert.match(await page.textContent('#qstPrevia'), /contexto[\s\S]*Enunciado a-1[\s\S]*dois/);
  await page.fill('#qstFigId', 'fig-1'); await page.click('[data-act=qst-fig-por]');
  await page.waitForSelector('#qstPrevia img');
  assert.equal(await page.textContent('#qstSujo'), '', 'voltou ao que estava salvo');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: filtros, contagens, fila de revisão, devolver com nota e publicar', async () => {
  const st = { papel: 'admin', q: [...Array.from({ length: 22 }, (_, i) => base('at-' + i)), base('rv-1', { situacao: 'em_revisao', iguais: ['at-1'] }, { enun: 'Para <i>revisar</i>' }), base('ci-1', { situacao: 'rascunho' }, { materia: 'Civil' })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.waitForSelector('[data-qst="at-0"]');
  assert.match(await page.textContent('#qstTotal'), /24 questões/);
  await page.click('#qstMais');
  await page.waitForSelector('[data-qst="ci-1"]');
  assert.deepEqual(chamou(st, 'admin_questoes').at(-1), { p_filtros: {}, p_cursor: ':at-19', p_limite: 20 });
  await page.selectOption('#qstDisc', '2'); await page.click('#qstFiltros button');
  await page.waitForFunction(() => document.querySelectorAll('[data-qst]').length === 1);
  assert.deepEqual(chamou(st, 'admin_questoes').at(-1).p_filtros, { disciplina: '2' });
  await page.selectOption('#qstDisc', ''); await page.click('#qstFiltros button');
  await page.waitForSelector('[data-qst="at-0"]');
  await page.click('#qstChip-em_revisao');
  await page.waitForFunction(() => document.querySelectorAll('[data-qst]').length === 1);
  assert.equal(await page.getAttribute('#qstChip-em_revisao', 'aria-pressed'), 'true');
  assert.equal(await foco(page), 'qstChip-em_revisao');
  assert.match(await page.textContent('#qstChip-ativa'), /Ativa \(22\)/);
  assert.match(await page.textContent('[data-qst="rv-1"]'), /Para <i>revisar<\/i>/);
  await page.click('[data-act=qst-abrir]');
  await page.waitForSelector('#qstIguais:has-text("at-1")');
  assert.match(await page.textContent('#qstCab'), /por ed@x/);
  // devolver sem nota: não chama; com nota: volta ao rascunho
  await page.click('#qstMudar-rascunho');
  assert.equal(await foco(page), 'qstNota'); assert.equal(chamou(st, 'admin_situacao_questao').length, 0);
  await page.fill('#qstNota', 'Conferir a fonte');
  assert.equal(await page.textContent('#qstSujo'), '', 'a nota não é edição da questão');
  await page.click('#qstMudar-rascunho'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstSit[data-st=rascunho]');
  assert.deepEqual(chamou(st, 'admin_situacao_questao')[0], { p_id: 'rv-1', p_situacao: 'rascunho', p_versao: 'v1', p_nota: 'Conferir a fonte' });
  assert.match(await page.textContent('#qstHist'), /Em revisão → Rascunho · “Conferir a fonte”/);
  assert.equal(await page.locator('#qstMudar-ativa').count(), 0, 'rascunho não publica direto');
  // enviar e publicar
  await page.click('#qstMudar-em_revisao'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstMudar-ativa');
  await page.click('#qstMudar-ativa');
  assert.match(await page.textContent('.dlg'), /todos os alunos[\s\S]*A validar[\s\S]*mesmo enunciado/);
  await page.click('[data-dlg=nao]'); assert.equal(st.q.find(q => q.id === 'rv-1').situacao, 'em_revisao');
  await page.click('#qstMudar-ativa'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstSit[data-st=ativa]');
  await page.click('[data-act=qst-voltar]');
  await page.waitForFunction(() => /Nenhuma questão esperando revisão/.test(document.querySelector('#painel').textContent));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: gabarito de questão respondida avisa, confirma e tira do ar; catálogo não', async () => {
  const st = { papel: 'editor', q: [base('u-1x', { uso: { respostas: 3, tentativas: 5, simulados: 1, simulados_em_andamento: 1 } })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-abrir]');
  await page.waitForSelector('#qstAvisoUso');
  assert.match(await page.textContent('#qstUso'), /3 pessoas responderam/);
  assert.match(await page.textContent('#qstAvisoUso'), /não recalcula/);
  assert.ok(await page.isDisabled('#qstF-tipo-CE')); assert.equal(await page.locator('#qstAltMenos').count(), 0);
  // catálogo: sem confirmação
  await page.fill('#qstF-prova', 'TJ 2024');
  assert.ok(await page.isDisabled('#qstMudar-anulada'), 'não muda a situação com edição pendente');
  await page.click('#qstSalvar');
  await page.waitForSelector('.toast:has-text("Questão salva")');
  assert.equal(st.q[0].situacao, 'ativa');
  // gabarito
  await page.check('#qstF-gab-C'); await page.click('#qstSalvar');
  assert.match(await page.textContent('.dlg'), /Mudar o gabarito\?[\s\S]*Em revisão[\s\S]*de A para C\. 3 pessoas já responderam e 1 simulado em andamento usa/);
  await page.click('[data-dlg=nao]'); assert.equal(st.q[0].d.gab, 'A');
  await page.click('#qstSalvar'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstSit[data-st=em_revisao]');
  assert.deepEqual(chamou(st, 'admin_salvar_questao').at(-1), { p_id: 'u-1x', p_dados: { gab: 'C' }, p_versao: 'v2', p_ciente: true });
  assert.match(await page.textContent('#qstHist'), /gabarito A → C/);
  // alguém respondeu enquanto se editava: o servidor pede a confirmação que faltou
  st.q[0].uso = {}; await page.click('[data-act=qst-voltar]'); await page.click('[data-act=qst-abrir]');
  await page.waitForFunction(() => !document.querySelector('#qstAvisoUso') && document.querySelector('#qstForm'));
  st.q[0].uso = { respostas: 1 };
  await page.check('#qstF-gab-B'); await page.click('#qstSalvar');
  await page.waitForSelector('#qstErro:has-text("Clique em salvar de novo")');
  assert.ok(await page.isChecked('#qstF-gab-B'), 'a edição continua na tela');
  await page.click('#qstSalvar'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstHist:has-text("gabarito C → B")');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: edição não salva é protegida e conflito não sobrescreve', async () => {
  const st = { papel: 'editor', q: [base('c-1')] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-abrir]');
  await page.fill('#qstF-cargo', 'Juiz');
  await page.click('#aba-taxonomia');
  await page.waitForSelector('.dlg:has-text("Descartar as alterações")');
  assert.ok(await page.evaluate(() => document.querySelector('.dlg').contains(document.activeElement)), 'foco no diálogo');
  await page.click('[data-dlg=nao]');
  assert.equal(await page.inputValue('#qstF-cargo'), 'Juiz'); assert.equal(await page.getAttribute('#aba-questoes', 'aria-selected'), 'true');
  await page.click('[data-act=qst-voltar]'); await page.click('[data-dlg=nao]');
  assert.equal(await page.evaluate(() => { const e = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(e); return e.defaultPrevented; }), true);
  // outra pessoa salvou antes
  st.q[0].v++; st.q[0].d.cargo = 'Promotor';
  await page.click('#qstSalvar');
  await page.waitForSelector('#qstErro [data-act=qst-recarregar]');
  assert.equal(st.q[0].d.cargo, 'Promotor'); assert.equal(await page.inputValue('#qstF-cargo'), 'Juiz');
  await page.click('[data-act=qst-recarregar]'); await page.click('[data-dlg=sim]');
  await page.waitForFunction(() => document.querySelector('#qstF-cargo').value === 'Promotor');
  // descartar e trocar de aba
  await page.fill('#qstF-cargo', 'x'); await page.click('#aba-taxonomia'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#painel[data-secao=taxonomia]');
  assert.equal(await page.evaluate(() => { const e = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(e); return e.defaultPrevented; }), false);
  await page.click('#aba-questoes'); await page.waitForSelector('[data-qst="c-1"]');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: enquanto salva o formulário fica travado e nada digitado se perde', async () => {
  const st = { papel: 'editor', q: [base('c-1')] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-abrir]');
  await page.fill('#qstF-cargo', 'Juiz');
  let soltar; st.espera = new Promise(r => { soltar = r; });
  await page.focus('#qstF-cargo'); await page.keyboard.press('Enter');   // salva com o foco no campo
  await page.waitForFunction(() => document.querySelector('#qstF-cargo').closest('form').inert);
  await page.keyboard.type(' substituto');
  assert.equal(await page.inputValue('#qstF-cargo'), 'Juiz', 'não aceita digitação durante o envio');
  soltar(); st.espera = null;
  await page.waitForSelector('.toast.ok');
  assert.equal(st.q[0].d.cargo, 'Juiz');
  await page.fill('#qstF-cargo', 'Juiz substituto');   // destravou
  assert.equal(await page.textContent('#qstSujo'), 'Alterações não salvas.');
  // recusa também destrava, com o que foi digitado
  st.q[0].v++; await page.click('#qstSalvar'); await page.waitForSelector('#qstErro [data-act=qst-recarregar]');
  await page.fill('#qstF-cargo', 'Outro');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: rascunho pode ser excluído; questão com letra pulada é corrigida', async () => {
  const st = { papel: 'editor', q: [base('d-1', { situacao: 'rascunho' }), base('p-1', {}, { alts: { A: 'a', B: 'b', D: 'd', E: 'e' } })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.waitForSelector('[data-qst="p-1"]:has-text("1 pendência")');
  await page.click('[data-qst="p-1"] [data-act=qst-abrir]');
  await page.waitForSelector('#qstPend:has-text("sem pular letra")');
  await page.click('#qstAltMais');
  assert.equal(await foco(page), 'qstF-alt-C');
  await page.fill('#qstF-alt-C', 'c'); await page.click('#qstSalvar'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstSit[data-st=em_revisao]');
  assert.deepEqual(st.q[1].d.alts, { A: 'a', B: 'b', C: 'c', D: 'd', E: 'e' });
  await page.click('[data-act=qst-voltar]');
  await page.click('[data-qst="d-1"] [data-act=qst-abrir]');
  await page.click('#qstExcluir'); await page.click('[data-dlg=sim]');
  await page.waitForFunction(() => document.querySelectorAll('[data-qst]').length === 1);
  assert.deepEqual(chamou(st, 'admin_excluir_questao'), [{ p_id: 'd-1', p_versao: 'v1' }]);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

const enviar = (page, nome, conteudo) => page.setInputFiles('#qstArq', { name: nome, mimeType: 'text/plain', buffer: Buffer.isBuffer(conteudo) ? conteudo : Buffer.from(conteudo) });
test('questões: importa CSV com aspas, quebras de linha, BOM e acentos do Excel, conferindo antes', async () => {
  const st = { papel: 'editor', q: [base('a-1', {}, { enun: 'Já existe' })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-importar]');
  await page.click('#qstConferir');
  assert.match(await page.textContent('#qstImpErro'), /Escolha um arquivo/);
  const csv = '\uFEFFÁrea;Matéria;Banca;Ano;Enunciado;Alternativa A;B;C;Gabarito\r\n'
    + 'Direito;Penal;FGV;2024;"Linha 1\r\nLinha ""2""; fim";um;"dois; três";;a\r\n;;;;;;;;\r\n'
    + 'Direito;Penal;FGV;2024;Já existe!;um;dois;;B\r\n'
    + 'Direito;Nova;FGV;;<b>Item</b>;;;;Certo\r\n';
  await enviar(page, 'q.csv', csv); await page.click('#qstConferir');
  await page.waitForSelector('#qstConf');
  assert.equal(await foco(page), 'qstConfT');
  const c = chamou(st, 'admin_importar_questoes')[0];
  assert.equal(c.p_simular, true); assert.equal(c.p_itens.length, 3);
  assert.equal(c.p_itens[0].enun, 'Linha 1\r\nLinha "2"; fim'); assert.deepEqual(c.p_itens[0].alts, { A: 'um', B: 'dois; três' }); assert.equal(c.p_itens[0].tipo, 'ME');
  assert.deepEqual([c.p_itens[2].tipo, c.p_itens[2].gab, c.p_itens[2].alts], ['CE', 'C', null]);
  assert.match(await page.textContent('#qstConfRes'), /3 questões lidas: 2 sem erro, 1 com erro, 1 possivelmente repetida/);
  assert.match(await page.textContent('tr[data-linha="3"]'), /<b>Item<\/b>[\s\S]*Ano: obrigatório[\s\S]*Matéria nova/);
  assert.ok(await page.isDisabled('#qstL-2')); assert.ok(!await page.isChecked('#qstL-1')); assert.ok(await page.isChecked('#qstL-0'));
  assert.equal(st.q.length, 1, 'conferir não grava');
  assert.match(await page.textContent('#qstGravar'), /Gravar 1 questão/);
  await page.check('#qstL-1'); assert.match(await page.textContent('#qstGravar'), /Gravar 2 questões/);
  await page.click('#qstGravar'); assert.match(await page.textContent('.dlg'), /parecem repetidas/); await page.click('[data-dlg=sim]');
  await page.waitForSelector('#qstChip-rascunho[aria-pressed=true]:has-text("(2)")');
  const g = chamou(st, 'admin_importar_questoes').at(-1);
  assert.deepEqual([g.p_simular, g.p_repetidas, g.p_itens.length], [false, true, 2]);
  // Windows-1252, vírgula
  await page.click('[data-act=qst-importar]');
  await enviar(page, 'q.csv', Buffer.from('area,materia,banca,ano,enunciado,gabarito\nDireito,Penal,FGV,2024,"Acentuação, ção",errado\n', 'latin1'));
  await page.click('#qstConferir'); await page.waitForSelector('#qstConf');
  assert.deepEqual([chamou(st, 'admin_importar_questoes').at(-1).p_itens[0].enun, chamou(st, 'admin_importar_questoes').at(-1).p_itens[0].gab], ['Acentuação, ção', 'E']);
  // arquivos ruins: recusados no navegador, sem chamada
  const n = chamou(st, 'admin_importar_questoes').length;
  for (const [txt, re] of [['a;b\n1;2', /coluna "enunciado"/], ['enunciado;xyz\n1;2', /Coluna desconhecida: xyz/], ['enunciado;enun\n1;2', /Coluna repetida/], ['enunciado;gab\nx;C;sobra', /linha 2 tem mais colunas/],
    ['enunciado;gab\n"abre;C', /aspas abertas/], ['[{', /JSON não pôde/], ['[1]', /lista de questões/], ['enunciado;gab\n' + 'x;C\n'.repeat(201), /limite é 200/]]) {
    await enviar(page, 'x.txt', txt); await page.click('#qstConferir');
    await page.waitForFunction(r => new RegExp(r).test(document.querySelector('#qstImpErro')?.textContent || ''), re.source);
  }
  assert.equal(chamou(st, 'admin_importar_questoes').length, n);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: importa JSON (inclusive o formato do site) e os modelos baixados funcionam', async () => {
  const st = { papel: 'editor' };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.click('[data-act=qst-importar]');
  await page.fill('#qstCola', JSON.stringify({ q: [{ id: 'x', src: 'oficial', area: 'Direito', materia: 'Penal', banca: 'FGV', ano: 2024, num: 3, tipo: 'ME', enun: 'Do site', alts: { A: 'a', B: 'b' }, gab: 'B', img: [] },
    { area: 'Direito', materia: 'Penal', ano: 2024, enunciado: 'Lista', alternativas: ['a', 'b', 'c'], gabarito: 'C', foo: 1 }] }));
  await page.click('#qstConferir'); await page.waitForSelector('#qstConf');
  const [a, b] = chamou(st, 'admin_importar_questoes')[0].p_itens;
  assert.ok(!('id' in a) && !('src' in a)); assert.match(await page.textContent('#qstConf'), /Campos ignorados do arquivo: id, src/);
  assert.deepEqual(b.alts, { A: 'a', B: 'b', C: 'c' });
  assert.match(await page.textContent('tr[data-linha="2"]'), /Campo desconhecido: "foo"/);
  for (const [sel, nome] of [['[data-act=qst-modelo]:not([data-json])', 'modelo-questoes.csv'], ['[data-act=qst-modelo][data-json]', 'modelo-questoes.json']]) {
    const [d] = await Promise.all([page.waitForEvent('download'), page.click(sel)]);
    assert.equal(d.suggestedFilename(), nome);
    const { readFile } = await import('node:fs/promises');
    await enviar(page, nome, await readFile(await d.path())); await page.click('#qstConferir');
    await page.waitForFunction(() => /2 questões lidas: 2 sem erro/.test(document.querySelector('#qstConfRes')?.textContent || '') && !document.querySelector('#qstConferir').disabled);
    const it = chamou(st, 'admin_importar_questoes').at(-1).p_itens;
    assert.equal(it[0].alts.B, 'Segunda; com ponto e vírgula'); assert.equal(it[1].tipo, 'CE');
  }
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('questões: carrega um banco pronto em lotes, retoma depois de falha e recusa arquivo ruim', async () => {
  const st = { papel: 'admin' }, envios = [], falhar = 2;
  const { page, ctx, problemas } = await abrirQuestoes(st);
  await page.route('**/rest/v1/rpc/carregar_oficiais', route => {
    if (route.request().method() === 'OPTIONS') return route.fallback();
    const b = route.request().postDataJSON(); envios.push(b.p_questoes);
    if (envios.length === falhar) return route.fulfill({ status: 400, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: '{"code":"22023","message":"Falha simulada."}' });
    return route.fulfill({ status: 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify({ questoes: 1, imagens: 0, puladas: 0 }) });
  });
  await page.click('[data-act=qst-importar]');
  const q = Array.from({ length: 130 }, (_, i) => ({ id: 'ceb-x-' + i, area: 'Direito', materia: 'Penal', banca: 'Cebraspe', orgao: 'PF', ano: 2025, cargo: 'Agente', prova: 'PF 2025', num: i + 1, tipo: i % 2 ? 'CE' : 'ME', ctx: '', enun: 'Item ' + i, alts: i % 2 ? null : { A: 'a', B: 'b' }, gab: i % 2 ? 'E' : 'B', img: [], fonte: 'https://x', src: 'oficial', ordem: 10001 + i }));
  const arq = d => page.setInputFiles('#qstBancoArq', { name: 'banco.json', mimeType: 'application/json', buffer: Buffer.from(typeof d === 'string' ? d : JSON.stringify(d)) });
  const msg = re => page.waitForFunction(r => new RegExp(r).test(document.querySelector('#qstBancoMsg').textContent), re.source);
  await page.click('#qstBancoBt'); await msg(/Escolha o arquivo/);
  await arq('{'); await page.click('#qstBancoBt'); await msg(/não é um JSON/);
  await arq({ q: [q[0], { ...q[1], gab: 'A' }] }); await page.click('#qstBancoBt'); await msg(/questão 2 do arquivo está incompleta/);
  await arq({ q: [q[0], q[0]] }); await page.click('#qstBancoBt'); await msg(/questão 2 do arquivo/);
  await arq({ q: [{ ...q[0], alts: { X: 'a', Y: 'b' }, gab: 'X' }] }); await page.click('#qstBancoBt'); await msg(/questão 1 do arquivo/);
  await arq({ q: [q[1], { ...q[0], alts: { A: null, B: ' ' }, gab: 'A' }] }); await page.click('#qstBancoBt'); await msg(/questão 2 do arquivo está incompleta/);
  await arq({ q: [{ ...q[0], img: ['f1'] }] }); await page.click('#qstBancoBt'); await msg(/questão 1 do arquivo tem figura/);
  assert.equal(envios.length, 0, 'arquivo ruim não envia nada');
  await arq({ q }); await page.click('#qstBancoBt');
  assert.match(await page.textContent('.dlg'), /130 questões entram direto no ar/); await page.click('[data-dlg=sim]');
  await msg(/Parou em 60 de 130.*Falha simulada.*mesmo arquivo/);
  await page.click('#qstBancoBt'); await page.click('[data-dlg=sim]'); await msg(/Pronto: 130 questões carregadas/);
  assert.deepEqual(envios.map(l => l.length), [60, 60, 60, 60, 10]);
  assert.deepEqual(envios.slice(2).flat().map(x => x.id), q.map(x => x.id));
  assert.equal(envios[2][0].num, '1'); assert.ok(!('src' in envios[2][0]));
  assert.deepEqual(problemas.filter(x => !/400/.test(String(x))), []);
  await ctx.close();
});

test('questões: papéis, moderação sem "Rascunho" e banco sem a 0019', async () => {
  const den = [{ id: 1, status: 'aberta', motivo: 'outro', detalhe: '', resposta: '', criado_em: '2026-12-20T10:00:00Z', historico: [], questao: { id: 'z', oficial: true, tipo: 'CE', enun: 'x', gab: 'C', situacao: 'rascunho' } }];
  let r = await abrirQuestoes({ papel: 'moderador', denuncias: den });
  assert.equal(await r.page.locator('#aba-questoes').count(), 0);
  await r.page.waitForSelector('#sit-1');
  assert.deepEqual(await r.page.$$eval('#sit-1 option', o => o.map(x => x.value)), ['', 'ativa', 'anulada', 'desatualizada', 'em_revisao']);
  assert.equal(await r.page.textContent('[data-situacao]'), 'Rascunho');
  await r.ctx.close();
  r = await abrirQuestoes({ papel: 'admin', sem0019: true });
  await r.page.waitForSelector('#qstSemMigracao');
  assert.match(await r.page.textContent('#qstSemMigracao'), /0019/);
  assert.deepEqual(r.problemas, []);
  await r.ctx.close();
});

test('questões: celular sem rolagem horizontal, nos dois temas', async () => {
  const longo = 'palavra'.repeat(40);
  const st = { papel: 'editor', contexto: { viewport: { width: 390, height: 800 } }, q: [base('m-1', { uso: { respostas: 2 }, nota: longo, situacao: 'em_revisao' }, { enun: longo, alts: { A: longo, B: 'b' }, img: [] })] };
  const { page, ctx, problemas } = await abrirQuestoes(st);
  const cabe = async onde => assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'rolagem horizontal em ' + onde);
  await page.waitForSelector('[data-qst="m-1"]'); await cabe('lista');
  await page.click('[data-act=qst-abrir]'); await page.waitForSelector('#qstForm'); await cabe('formulário');
  await page.click('[data-act=tema]'); await cabe('formulário claro');
  await page.click('[data-act=qst-voltar]'); await page.click('[data-act=qst-importar]');
  await page.fill('#qstCola', JSON.stringify([st.q[0].d])); await page.click('#qstConferir'); await page.waitForSelector('#qstConf'); await cabe('importação');
  assert.deepEqual(problemas, []);
  await ctx.close();
});
