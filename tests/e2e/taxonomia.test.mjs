// Testes E2E da taxonomia (Sprint 6, migração 0018).
// Aluno: filtro "Assunto" na aba Questões (só com matéria que tem assuntos), levado para o
// caderno e o simulado; banco sem a 0018 não mostra nada nem envia a chave.
// Equipe: aba Taxonomia (criar, renomear, mesclar, assuntos em árvore, classificar em lote).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, abrir, esperar, irPara } from './_infra.mjs';

const VERSAO = '2026-12-18-rascunho';
const chamadas = (fake, rpc) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + rpc);
const ultimo = (fake, rpc) => chamadas(fake, rpc).at(-1)?.body;

/* ---------- aluno ---------- */
const ASSUNTOS = [   // como assuntos_filtros() devolve (ordem alfabética, sem ordem de árvore)
  { id: 11, disciplina_id: 1, area: 'Direito', materia: 'Penal', pai_id: 10, nome: 'Furto', total: 2 },
  { id: 10, disciplina_id: 1, area: 'Direito', materia: 'Penal', pai_id: null, nome: 'Patrimônio', total: 3 },
  { id: 20, disciplina_id: 2, area: 'Direito', materia: 'Civil', pai_id: null, nome: 'Contratos <b>', total: 1 }
];
const VINC = { 'tx-1': [10], 'tx-2': [11], 'tx-3': [11], 'tx-6': [20] };
function aluno(st) {
  return async ({ route, p, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (!db.semeado) {
      db.semeado = true;
      for (let i = 1; i <= 7; i++) db.oficiais.push({ id: 'tx-' + i, src: 'oficial', area: 'Direito', banca: 'FGV', orgao: 'TJ', ano: 2023, cargo: '', prova: 'TJ', num: String(i),
        materia: i <= 5 ? 'Penal' : 'Civil', tipo: 'CE', ctx: '', enun: 'Item ' + i, alts: null, gab: 'C', img: [], fonte: '', ordem: i });
    }
    const filtrar = f => db.oficiais.filter(q => ['area', 'banca', 'prova', 'materia'].every(k => !f[k] || q[k] === f[k])
      && (!f.assunto || (VINC[q.id] || []).some(a => String(a) === f.assunto || String(ASSUNTOS.find(x => x.id === a).pai_id) === f.assunto)));
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : '';
    if (rpc === 'opcoes_filtros') {
      const g = new Map();
      for (const q of db.oficiais) { const k = [q.area, q.banca, q.prova, q.materia].join('|'); const o = g.get(k) || { src: 'oficial', area: q.area, banca: q.banca, prova: q.prova, materia: q.materia, ano: q.ano, tipo: q.tipo, total: 0, respondidas: 0, acertadas: 0 }; o.total++; g.set(k, o); }
      return json(route, 200, [...g.values()]);
    }
    if (rpc === 'buscar_questoes') return json(route, 200, filtrar(body.p_filtros).map(q => ({ ...q, gab: null, proximo_cursor: q.ordem + ':' + q.id })));
    if (rpc === 'contar_questoes') return json(route, 200, filtrar(body.p_filtros).length);
    if (rpc === 'assuntos_filtros' && !st.sem0018) { if (st.atraso) await new Promise(r => setTimeout(r, st.atraso)); return json(route, 200, st.assuntos || ASSUNTOS); }
    if (rpc === 'meus_cadernos') return json(route, 200, st.cadernos || []);
    if (rpc === 'salvar_caderno') { st.salvo = body; return json(route, 200, { id: 'c1', nome: body.p_nome, descricao: '', filtros: body.p_filtros, publico: false, codigo: 'x', ciclo: 1, n_manuais: 0 }); }
    if (rpc === 'questoes_do_caderno') return json(route, 200, []);
    if (rpc === 'progresso_caderno') return json(route, 200, { total: 0, respondidas: 0, acertos: 0, por_materia: [] });
    if (rpc === 'meus_simulados') return json(route, 200, []);
    if (rpc === 'criar_simulado') return json(route, 400, { code: 'P0001', message: 'Só há 2 questões com esses filtros (pedidas: 20).' });
    return undefined;
  };
}

test('assunto: aparece só para matéria com assuntos, filtra no servidor e é limpo ao trocar de matéria/área', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [aluno({})] });
  await irPara(page, 'questoes');
  await page.locator('#q-tx-1').waitFor();
  assert.ok(await esperar(() => chamadas(fake, 'assuntos_filtros').length === 1));
  assert.equal(await page.locator('#qfAss').count(), 0, 'sem matéria escolhida não há filtro de assunto');
  await page.selectOption('#qfMat', 'Circuitos');
  assert.equal(await page.locator('#qfAss').count(), 0, 'matéria sem assuntos');
  await page.selectOption('#qfMat', 'Penal');
  await page.locator('#qfAss').waitFor();
  assert.deepEqual((await page.$$eval('#qfAss option', o => o.map(x => x.textContent))), ['Todos', 'Patrimônio (3)', '\u2003Furto (2)']);
  assert.match(await page.textContent('label[for=qfAss]'), /^Assunto/);
  await page.selectOption('#qfAss', '10');
  await page.waitForFunction(() => !document.querySelector('#q-tx-4') && document.querySelector('#q-tx-2'));
  assert.deepEqual(ultimo(fake, 'buscar_questoes').p_filtros, { materia: 'Penal', assunto: '10' });
  assert.deepEqual(ultimo(fake, 'contar_questoes').p_filtros, { materia: 'Penal', assunto: '10' });
  assert.equal(await page.locator('#qfAss').inputValue(), '10');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qfAss', 'foco continua no filtro');
  // trocar a matéria limpa o assunto (e voltar não o traz de novo)
  await page.selectOption('#qfMat', 'Civil');
  await page.locator('#q-tx-7').waitFor();
  assert.deepEqual(ultimo(fake, 'buscar_questoes').p_filtros, { materia: 'Civil' });
  assert.equal(await page.locator('#qfAss option[value="20"]').textContent(), 'Contratos <b> (1)');
  await page.selectOption('#qfMat', 'Penal');
  assert.equal(await page.locator('#qfAss').inputValue(), '');
  // área também limpa
  await page.selectOption('#qfAss', '11');
  await page.click('[data-act="q-area"][data-v="Direito"]');
  await page.waitForFunction(() => document.querySelector('#q-tx-7'));
  assert.deepEqual(ultimo(fake, 'buscar_questoes').p_filtros, { area: 'Direito' });
  assert.equal(await page.locator('#qfAss').count(), 0);
  // "Limpar filtros"
  await page.selectOption('#qfMat', 'Penal'); await page.selectOption('#qfAss', '11');
  await page.click('[data-act="q-clear"]');
  await page.selectOption('#qfMat', 'Penal');
  assert.equal(await page.locator('#qfAss').inputValue(), '');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assunto: vai para o caderno e o simulado, com nome legível', async () => {
  const st = { cadernos: [{ id: 'c9', nome: 'Antigo', descricao: '', filtros: { materia: 'Penal', assunto: '11' }, publico: false, codigo: 'y', ciclo: 1, n_manuais: 0, total: 2, respondidas: 0, acertos: 0 }] };
  const { page, ctx, fake, problemas } = await abrir({ extras: [aluno(st)] });
  await irPara(page, 'questoes');
  await page.locator('#q-tx-1').waitFor();
  await page.selectOption('#qfMat', 'Penal');
  await page.selectOption('#qfAss', '11');
  await irPara(page, 'cadernos');
  await page.locator('#cad-c9').waitFor();
  assert.match(await page.locator('#cad-c9').innerText(), /Filtros: Penal · Furto/);
  await page.click('[data-act="cad-novo"]');
  assert.match(await page.locator('.cad-dlg').innerText(), /filtros atuais da aba Questões: Penal · Furto/);
  await page.fill('#cadNome', 'Furtos');
  await page.click('#cadDlgOk');
  assert.ok(await esperar(() => st.salvo));
  assert.deepEqual(st.salvo.p_filtros, { materia: 'Penal', assunto: '11' });
  await irPara(page, 'simulados');
  await page.locator('#simForm').waitFor();
  assert.match(await page.locator('#simResumoFiltros').innerText(), /Matéria: Penal · Assunto: Furto/);
  await page.click('#simCriarBtn');
  assert.ok(await esperar(() => chamadas(fake, 'criar_simulado').length === 1));
  assert.deepEqual(ultimo(fake, 'criar_simulado').p_filtros, { materia: 'Penal', assunto: '11' });
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assunto: lista que chega depois acrescenta o campo sem tirar o foco', async () => {
  const { page, ctx, problemas } = await abrir({ extras: [aluno({ atraso: 1500 })] });
  await irPara(page, 'questoes');
  await page.selectOption('#qfMat', 'Penal');
  await page.focus('#qfQ');
  assert.equal(await page.locator('#qfAss').count(), 0);
  await page.locator('#qfAss').waitFor();
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qfQ');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assunto: banco sem a 0018 (ou sem assuntos) não mostra nada e nunca envia a chave', async () => {
  for (const st of [{ sem0018: true }, { assuntos: [] }]) {
    const { page, ctx, fake, problemas } = await abrir({ extras: [aluno(st)] });
    await irPara(page, 'questoes');
    await page.locator('#q-tx-1').waitFor();
    await page.selectOption('#qfMat', 'Penal');
    await page.locator('#q-tx-6').waitFor({ state: 'detached' });
    assert.equal(await page.locator('#qfAss').count(), 0);
    for (const c of fake.db.chamadas) assert.ok(!c.body?.p_filtros || !('assunto' in c.body.p_filtros), 'enviou assunto');
    assert.deepEqual(problemas, []);
    await ctx.close();
  }
});

