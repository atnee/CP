// Testes E2E dos cadernos personalizados (Sprint 5, migração 0013): criar a
// partir dos filtros da aba Questões, adicionar pelo cartão da questão,
// resolver (resposta sempre pelo rpc/responder), progresso do ciclo, reiniciar,
// tornar público + link, duplicar pelo link #caderno=<código>, duplicar/excluir
// e banco sem a 0013 (aba some, nada quebra).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

/* Supabase simulado dos cadernos: guarda os cadernos em memória e calcula
   questões (escolhidas ∪ filtros) e progresso por ciclo como o banco. */
function cadExtras(st) {
  st.cadernos = st.cadernos || [];
  st.tent = st.tent || [];   // { id, ok, t }
  let seq = 0;
  const novoId = () => 'c0000000-0000-0000-0000-' + String(++seq).padStart(12, '0');
  const novoCod = () => 'cod' + String(Date.now() % 1e9) + seq;
  const pub = c => { const { dono, manuais, ...r } = c; return { ...r, n_manuais: manuais.length }; };
  const casa = (q, f) => ['area', 'banca', 'prova', 'materia'].every(k => !f[k] || q[k] === f[k]);
  const ids = (c, db) => {
    const todas = db.oficiais;
    const fil = Object.keys(c.filtros || {}).length ? todas.filter(q => casa(q, c.filtros)).map(q => q.id) : [];
    return todas.filter(q => c.manuais.includes(q.id) || fil.includes(q.id)).map(q => ({ q, manual: c.manuais.includes(q.id) }));
  };
  const sit = (c, id) => { const t = st.tent.filter(x => x.id === id && x.t >= Date.parse(c.ciclo_iniciado_em)); return t.length ? t[t.length - 1] : null; };
  const prog = (c, db) => {
    const l = ids(c, db).map(({ q }) => ({ q, s: sit(c, q.id) }));
    const por = new Map();
    for (const { q, s } of l) { const m = por.get(q.materia) || { materia: q.materia, total: 0, respondidas: 0, acertos: 0 }; m.total++; if (s) m.respondidas++; if (s && s.ok) m.acertos++; por.set(q.materia, m); }
    return { caderno_id: c.id, ciclo: c.ciclo, ciclo_iniciado_em: c.ciclo_iniciado_em, total: l.length, manuais: c.manuais.length,
      respondidas: l.filter(x => x.s).length, acertos: l.filter(x => x.s && x.s.ok).length, por_materia: [...por.values()] };
  };
  const meu = (id) => st.cadernos.find(c => c.id === id && c.dono === 'eu');
  const erro = (route, json, msg) => json(route, 400, { code: 'P0001', message: msg });
  st.criar = (o) => { const c = { id: novoId(), nome: o.nome, descricao: o.descricao || '', filtros: o.filtros || {}, publico: !!o.publico, codigo: o.codigo || novoCod(), ciclo: 1,
    ciclo_iniciado_em: new Date(Date.now() - 1000).toISOString(), criado_em: new Date().toISOString(), atualizado_em: new Date().toISOString(), dono: o.dono || 'eu', manuais: o.manuais || [] };
    st.cadernos.unshift(c); return c; };
  return async ({ route, p, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : null;
    if (rpc === 'responder') {   // registra a tentativa e deixa o tratador padrão responder
      const q = db.oficiais.find(x => x.id === body.p_questao_id);
      st.tent.push({ id: q.id, ok: body.p_resposta === q.gab, t: Date.now() });
      return undefined;
    }
    if (rpc === 'meus_cadernos') return json(route, 200, st.cadernos.filter(c => c.dono === 'eu').map(c => { const pr = prog(c, db); return { ...pub(c), total: pr.total, respondidas: pr.respondidas, acertos: pr.acertos }; }));
    if (rpc === 'salvar_caderno') {
      if (!body.p_id) return json(route, 200, pub(st.criar({ nome: body.p_nome, descricao: body.p_descricao, filtros: body.p_filtros || {}, publico: body.p_publico })));
      const c = meu(body.p_id); if (!c) return erro(route, json, 'Caderno não encontrado.');
      c.nome = body.p_nome; c.descricao = body.p_descricao || '';
      if (body.p_filtros) c.filtros = body.p_filtros;
      if (body.p_publico !== null && body.p_publico !== undefined) c.publico = body.p_publico;
      return json(route, 200, pub(c));
    }
    if (rpc === 'excluir_caderno') { const c = meu(body.p_id); if (!c) return erro(route, json, 'Caderno não encontrado.'); st.cadernos = st.cadernos.filter(x => x !== c); return json(route, 200, true); }
    if (rpc === 'adicionar_ao_caderno') {
      const c = meu(body.p_caderno); if (!c) return erro(route, json, 'Caderno não encontrado.');
      let n = 0; for (const id of body.p_questoes) if (!c.manuais.includes(id)) { c.manuais.push(id); n++; }
      return json(route, 200, { adicionadas: n, ignoradas: body.p_questoes.length - n, n_manuais: c.manuais.length });
    }
    if (rpc === 'remover_do_caderno') { const c = meu(body.p_caderno); const tinha = c.manuais.includes(body.p_questao); c.manuais = c.manuais.filter(x => x !== body.p_questao); return json(route, 200, tinha); }
    if (rpc === 'reiniciar_caderno') { const c = meu(body.p_id); c.ciclo++; c.ciclo_iniciado_em = new Date().toISOString(); return json(route, 200, pub(c)); }
    if (rpc === 'duplicar_caderno') {
      const o = body.p_id ? meu(body.p_id) : st.cadernos.find(c => c.codigo === body.p_codigo && (c.publico || c.dono === 'eu'));
      if (!o) return erro(route, json, 'Caderno não encontrado.');
      return json(route, 200, pub(st.criar({ nome: o.dono === 'eu' ? o.nome + ' (cópia)' : o.nome, descricao: o.descricao, filtros: o.filtros, manuais: [...o.manuais] })));
    }
    if (rpc === 'questoes_do_caderno') {
      const c = meu(body.p_id); if (!c) return erro(route, json, 'Caderno não encontrado.');
      return json(route, 200, ids(c, db).map(({ q, manual }) => {
        const r = db.respostas.get(q.id), s = sit(c, q.id);
        return { ...q, gab: r ? q.gab : null, obs: null, situacao: 'ativa', marcada: r ? r.marcada : null, acertou: r ? r.acertou : null,
          acertos: r ? r.acertos : null, erros: r ? r.erros : null, favorita: false, proximo_cursor: ':' + q.id, manual, respondida_ciclo: !!s, acertou_ciclo: !!(s && s.ok) };
      }));
    }
    if (rpc === 'progresso_caderno') { const c = meu(body.p_id); if (!c) return erro(route, json, 'Caderno não encontrado.'); return json(route, 200, prog(c, db)); }
    if (rpc === 'caderno_publico') {
      const c = st.cadernos.find(x => x.codigo === body.p_codigo && x.publico);
      if (!c) return erro(route, json, 'Caderno não encontrado ou não é público.');
      return json(route, 200, { nome: c.nome, descricao: c.descricao, filtros: c.filtros, codigo: c.codigo, meu: c.dono === 'eu', total: ids(c, db).length, manuais: c.manuais.length });
    }
    return undefined;
  };
}
const chamadas = (fake, rpc) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + rpc);

