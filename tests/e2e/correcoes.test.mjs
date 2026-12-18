// Testes E2E das correções da Sprint 3 (achados da revisão automática da Sprint 2):
// anotações em ordem, comentário depois de responder, respostas de outro aparelho,
// filtro "Só favoritas" e exportação/exclusão esperando a sincronização.
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { abrir, esperar, irPara, UID } from './_infra.mjs';

const espera = ms => new Promise(r => setTimeout(r, ms));
const chamadas = (fake, p, m) => fake.db.chamadas.filter(c => c.p === p && (!m || c.m === m));
const cursorDe = q => (q.ordem ?? '') + ':' + q.id;
const ordenar = (a, b) => (a.ordem ?? 1e9) - (b.ordem ?? 1e9) || (a.id < b.id ? -1 : 1);

/* busca no servidor (0004) simplificada + detalhes_questao (0007), mesmas regras do SQL */
function rpcsServidor(st = {}) {
  st.fav = st.fav || new Set();
  return async ({ route, p, m, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };   // true = rota tratada aqui
    if (!db.semeado) {
      db.semeado = true;
      db.oficiais.forEach((q, i) => { q.ordem = i + 1; q.obs = 'Comentário da questão ' + q.id; });
    }
    const filtrar = f => db.oficiais.filter(q => {
      for (const k of ['area', 'banca', 'prova', 'materia']) if (f[k] && q[k] !== f[k]) return false;
      const r = db.respostas.get(q.id);
      if (f.status === 'respondidas' && !r) return false;
      if (f.status === 'nao_respondidas' && r) return false;
      if (f.favoritas && !st.fav.has(q.id)) return false;
      return true;
    }).sort(ordenar);
    if (p === '/rest/v1/rpc/buscar_questoes') {
      let l = filtrar(body.p_filtros || {});
      if (body.p_cursor) {
        const [o, id] = [body.p_cursor.slice(0, body.p_cursor.indexOf(':')), body.p_cursor.slice(body.p_cursor.indexOf(':') + 1)];
        const co = o === '' ? null : +o;
        l = l.filter(q => co === null ? (q.ordem == null && q.id > id) : (q.ordem == null || q.ordem > co || (q.ordem === co && q.id > id)));
      }
      return json(route, 200, l.slice(0, Math.min(body.p_limite || 20, 50)).map(q => {
        const r = db.respostas.get(q.id);
        return { ...q, gab: r ? q.gab : null, obs: r ? q.obs : null, marcada: r?.marcada ?? null, acertou: r?.acertou ?? null,
                 acertos: r?.acertos ?? null, erros: r?.erros ?? null, favorita: st.fav.has(q.id), proximo_cursor: cursorDe(q) };
      }));
    }
    if (p === '/rest/v1/rpc/contar_questoes') return json(route, 200, filtrar(body.p_filtros || {}).length);
    if (p === '/rest/v1/rpc/opcoes_filtros') {
      const g = new Map();
      for (const q of db.oficiais) {
        const k = [q.area, q.banca, q.prova, q.materia].join('|'), r = db.respostas.get(q.id);
        const o = g.get(k) || { src: 'oficial', area: q.area, banca: q.banca, prova: q.prova, materia: q.materia, ano: q.ano, tipo: q.tipo, total: 0, respondidas: 0, acertadas: 0 };
        o.total++; if (r) { o.respondidas++; if (r.acertou) o.acertadas++; }
        g.set(k, o);
      }
      return json(route, 200, [...g.values()]);
    }
    if (p === '/rest/v1/rpc/detalhes_questao') {
      if (st.semDetalhes) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.detalhes_questao' });
      const q = db.oficiais.find(x => x.id === body.p_id);
      return json(route, 200, q && db.respostas.get(q.id) ? [{ id: q.id, gab: q.gab, obs: q.obs }] : []);
    }
    if (p === '/rest/v1/favoritos') {
      if (m === 'GET') return json(route, 200, [...st.fav].map(questao_id => ({ questao_id })));
      if (m === 'POST') { st.fav.add(body.questao_id); return json(route, 201); }
      if (m === 'DELETE') return json(route, 204);
    }
    if (p === '/rest/v1/anotacoes' && m === 'GET') return json(route, 200, []);
    return undefined;
  };
}