/* ---------- equipe ---------- */
function equipe(st) {
  Object.assign(st, { seq: 100, chamou: [],
    disciplinas: [{ id: 1, area: 'Direito', nome: 'Penal', ativo: true, ordem: 0, apelidos: [] }, { id: 2, area: 'Direito', nome: 'Dir. Penal', ativo: true, ordem: 0, apelidos: [] }, { id: 3, area: 'Engenharia', nome: 'Circuitos', ativo: true, ordem: 0, apelidos: [] }],
    assuntos: [{ id: 10, disciplina_id: 1, pai_id: null, nome: 'Patrimônio' }],
    questoes: Array.from({ length: 25 }, (_, i) => ({ id: 'p-' + (i + 1), disciplina_id: i < 23 ? 1 : 2, banca: 'FGV', orgao: 'TJ', ano: 2023, prova: 'TJ', num: String(i + 1), tipo: 'CE', situacao: 'ativa', enun: 'Enunciado ' + (i + 1) + (i === 4 ? ' <img src=x onerror=alert(1)>' : ''), assuntos: [] })) });
  const disc = d => ({ ...d, total: st.questoes.filter(q => q.disciplina_id === d.id).length, sem_assunto: st.questoes.filter(q => q.disciplina_id === d.id && !q.assuntos.length).length });
  return async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel, versao_termos: VERSAO, aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : '';
    if (rpc === 'admin_denuncias') return json(route, 200, { itens: [], proximo: null, contagem: {} });
    if (!/^admin_(taxonomia|salvar_disciplina|mesclar_disciplinas|salvar_assunto|classificar_questoes|questoes_taxonomia)$/.test(rpc)) return undefined;
    if (st.sem0018) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (!['admin', 'editor'].includes(st.papel)) return json(route, 403, { code: '42501', message: 'Acesso negado' });
    if (rpc !== 'admin_taxonomia' && rpc !== 'admin_questoes_taxonomia') st.chamou.push({ rpc, body });
    if (rpc === 'admin_taxonomia') return json(route, 200, { areas: [...new Set(st.disciplinas.map(d => d.area))].sort(), disciplinas: st.disciplinas.map(disc),
      assuntos: st.assuntos.map(a => ({ ...a, total: st.questoes.filter(q => q.assuntos.some(x => x.id === a.id)).length, diretas: 0 })), bancas: [{ id: 1, nome: 'FGV', total: 25 }], orgaos: [{ id: 1, nome: 'TJ', total: 25 }] });
    if (rpc === 'admin_salvar_disciplina') {
      if (st.disciplinas.some(d => d.id !== body.p_id && d.nome.toLowerCase() === body.p_nome.toLowerCase())) return json(route, 409, { code: '23505', message: 'Já existe a matéria "Dir. Penal" nesta área usando este nome.' });
      let d = st.disciplinas.find(x => x.id === body.p_id);
      if (!d) { d = { id: ++st.seq, area: body.p_area, ativo: true, ordem: 0, apelidos: [] }; st.disciplinas.push(d); }
      else if (d.nome !== body.p_nome) d.apelidos.push(d.nome);
      d.nome = body.p_nome; return json(route, 200, disc(d));
    }
    if (rpc === 'admin_mesclar_disciplinas') {
      const o = st.disciplinas.find(d => d.id === body.p_origem), d = st.disciplinas.find(x => x.id === body.p_destino);
      for (const q of st.questoes) if (q.disciplina_id === o.id) q.disciplina_id = d.id;
      d.apelidos.push(o.nome); st.disciplinas = st.disciplinas.filter(x => x !== o); return json(route, 200, disc(d));
    }
    if (rpc === 'admin_salvar_assunto') {
      let a = st.assuntos.find(x => x.id === body.p_id);
      if (!a) { a = { id: ++st.seq, disciplina_id: body.p_disciplina }; st.assuntos.push(a); }
      a.nome = body.p_nome; a.pai_id = body.p_pai; return json(route, 200, a);
    }
    if (rpc === 'admin_classificar_questoes') {
      const a = st.assuntos.find(x => x.id === body.p_assunto); let n = 0;
      for (const q of st.questoes) if (body.p_questoes.includes(q.id)) { const tem = q.assuntos.some(x => x.id === a.id); if (body.p_remover ? tem : !tem) { n++; q.assuntos = body.p_remover ? q.assuntos.filter(x => x.id !== a.id) : q.assuntos.concat({ id: a.id, nome: a.nome }); } }
      return json(route, 200, { alteradas: n, sem_mudanca: body.p_questoes.length - n });
    }
    const f = body.p_filtros, l = st.questoes.filter(q => q.disciplina_id === f.disciplina && (!f.sem_assunto || !q.assuntos.length) && (!f.texto || q.enun.toLowerCase().includes(f.texto.toLowerCase())));
    const i = body.p_cursor ? l.findIndex(q => ':' + q.id === body.p_cursor) + 1 : 0, pg = l.slice(i, i + body.p_limite);
    return json(route, 200, { itens: pg, total: l.length, proximo: pg.length === body.p_limite ? ':' + pg.at(-1).id : null });
  };
}
async function abrirTaxonomia(st) {
  const r = await abrir({ extras: [equipe(st)], ...(st.contexto ? { contexto: st.contexto } : {}) });
  await r.page.goto(env.base + 'admin.html#taxonomia');
  await r.page.waitForSelector('#painel, #semAcesso');
  return r;
}