test('cadernos: cria a partir dos filtros da aba Questões, resolve pelo servidor e mostra o progresso', async () => {
  const st = {};
  const { page, ctx, fake, problemas } = await abrir({ extras: [cadExtras(st)] });
  await page.locator('[data-act="tab"][data-tab="cadernos"]:not([disabled])').waitFor();   // sem edital, a aba funciona
  // filtro na aba Questões
  await irPara(page, 'questoes');
  await page.locator('#q-fgv-t-1').waitFor();
  await page.selectOption('#qfBanca', 'FGV');
  await irPara(page, 'cadernos');
  await page.locator('#cadLista').waitFor();
  assert.match(await page.locator('#cadLista').innerText(), /ainda não tem cadernos/);
  await page.click('[data-act="cad-novo"]');
  await page.locator('#cadNome').waitFor();
  assert.ok(await page.locator('input[name=cadF][value=atuais]').isChecked(), 'filtros atuais vêm marcados');
  assert.match(await page.locator('.cad-dlg').innerText(), /FGV/);
  await page.fill('#cadNome', 'Ética FGV');
  await page.fill('#cadDesc', 'Para a OAB');
  await page.click('#cadDlgOk');
  assert.ok(await esperar(() => chamadas(fake, 'salvar_caderno').length === 1));
  assert.deepEqual(chamadas(fake, 'salvar_caderno')[0].body, { p_id: null, p_nome: 'Ética FGV', p_descricao: 'Para a OAB', p_filtros: { banca: 'FGV' }, p_publico: null });
  // abre o caderno: só a questão da FGV, sem gabarito, para responder
  await page.locator('#cadAberto').waitFor();
  await page.locator('#cadQs #q-fgv-t-1').waitFor();
  assert.equal(await page.locator('#cadQs #q-ceb-t-1').count(), 0);
  await page.locator('[data-cad="progresso"]').waitFor();
  assert.match(await page.locator('[data-cad="progresso"]').innerText(), /0 de 1 questão resolvida/);
  await page.click('#cadQs [data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('#cadQs [data-act="q-answer"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 1), 'resposta foi para rpc/responder');
  await page.locator('#cadQs #q-fgv-t-1 .qres.ok').waitFor();
  assert.ok(await esperar(() => chamadas(fake, 'progresso_caderno').length >= 2), 'progresso recarregado depois de responder');
  await page.locator('[data-cad="progresso"]', { hasText: '1 de 1 questão resolvida' }).waitFor();
  assert.match(await page.locator('[data-cad="progresso"]').innerText(), /1 certas \(100%\)/);
  // a lista também mostra o progresso
  await page.click('[data-act="cad-voltar"]');
  await page.locator('#cadLista .cad-item').waitFor();
  assert.match(await page.locator('#cadLista').innerText(), /Ética FGV[\s\S]*Filtros: FGV[\s\S]*1 de 1 questão resolvida · 100% de acerto/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: "Adicionar ao caderno" no cartão cria um caderno novo e a questão pode ser removida', async () => {
  const st = {};
  const { page, ctx, fake, problemas } = await abrir({ extras: [cadExtras(st)] });
  await irPara(page, 'questoes');
  await page.locator('#q-ceb-t-1 [data-act="cad-add"]').waitFor();
  await page.click('#q-ceb-t-1 [data-act="cad-add"]');
  await page.locator('#cadAddNome').waitFor();
  await page.fill('#cadAddNome', 'Revisar Ohm');
  await page.click('#cadAddOk');
  assert.ok(await esperar(() => chamadas(fake, 'adicionar_ao_caderno').length === 1));
  const sal = chamadas(fake, 'salvar_caderno')[0].body;
  assert.equal(sal.p_nome, 'Revisar Ohm'); assert.deepEqual(sal.p_filtros, {});
  assert.deepEqual(chamadas(fake, 'adicionar_ao_caderno')[0].body.p_questoes, ['ceb-t-1']);
  await page.locator('.toast', { hasText: 'Revisar Ohm' }).waitFor();
  // de novo, agora escolhendo o caderno existente: já estava lá
  await page.click('#q-ceb-t-1 [data-act="cad-add"]');
  await page.locator('input[name=cadAdd]:checked').waitFor();
  assert.equal(await page.locator('input[name=cadAdd]').count(), 2);
  await page.click('#cadAddOk');
  await page.locator('.toast', { hasText: 'já estava' }).waitFor();
  // abre o caderno e remove a questão escolhida
  await irPara(page, 'cadernos');
  await page.locator('#cadLista .cad-item').waitFor();
  assert.match(await page.locator('#cadLista').innerText(), /Revisar Ohm[\s\S]*1 questão escolhida/);
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.locator('#cadQs #q-ceb-t-1').waitFor();
  await page.click('[data-act="cad-remover"][data-id="ceb-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'remover_do_caderno').length === 1));
  await page.locator('#cadQs', { hasText: 'Nenhuma questão neste caderno' }).waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: reiniciar pede confirmação, zera o progresso e a questão volta para responder', async () => {
  const st = {};
  const ext = cadExtras(st);
  st.criar({ nome: 'Circuitos', filtros: { materia: 'Circuitos' } });
  const { page, ctx, fake, problemas } = await abrir({ extras: [ext] });
  await irPara(page, 'cadernos');
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.locator('#cadQs #q-ceb-t-1').waitFor();
  await page.click('#cadQs [data-act="q-pick"][data-id="ceb-t-1"][data-l="E"]');
  await page.click('#cadQs [data-act="q-answer"][data-id="ceb-t-1"]');
  await page.locator('#cadQs #q-ceb-t-1 .qres.bad').waitFor();
  await page.locator('[data-cad="progresso"]', { hasText: '1 de 1' }).waitFor();
  // cancelar não reinicia
  await page.click('[data-act="cad-reiniciar"]');
  await page.locator('#dlgM').waitFor();
  assert.match(await page.locator('#dlgM').innerText(), /respostas antigas continuam guardadas/);
  await page.click('[data-dlg="no"]');
  assert.equal(chamadas(fake, 'reiniciar_caderno').length, 0);
  await page.click('[data-act="cad-reiniciar"]');
  await page.click('[data-dlg="yes"]');
  assert.ok(await esperar(() => chamadas(fake, 'reiniciar_caderno').length === 1));
  await page.locator('[data-cad="progresso"]', { hasText: '0 de 1' }).waitFor();
  await page.locator('#cadQs #q-ceb-t-1 [data-act="q-answer"]').waitFor();   // sem a resposta anterior
  assert.equal(await page.locator('#cadQs #q-ceb-t-1 .qres').count(), 0);
  assert.match(await page.locator('#cadAberto').innerText(), /ciclo 2/);
  // responde no ciclo 2 (gabarito já está no navegador, mas vai ao servidor)
  await page.click('#cadQs [data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
  await page.click('#cadQs [data-act="q-answer"][data-id="ceb-t-1"]');
  assert.ok(await esperar(() => chamadas(fake, 'responder').length === 2));
  await page.locator('[data-cad="progresso"]', { hasText: '1 de 1' }).waitFor();
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['ceb-t-1'].c + window.__estudos.state.qb.ans['ceb-t-1'].e), 2, 'histórico mantido');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: questão reaberta pelo ciclo só fica "para responder" dentro do caderno', async () => {
  const st = {};
  const ext = cadExtras(st);
  st.criar({ nome: 'Circuitos', filtros: { materia: 'Circuitos' } });
  const { page, ctx, fake, problemas } = await abrir({ extras: [ext] });
  await irPara(page, 'cadernos');
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.locator('#cadQs #q-ceb-t-1').waitFor();
  await page.click('#cadQs [data-act="q-pick"][data-id="ceb-t-1"][data-l="E"]');
  await page.click('#cadQs [data-act="q-answer"][data-id="ceb-t-1"]');
  await page.locator('#cadQs #q-ceb-t-1 .qres.bad').waitFor();
  await page.click('[data-act="cad-reiniciar"]');
  await page.click('[data-dlg="yes"]');
  await page.locator('#cadQs #q-ceb-t-1 [data-act="q-answer"]').waitFor();
  assert.equal(await page.evaluate(() => window.__estudos.ui.qredo.has('ceb-t-1')), true);
  await irPara(page, 'questoes');
  assert.equal(await page.evaluate(() => window.__estudos.ui.qredo.has('ceb-t-1')), false, 'fora do caderno a resposta volta a aparecer');
  await irPara(page, 'cadernos');
  await page.locator('#cadQs #q-ceb-t-1 [data-act="q-answer"]').waitFor();
  assert.equal(await page.locator('#cadQs #q-ceb-t-1 .qres').count(), 0, 'de volta ao caderno, continua para responder no ciclo');
  assert.equal(await page.evaluate(() => window.__estudos.ui.qredo.has('ceb-t-1')), true);
  assert.equal(chamadas(fake, 'responder').length, 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: tornar público mostra o link; link #caderno= abre o caderno de outra pessoa com "Duplicar para mim"', async () => {
  const st = {};
  const ext = cadExtras(st);
  st.criar({ nome: 'Meu caderno', filtros: { banca: 'FGV' } });
  st.criar({ nome: 'Ética da Ana', descricao: 'Seleção para a OAB', filtros: {}, publico: true, codigo: 'abcDEF1234567890', dono: 'outra', manuais: ['fgv-t-1'] });
  const { page, ctx, fake, problemas } = await abrir({ extras: [ext] });
  await irPara(page, 'cadernos');
  await page.locator('#cadLista .cad-item').waitFor();
  assert.equal(await page.locator('#cadLista .cad-item').count(), 1, 'só os próprios cadernos na lista');
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.locator('#cadPub').waitFor();
  assert.equal(await page.locator('#cadLink').count(), 0);
  await page.check('#cadPub');
  assert.ok(await esperar(() => chamadas(fake, 'salvar_caderno').some(c => c.body.p_publico === true)));
  await page.locator('#cadLink').waitFor();
  const cod = st.cadernos.find(c => c.nome === 'Meu caderno').codigo;
  assert.ok((await page.locator('#cadLink').inputValue()).endsWith('#caderno=' + cod));
  // link de outra pessoa (hashchange)
  await page.evaluate(() => { location.hash = '#caderno=abcDEF1234567890'; });
  await page.locator('#cadPublico h1').waitFor();
  const txt = await page.locator('#cadPublico').innerText();
  assert.match(txt, /Ética da Ana/); assert.match(txt, /Seleção para a OAB/); assert.match(txt, /1 questão para você/);
  await page.click('[data-act="cad-dup-publico"]');
  assert.ok(await esperar(() => chamadas(fake, 'duplicar_caderno').length === 1));
  assert.deepEqual(chamadas(fake, 'duplicar_caderno')[0].body, { p_id: null, p_codigo: 'abcDEF1234567890' });
  await page.locator('#cadAberto h1', { hasText: 'Ética da Ana' }).waitFor();
  await page.locator('#cadQs #q-fgv-t-1').waitFor();
  assert.equal(st.cadernos.filter(c => c.dono === 'eu').length, 2);
  // link aberto ao carregar a página (sessão já salva)
  await page.evaluate(() => history.replaceState(null, '', '#caderno=abcDEF1234567890'));
  await page.reload();
  await page.locator('#cadPublico h1', { hasText: 'Ética da Ana' }).waitFor();
  // link inválido/privado: aviso, sem quebrar
  await page.evaluate(() => { location.hash = '#caderno=naoexiste'; });
  await page.locator('#cadPublico .qwarn').waitFor();
  assert.match(await page.locator('#cadPublico').innerText(), /não existe mais ou deixou de ser público/);
  await page.click('[data-act="cad-fechar-publico"]');
  await page.locator('#cadLista').waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: duplicar o próprio caderno e excluir com confirmação', async () => {
  const st = {};
  const ext = cadExtras(st);
  st.criar({ nome: 'Ética', filtros: { materia: 'Ética' } });
  const { page, ctx, fake, problemas } = await abrir({ extras: [ext] });
  await irPara(page, 'cadernos');
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.locator('#cadQs #q-fgv-t-1').waitFor();
  await page.click('[data-act="cad-duplicar"]');
  assert.ok(await esperar(() => chamadas(fake, 'duplicar_caderno').length === 1));
  await page.locator('#cadAberto h1', { hasText: 'Ética (cópia)' }).waitFor();
  await page.click('[data-act="cad-excluir"]');
  await page.locator('#dlgM').waitFor();
  assert.match(await page.locator('#dlgM').innerText(), /Ética \(cópia\)/);
  await page.click('[data-dlg="yes"]');
  assert.ok(await esperar(() => chamadas(fake, 'excluir_caderno').length === 1));
  await page.locator('#cadLista .cad-item').waitFor();
  assert.equal(await page.locator('#cadLista .cad-item').count(), 1);
  assert.match(await page.locator('#cadLista').innerText(), /^(?![\s\S]*cópia)/);
  // editar: nome e filtros mantidos
  await page.click('#cadLista [data-act="cad-abrir"]');
  await page.click('[data-act="cad-editar"]');
  await page.locator('#cadNome').waitFor();
  assert.equal(await page.locator('#cadNome').inputValue(), 'Ética');
  assert.ok(await page.locator('input[name=cadF][value=manter]').isChecked());
  await page.fill('#cadNome', 'Ética profissional');
  await page.click('#cadDlgOk');
  assert.ok(await esperar(() => chamadas(fake, 'salvar_caderno').length === 1));
  assert.equal(chamadas(fake, 'salvar_caderno')[0].body.p_filtros, null);
  await page.locator('#cadAberto h1', { hasText: 'Ética profissional' }).waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('cadernos: banco sem a migração 0013 esconde a aba e o botão do cartão, sem quebrar', async () => {
  const { page, ctx, fake, problemas } = await abrir();   // sem tratadores: RPCs dos cadernos respondem 404
  assert.ok(await esperar(() => chamadas(fake, 'meus_cadernos').length >= 1));
  await page.locator('#side [data-act="tab"][data-tab="cadernos"]').waitFor({ state: 'detached' });
  await irPara(page, 'questoes');
  await page.locator('#q-fgv-t-1').waitFor();
  assert.equal(await page.locator('[data-act="cad-add"]').count(), 0);
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.locator('#q-fgv-t-1 .qres.ok').waitFor();
  await page.evaluate(() => { location.hash = '#cadernos'; });
  await page.locator('[data-cad="indisponivel"]').waitFor();
  // link compartilhado num banco antigo: aviso, nada quebra
  await page.evaluate(() => { location.hash = '#caderno=abcDEF1234567890'; });
  await page.locator('[data-cad="indisponivel"]').waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
  // banco antigo inteiro (até 0006 ou menos): mesma coisa
  const b = await abrir({ semMigracao: true });
  await b.page.locator('#side [data-act="tab"][data-tab="questoes"]').waitFor();
  assert.ok(await esperar(() => chamadas(b.fake, 'meus_cadernos').length >= 1));
  await b.page.locator('#side [data-act="tab"][data-tab="cadernos"]').waitFor({ state: 'detached' });
  assert.deepEqual(b.problemas, []);
  await b.ctx.close();
});