/* ---------- 1. anotações: uma gravação por questão de cada vez ---------- */
test('anotação: envios não se sobrepõem e o texto mais novo é o que fica no servidor', async () => {
  const st = { notas: new Map(), emVoo: 0, maxEmVoo: 0, posts: [] };
  const anot = async ({ route, p, m, body, json: responder }) => {
    if (p !== '/rest/v1/anotacoes') return undefined;
    if (m === 'GET') { await responder(route, 200, []); return true; }
    if (m === 'POST') {
      st.emVoo++; st.maxEmVoo = Math.max(st.maxEmVoo, st.emVoo); st.posts.push(body.texto);
      if (st.posts.length === 1) await espera(1500);   // o primeiro envio demora
      st.notas.set(body.questao_id, body.texto); st.emVoo--;
      await responder(route, 201); return true;
    }
  };
  const { page, ctx, problemas } = await abrir({ extras: [anot] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-fgv-t-1');
  await page.waitForFunction(() => window.__estudos.v2.pronto);
  await page.click('#q-fgv-t-1 [data-act="v2-nota"]');
  await page.type('#qnt-fgv-t-1', 'primeiro', { delay: 10 });
  assert.ok(await esperar(() => st.posts.length === 1, 4000), 'primeiro envio começou');
  await page.type('#qnt-fgv-t-1', ' segundo', { delay: 10 });   // continua digitando com o envio em andamento
  assert.ok(await esperar(() => st.posts.length >= 2 && st.emVoo === 0, 6000), 'texto novo enviado depois');
  await espera(1200);
  assert.equal(st.maxEmVoo, 1, 'nunca dois envios da mesma anotação ao mesmo tempo');
  assert.equal(st.notas.get('fgv-t-1'), 'primeiro segundo', 'servidor fica com o texto mais novo');
  assert.equal(st.posts.at(-1), 'primeiro segundo');
  assert.match(await page.locator('#qns-fgv-t-1').innerText(), /Anotação salva/);
  const local = await page.evaluate(uid => JSON.parse(localStorage.getItem('estudosConcurso.v2.' + uid)).notas['fgv-t-1'], UID);
  assert.equal(local.t, 'primeiro segundo'); assert.equal(local.pend, false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

/* ---------- 2. comentário (obs) aparece depois da primeira resposta no servidor ---------- */
for (const semDetalhes of [false, true]) {
  test(`comentário aparece logo depois de responder (${semDetalhes ? 'banco sem a 0007: busca de novo' : 'rpc detalhes_questao'})`, async () => {
    const st = { semDetalhes };
    const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsServidor(st)] });
    await irPara(page, 'questoes');
    await page.waitForSelector('#q-fgv-t-1');
    assert.equal(await page.locator('#q-fgv-t-1 .qobs').count(), 0, 'sem comentário antes de responder');
    await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
    await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
    await page.waitForSelector('#q-fgv-t-1 .qobs');
    assert.equal(await page.locator('#q-fgv-t-1 .qobs').innerText(), 'Comentário da questão fgv-t-1');
    assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você acertou/);
    const det = chamadas(fake, '/rest/v1/rpc/detalhes_questao');
    assert.equal(det.length, 1);
    assert.deepEqual(det[0].body, { p_id: 'fgv-t-1' });
    // a cópia em cache também foi atualizada: redesenhar a tela mantém o comentário
    await page.evaluate(() => window.__estudos.render());
    await page.waitForSelector('#q-fgv-t-1 .qobs');
    if (semDetalhes) {
      const busca = chamadas(fake, '/rest/v1/rpc/buscar_questoes').find(c => c.body.p_filtros.status === 'respondidas');
      assert.ok(busca, 'sem a RPC nova, busca a questão de novo entre as respondidas');
      // na segunda resposta não tenta de novo a RPC que não existe
      await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
      await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
      await page.waitForSelector('#q-ceb-t-1 .qobs');
      assert.equal(chamadas(fake, '/rest/v1/rpc/detalhes_questao').length, 1);
    }
    assert.deepEqual(problemas, []);
    await ctx.close();
  });
}

/* ---------- 3. respostas de outro aparelho atualizam as páginas em cache ---------- */
test('resposta feita em outro aparelho: cartão em cache passa a mostrar gabarito e comentário', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsServidor()] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-ceb-t-1');
  assert.equal(await page.locator('#q-ceb-t-1 .qres').count(), 0);
  const buscas = chamadas(fake, '/rest/v1/rpc/buscar_questoes').length;
  // outro aparelho respondeu (errou) a questão
  fake.db.respostas.set('ceb-t-1', { questao_id: 'ceb-t-1', marcada: 'E', acertou: false, acertos: 0, erros: 1, respondida_em: new Date().toISOString() });
  await page.evaluate(() => window.__estudos.syncPull(false));
  await page.waitForSelector('#q-ceb-t-1 .qres');
  assert.match(await page.locator('#q-ceb-t-1 .qres').innerText(), /Você errou\. Gabarito: Certo/);
  await page.waitForSelector('#q-ceb-t-1 .qobs');
  assert.ok(chamadas(fake, '/rest/v1/rpc/buscar_questoes').length > buscas, 'página buscada de novo');
  // nada mudou: outra sincronização não descarta o cache
  const depois = chamadas(fake, '/rest/v1/rpc/buscar_questoes').length;
  await page.evaluate(() => window.__estudos.syncPull(false));
  await espera(500);
  assert.equal(chamadas(fake, '/rest/v1/rpc/buscar_questoes').length, depois);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

/* ---------- 4. filtro "Só favoritas" ---------- */
test('"Só favoritas" na busca do servidor: envia o filtro, volta à página 1 e "Limpar filtros" desliga', async () => {
  const st = { fav: new Set(['ceb-t-1']) };
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsServidor(st)] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-fgv-t-1');
  await page.waitForFunction(() => window.__estudos.v2.pronto);
  const tg = page.locator('#qfFav');
  assert.equal(await tg.count(), 1, 'toggle visível');
  assert.equal(await tg.isChecked(), false);
  await page.evaluate(() => { window.__estudos.ui.qpage = 3; });
  await tg.check();
  await page.waitForFunction(() => !document.querySelector('#q-fgv-t-1') && document.querySelector('#q-ceb-t-1'));
  const ult = chamadas(fake, '/rest/v1/rpc/buscar_questoes').at(-1);
  assert.equal(ult.body.p_filtros.favoritas, true);
  assert.equal(ult.body.p_cursor, null, 'paginação recomeça');
  assert.equal(await page.evaluate(() => window.__estudos.ui.qpage), 0);
  assert.equal(chamadas(fake, '/rest/v1/rpc/contar_questoes').at(-1).body.p_filtros.favoritas, true);
  assert.match(await page.locator('.qfilter-foot').innerText(), /1 questão encontrada/);
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qfFav', 'foco continua no toggle');
  await page.click('[data-act="q-clear"]');
  await page.waitForSelector('#q-fgv-t-1');
  assert.equal(await page.locator('#qfFav').isChecked(), false);
  assert.equal(chamadas(fake, '/rest/v1/rpc/buscar_questoes').at(-1).body.p_filtros.favoritas, undefined);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('"Só favoritas" no modo antigo (banco sem a 0004) usa os favoritos carregados', async () => {
  const st = { fav: new Set(['fgv-t-1']) };
  const favs = async ({ route, p, m, body, json: responder }) => {
    if (p !== '/rest/v1/favoritos' && p !== '/rest/v1/anotacoes') return undefined;
    if (m === 'GET') { await responder(route, 200, p === '/rest/v1/favoritos' ? [...st.fav].map(questao_id => ({ questao_id })) : []); return true; }
    if (m === 'POST') { st.fav.add(body.questao_id); await responder(route, 201); return true; }
  };
  const { page, ctx, problemas } = await abrir({ semMigracao: true, extras: [favs] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-ceb-t-1');
  await page.waitForFunction(() => window.__estudos.v2.pronto);
  await page.check('#qfFav');
  await page.waitForFunction(() => !document.querySelector('#q-ceb-t-1'));
  assert.equal(await page.locator('#q-fgv-t-1').count(), 1);
  await page.click('[data-act="q-clear"]');
  await page.waitForSelector('#q-ceb-t-1');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

/* ---------- 6. exportar/excluir esperam a sincronização ---------- */
function contaComEstado(st) {
  return async ({ route, p, m, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: 'estudante', versao_termos: '2026-12-18-rascunho' }]);
    if (p === '/rest/v1/estado_usuario' && m === 'POST') {
      st.log.push('estado:inicio:' + (body.dados.profile.nota || ''));
      if (st.falhaEstado) return json(route, 500, { message: 'falha simulada' });
      if (st.atraso) await espera(st.atraso);
      db.estado = body;
      st.log.push('estado:fim:' + (body.dados.profile.nota || ''));
      return json(route, 201);
    }
    if (p === '/rest/v1/rpc/exportar_meus_dados') {
      st.log.push('exportar');
      return json(route, 200, { formato: 'estudos-concurso/exportacao-lgpd', conta: { id: UID }, estado: db.estado && db.estado.dados });
    }
    if (p === '/rest/v1/rpc/excluir_minha_conta') { st.log.push('excluir'); return json(route, 200, { excluida: true }); }
    return undefined;
  };
}
const mudarPerfil = (page, nota) => page.evaluate(n => { window.__estudos.state.profile.nota = n; window.__estudos.save(); }, nota);

test('Baixar meus dados: envia a alteração ainda na espera de 1,2 s antes de exportar', async () => {
  const st = { log: [] };
  const { page, ctx, problemas } = await abrir({ extras: [contaComEstado(st)] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  await page.click('.acct [data-act="conta-abrir"]');
  await page.locator('[data-conta="painel"]').waitFor();
  st.log.length = 0;
  await mudarPerfil(page, 'agendada');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('[data-act="conta-baixar"]')]);
  const j = JSON.parse(await readFile(await dl.path(), 'utf8'));
  assert.equal(j.estado.profile.nota, 'agendada', 'exportação já traz a alteração');
  assert.deepEqual(st.log, ['estado:inicio:agendada', 'estado:fim:agendada', 'exportar']);
  await espera(1500);
  assert.equal(st.log.filter(x => x.startsWith('estado:inicio')).length, 1, 'não reenvia depois');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Baixar meus dados: espera a sincronização em andamento e a alteração feita durante ela', async () => {
  const st = { log: [] };
  const { page, ctx, problemas } = await abrir({ extras: [contaComEstado(st)] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  await page.click('.acct [data-act="conta-abrir"]');
  await page.locator('[data-conta="painel"]').waitFor();
  st.log.length = 0; st.atraso = 1200;
  await mudarPerfil(page, 'um');
  await esperar(() => st.log.length === 1, 4000);   // sincronização "um" em andamento
  await mudarPerfil(page, 'dois');                   // muda durante o envio
  const [dl] = await Promise.all([page.waitForEvent('download', { timeout: 15000 }), page.click('[data-act="conta-baixar"]')]);
  const j = JSON.parse(await readFile(await dl.path(), 'utf8'));
  assert.equal(j.estado.profile.nota, 'dois');
  assert.deepEqual(st.log, ['estado:inicio:um', 'estado:fim:um', 'estado:inicio:dois', 'estado:fim:dois', 'exportar']);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Baixar meus dados: sincronização falhou → mensagem e não exporta dados velhos', async () => {
  const st = { log: [] };
  const { page, ctx, problemas } = await abrir({ extras: [contaComEstado(st)] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  await page.click('.acct [data-act="conta-abrir"]');
  await page.locator('[data-conta="painel"]').waitFor();
  st.log.length = 0; st.falhaEstado = true;
  await mudarPerfil(page, 'perdida');
  await page.click('[data-act="conta-baixar"]');
  await page.waitForFunction(() => /Não foi possível enviar suas últimas alterações/.test(document.getElementById('contaMsg').textContent));
  assert.ok(!st.log.includes('exportar'));
  assert.ok(await page.locator('[data-act="conta-baixar"]').isEnabled(), 'pode tentar de novo');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Excluir minha conta: alteração agendada é enviada antes, e nada é gravado depois', async () => {
  const st = { log: [] };
  const { page, ctx, problemas } = await abrir({ extras: [contaComEstado(st)] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  await page.click('.acct [data-act="conta-abrir"]');
  await page.click('[data-act="conta-excluir"]');
  await page.fill('#contaConf', 'EXCLUIR');
  st.log.length = 0;
  await mudarPerfil(page, 'antes');
  await page.click('[data-act="conta-excluir-ok"]');
  await page.waitForSelector('#auth');
  await espera(1500);
  assert.deepEqual(st.log, ['estado:inicio:antes', 'estado:fim:antes', 'excluir']);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('syncAguardar: o prazo vale mesmo com a requisição de envio travada', async () => {
  const st = { log: [] };
  const { page, ctx } = await abrir({ extras: [contaComEstado(st)] });
  await page.waitForFunction(() => document.getElementById('syncState')?.dataset.st === 'ok');
  st.log.length = 0; st.atraso = 60000;              // envio que não volta a tempo
  await mudarPerfil(page, 'travado');
  const r = await page.evaluate(async () => {
    const t0 = Date.now();
    try { await window.__estudos.syncAguardar(800); return { ok: true, ms: Date.now() - t0 }; }
    catch (e) { return { ok: false, amigavel: !!e.amigavel, msg: e.message, ms: Date.now() - t0 }; }
  });
  assert.equal(r.ok, false);
  assert.ok(r.amigavel);
  assert.match(r.msg, /demorando/);
  assert.ok(r.ms < 3000, 'terminou perto do prazo: ' + r.ms + ' ms');
  await ctx.close();
});