test('taxonomia: editor cria matéria, renomeia com aviso e mescla com confirmação forte', async () => {
  const st = { papel: 'editor' };
  const { page, ctx, problemas } = await abrirTaxonomia(st);
  await page.waitForSelector('tr[data-disc="1"]');
  assert.deepEqual(await page.$$eval('[role=tab]', e => e.map(x => x.textContent.trim())), ['Denúncias', 'Taxonomia', 'Questões']);
  assert.match(await page.textContent('tr[data-disc="1"]'), /Penal\s*23\s*23/);
  assert.match(await page.textContent('#taxBancas'), /FGV \(25\)/);
  // criar
  await page.fill('#taxNovaArea', 'Direito'); await page.fill('#taxNovaNome', 'Processo Penal');
  await page.click('form[data-form=tax-nova] button');
  await page.waitForSelector('#taxDT:has-text("Processo Penal")');
  assert.deepEqual(st.chamou[0], { rpc: 'admin_salvar_disciplina', body: { p_id: null, p_area: 'Direito', p_nome: 'Processo Penal', p_ordem: null, p_ativo: null } });
  // renomear: cancelar não grava; erro do servidor aparece; confirmar grava
  await page.click('[data-act=tax-voltar]');
  assert.equal(await page.evaluate(() => document.activeElement.dataset.act), 'tax-abrir', 'foco volta para a matéria');
  await page.click('tr[data-disc="1"] [data-act=tax-abrir]');
  await page.fill('#taxNome', 'Direito Penal');
  await page.click('form[data-form=tax-editar] button[type=submit]');
  assert.match(await page.textContent('.dlg'), /23 questões oficiais mudam[\s\S]*cadernos[\s\S]*Simulados em andamento mantêm o peso/);
  await page.click('[data-dlg=nao]');
  assert.equal(st.chamou.length, 1);
  await page.click('form[data-form=tax-editar] button[type=submit]');
  await page.click('[data-dlg=sim]');
  await page.waitForSelector('#taxDT:has-text("Direito Penal")');
  assert.deepEqual(st.chamou[1].body, { p_id: 1, p_area: null, p_nome: 'Direito Penal', p_ordem: 0, p_ativo: true });
  assert.match(await page.textContent('#taxApelidos'), /Nomes antigos: Penal/);
  await page.fill('#taxNome', 'dir. penal');
  await page.click('form[data-form=tax-editar] button[type=submit]'); await page.click('[data-dlg=sim]');
  await page.waitForSelector('.toast.err:has-text("Já existe a matéria")');
  // mesclar: só matérias da mesma área; exige digitar MESCLAR
  assert.deepEqual(await page.$$eval('#taxDestino option', o => o.map(x => x.textContent)), ['Escolha…', 'Dir. Penal (2)', 'Processo Penal (0)']);
  await page.click('[data-act=tax-voltar]');
  await page.click('tr[data-disc="2"] [data-act=tax-abrir]');
  await page.selectOption('#taxDestino', '1');
  await page.click('form[data-form=tax-mesclar] button');
  assert.match(await page.textContent('.dlg'), /2 questões oficiais passam para “Direito Penal”[\s\S]*Não há botão para desfazer/);
  assert.ok(await page.locator('[data-dlg=sim]').isDisabled());
  await page.fill('#dlgDigitar', 'mesclar');
  await page.click('[data-dlg=sim]');
  await page.waitForSelector('#taxDT:has-text("Direito Penal")');
  assert.deepEqual(st.chamou.at(-1), { rpc: 'admin_mesclar_disciplinas', body: { p_origem: 2, p_destino: 1 } });
  assert.match(await page.textContent('[data-disc-aberta="1"]'), /25 questões oficiais/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('taxonomia: assuntos em árvore e classificação em lote com busca, paginação e "sem assunto"', async () => {
  const st = { papel: 'admin' };
  const { page, ctx, fake, problemas } = await abrirTaxonomia(st);
  await page.click('tr[data-disc="1"] [data-act=tax-abrir]');
  await page.waitForSelector('[data-q="p-20"]');
  assert.deepEqual(ultimo(fake, 'admin_questoes_taxonomia'), { p_filtros: { disciplina: 1, sem_assunto: true }, p_cursor: null, p_limite: 20 });
  assert.equal(await page.locator('[data-q] img').count(), 0, 'enunciado é escapado');
  // subassunto
  await page.fill('#taxAssNome', 'Furto'); await page.selectOption('#taxAssPai', '10');
  await page.click('form[data-form=tax-assunto] button[type=submit]');
  await page.waitForSelector('li[data-nivel="1"]:has-text("Furto")');
  assert.deepEqual(st.chamou[0].body, { p_id: null, p_disciplina: 1, p_pai: 10, p_nome: 'Furto' });
  const furto = st.assuntos[1].id;
  // editar: não oferece ele mesmo nem os de dentro como pai
  await page.click('[data-act=tax-ass-editar][data-id="10"]');
  assert.deepEqual(await page.$$eval('#taxAssPai option', o => o.map(x => x.textContent)), ['(assunto principal)']);
  await page.fill('#taxAssNome', 'Crimes patrimoniais');
  await page.click('form[data-form=tax-assunto] button[type=submit]');
  await page.waitForSelector('li[data-ass="10"]:has-text("Crimes patrimoniais")');
  assert.deepEqual(st.chamou[1].body, { p_id: 10, p_disciplina: 1, p_pai: null, p_nome: 'Crimes patrimoniais' });
  // paginação mantém o que foi marcado
  await page.check('[data-tax-q="p-1"]');
  await page.click('[data-act=tax-mais]');
  await page.waitForSelector('[data-q="p-23"]');
  assert.equal(await page.locator('[data-q]').count(), 23);
  assert.ok(await page.isChecked('[data-tax-q="p-1"]'));
  await page.check('[data-tax-q="p-23"]');
  assert.equal(await page.textContent('#taxNMarc'), '2 marcadas');
  // sem assunto escolhido: avisa e não grava
  await page.click('[data-act=tax-classificar]:not([data-remover])');
  await page.waitForSelector('.toast.err:has-text("Escolha o assunto")');
  await page.selectOption('#taxAlvo', String(furto));
  await page.click('[data-act=tax-classificar]:not([data-remover])');
  await page.waitForFunction(() => /^21 questões com estes/.test(document.querySelector('#taxQTotal').textContent));
  assert.deepEqual(st.chamou.at(-1).body, { p_questoes: ['p-1', 'p-23'], p_assunto: furto, p_remover: false });
  assert.equal(await page.locator('[data-q="p-1"]').count(), 0, 'classificada sai da lista "sem assunto"');
  assert.match(await page.textContent('li[data-nivel="1"]'), /2 questões/);
  // busca em todas e retira
  await page.uncheck('#taxSem'); await page.fill('#taxTexto', 'enunciado 23');
  await page.click('form[data-form=tax-busca] button');
  await page.waitForFunction(() => document.querySelectorAll('[data-q]').length === 1);
  assert.deepEqual(ultimo(fake, 'admin_questoes_taxonomia').p_filtros, { disciplina: 1, texto: 'enunciado 23' });
  assert.match(await page.textContent('[data-q="p-23"]'), /Assuntos: Furto/);
  await page.click('[data-act=tax-todas]');
  await page.selectOption('#taxAlvo', String(furto));
  await page.click('[data-remover]');
  await page.waitForFunction(() => /Sem assunto/.test(document.querySelector('[data-q="p-23"]')?.textContent || ''));
  assert.equal(st.chamou.at(-1).body.p_remover, true);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('taxonomia: moderador não vê a aba; banco sem a 0018 mostra aviso; cabe no celular nos dois temas', async () => {
  const mod = await abrirTaxonomia({ papel: 'moderador' });
  assert.equal(await mod.page.locator('#aba-taxonomia').count(), 0);
  assert.equal(chamadas(mod.fake, 'admin_taxonomia').length, 0);
  await mod.ctx.close();
  const sem = await abrirTaxonomia({ papel: 'admin', sem0018: true });
  await sem.page.waitForSelector('.aviso.err:has-text("0018 (taxonomia)")');
  assert.deepEqual(sem.problemas, []);
  await sem.ctx.close();
  const cel = await abrirTaxonomia({ papel: 'admin', contexto: { viewport: { width: 360, height: 740 } } });
  const largura = () => cel.page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  await cel.page.waitForSelector('tr[data-disc="1"]');
  assert.ok(await largura() <= 0, 'lista estoura a tela');
  await cel.page.click('tr[data-disc="1"] [data-act=tax-abrir]');
  await cel.page.waitForSelector('[data-q="p-1"]');
  assert.ok(await largura() <= 0, 'matéria estoura a tela');
  if (process.env.FOTOS) { await cel.page.screenshot({ path: process.env.FOTOS + '/cel.png' }); await cel.page.click('[data-act=tema]'); await cel.page.setViewportSize({ width: 1200, height: 900 }); await cel.page.screenshot({ path: process.env.FOTOS + '/claro.png' }); }
  assert.deepEqual(cel.problemas, []);
  await cel.ctx.close();
});
