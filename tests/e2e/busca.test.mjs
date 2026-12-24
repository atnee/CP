// Testes E2E da busca no servidor (migração 0004): paginação por cursor, filtros enviados
// ao servidor, gabarito só depois de responder, figuras só da página e volta ao modo
// antigo quando a RPC não existe. Rodar: node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara } from './_infra.mjs';

const semAcento = s => String(s || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const cursorDe = q => (q.ordem ?? '') + ':' + q.id;
const ordenar = (a, b) => (a.ordem == null) - (b.ordem == null) || (a.ordem ?? 0) - (b.ordem ?? 0) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

/* Supabase simulado com as RPCs da 0004 (mesmas regras do SQL, em JS) */
function rpcsBusca({ extrasOficiais = 21, favoritos = new Set() } = {}) {
  return async ({ route, url, p, m, body, db, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };   // true = rota tratada aqui
    if (!db.semeado) {
      db.semeado = true;
      db.oficiais.forEach((q, i) => { q.ordem = i + 1; });
      for (let i = 1; i <= extrasOficiais; i++) db.oficiais.push({
        id: 'pg-' + String(i).padStart(2, '0'), src: 'oficial', area: 'Direito', banca: 'FGV', orgao: 'TJ', ano: 2023, cargo: 'Analista',
        prova: 'TJ Paginação', num: String(i), materia: i % 2 ? 'Penal' : 'Civil', tipo: 'CE', ctx: '',
        enun: i === 7 ? 'A prescrição da ação penal é matéria de ordem pública.' : 'Item de paginação número ' + i,
        alts: null, gab: i % 3 ? 'C' : 'E', img: i === 15 ? ['fig-15'] : [], fonte: '', ordem: i === 21 ? null : 100 + i
      });
      db.imagens = { 'fig-15': 'data:image/png;base64,iVBORw0KGgo=', 'fig-nunca': 'data:image/png;base64,AAAA' };
    }
    const visiveis = () => db.oficiais.concat(db.minhas.map(q => ({ ...q, src: 'minha' })));
    const filtrar = f => visiveis().filter(q => {
      for (const k of ['area', 'banca', 'prova', 'materia']) if (f[k] && q[k] !== f[k]) return false;
      if (f.texto && !semAcento([q.ctx, q.enun, ...Object.values(q.alts || {})].join(' ')).includes(semAcento(f.texto))) return false;
      const r = db.respostas.get(q.id);
      if (f.status === 'respondidas' && !r) return false;
      if (f.status === 'nao_respondidas' && r) return false;
      if (f.status === 'acertadas' && !(r && r.acertou)) return false;
      if (f.status === 'erradas' && !(r && !r.acertou)) return false;
      if (f.favoritas && !favoritos.has(q.id)) return false;
      return true;
    }).sort(ordenar);
    if (p === '/rest/v1/rpc/buscar_questoes') {
      if (db.atrasoBusca) await new Promise(r => setTimeout(r, db.atrasoBusca));
      let l = filtrar(body.p_filtros || {});
      if (body.p_cursor) { const i = l.findIndex(q => cursorDe(q) === body.p_cursor); l = l.slice(i + 1); }
      const lim = Math.min(Math.max(body.p_limite || 20, 1), 50);
      return json(route, 200, l.slice(0, lim).map(q => {
        const r = db.respostas.get(q.id), libera = !!r || q.src === 'minha';
        return { ...q, gab: libera ? q.gab : null, obs: libera ? (q.obs || '') : null, marcada: r?.marcada ?? null, acertou: r?.acertou ?? null,
                 acertos: r?.acertos ?? null, erros: r?.erros ?? null, favorita: favoritos.has(q.id), proximo_cursor: cursorDe(q) };
      }));
    }
    if (p === '/rest/v1/rpc/contar_questoes') return json(route, 200, filtrar(body.p_filtros || {}).length);
    if (p === '/rest/v1/rpc/opcoes_filtros') {
      const g = new Map();
      for (const q of visiveis()) {
        const k = [q.src, q.area, q.banca, q.prova, q.materia, q.ano, q.tipo].join('|'), r = db.respostas.get(q.id);
        const o = g.get(k) || { src: q.src, area: q.area, banca: q.banca, prova: q.prova, materia: q.materia, ano: q.ano, tipo: q.tipo, total: 0, respondidas: 0, acertadas: 0 };
        o.total++; if (r) { o.respondidas++; if (r.acertou) o.acertadas++; }
        g.set(k, o);
      }
      const ini = +(url.searchParams.get('offset') || 0);   // como o Supabase: no máximo 1.000 linhas por pedido
      return json(route, 200, [...g.values(), ...(db.facetasExtras || [])].slice(ini, ini + Math.min(+(url.searchParams.get('limit') || 1000), 1000)));
    }
    if (p === '/rest/v1/imagens' && m === 'GET') {
      const mm = /^in\.\((.*)\)$/.exec(url.searchParams.get('id') || '');
      if (!mm) return json(route, 200, Object.entries(db.imagens).map(([id, dados]) => ({ id, dados })));   // select do banco inteiro (modo antigo)
      const ids = mm[1].split(',').map(s => decodeURIComponent(s.replace(/^"|"$/g, '')));
      return json(route, 200, ids.filter(id => db.imagens[id]).map(id => ({ id, dados: db.imagens[id] })));
    }
    return undefined;
  };
}
const ultimaBusca = fake => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/buscar_questoes').at(-1);
const cartoes = page => page.$$eval('.qcard[id^="q-"]', els => els.map(e => e.id.slice(2)));

test('busca no servidor: paginação por cursor, total e sem baixar o banco inteiro', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca()] });
  await irPara(page, 'questoes');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 10);
  assert.match(await page.locator('.qfilter-foot').innerText(), /23 questões encontradas/);
  assert.match(await page.locator('.qpg').innerText(), /1\s+de 3/);
  const vistos = [];
  vistos.push(...await cartoes(page));
  assert.deepEqual(vistos.slice(0, 3), ['fgv-t-1', 'ceb-t-1', 'pg-01']);
  await page.click('[data-act="q-page"][data-p="1"]');
  await page.waitForFunction(() => document.querySelector('.qpg')?.textContent.startsWith('2') && !document.querySelector('#qbsRes[aria-busy="true"]'));
  assert.equal(ultimaBusca(fake).body.p_cursor, '108:pg-08', 'pede a próxima página com o cursor da última questão');
  vistos.push(...await cartoes(page));
  await page.click('[data-act="q-page"][data-p="2"]');
  await page.waitForFunction(() => document.querySelector('.qpg')?.textContent.startsWith('3') && !document.querySelector('#qbsRes[aria-busy="true"]'));
  const ult = await cartoes(page);
  assert.equal(ult.length, 3);
  assert.equal(ult.at(-1), 'pg-21', 'questão sem ordem vem por último');
  vistos.push(...ult);
  assert.equal(new Set(vistos).size, 23, 'sem repetição nem buraco');
  assert.ok(await page.locator('[data-act="q-page"][data-p="3"]').isDisabled());
  // voltar usa a página já baixada
  const n = fake.db.chamadas.length;
  await page.click('[data-act="q-page"][data-p="1"]');
  await page.waitForFunction(() => document.querySelector('.qpg')?.textContent.startsWith('2'));
  assert.equal(fake.db.chamadas.slice(n).filter(c => c.p === '/rest/v1/rpc/buscar_questoes').length, 0);
  // nada de select direto nas questões oficiais nem nas figuras de todo o banco
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/questoes' && c.q.includes('dono=is.null')).length, 0);
  const imgs = fake.db.chamadas.filter(c => c.p === '/rest/v1/imagens' && c.q.includes('dados'));   // Storage (Sprint 6): antes pergunta id,caminho
  assert.equal(imgs.length, 1, 'figuras pedidas uma vez, só para a página que tem figura');
  assert.match(decodeURIComponent(imgs[0].q), /id=in\.\("fig-15"\)/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('busca no servidor: filtros com mais de 1.000 linhas chegam inteiros', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca()] });
  fake.db.facetasExtras = Array.from({ length: 2300 }, (_, i) => ({ src: 'oficial', area: 'Direito', banca: 'Banca extra', prova: 'Prova ' + i, materia: 'Matéria extra', ano: 2024, tipo: 'CE', total: 1, respondidas: 0, acertadas: 0 }));
  await page.reload(); await irPara(page, 'questoes');
  await page.waitForFunction(() => document.querySelectorAll('#qfProva option').length > 2300);
  assert.match(await page.locator('#qfBanca').innerText(), /Banca extra \(2\.?300\)/);
  assert.match(await page.locator('#qfProva').innerText(), /Prova 2299/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('busca no servidor: filtros vão para o servidor (banca, texto sem acento, situação)', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca()] });
  await irPara(page, 'questoes');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 10);
  // opções dos filtros vêm de opcoes_filtros (com contagem)
  assert.match(await page.locator('#qfBanca').innerText(), /Cebraspe \(1\)/);
  assert.match(await page.locator('#qfBanca').innerText(), /FGV \(22\)/);
  await page.selectOption('select[data-qf="banca"]', 'Cebraspe');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 1);
  assert.deepEqual(ultimaBusca(fake).body.p_filtros, { banca: 'Cebraspe' });
  assert.equal(ultimaBusca(fake).body.p_cursor, null);
  assert.match(await page.locator('.qcard').first().innerText(), /lei de Ohm/);
  assert.match(await page.locator('.qfilter-foot').innerText(), /1 questão encontrada/);
  await page.click('[data-act="q-clear"]');
  await page.fill('#qfQ', 'prescricao');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 1);
  assert.deepEqual(ultimaBusca(fake).body.p_filtros, { texto: 'prescricao' });
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qfQ', 'a busca não perde o foco quando a página chega');
  assert.match(await page.locator('.qcard').first().innerText(), /prescrição/);
  await page.fill('#qfQ', '');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 10);
  await page.selectOption('select[data-qf="st"]', 'nao');
  await page.waitForFunction(() => document.querySelector('.qfilter-foot')?.textContent.includes('23'));
  assert.deepEqual(ultimaBusca(fake).body.p_filtros, { status: 'nao_respondidas' });
  await page.click('[data-act="q-area"][data-v="Engenharia Elétrica"]');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 1);
  assert.deepEqual(ultimaBusca(fake).body.p_filtros, { area: 'Engenharia Elétrica', status: 'nao_respondidas' });
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('busca no servidor: gabarito não chega antes de responder; servidor corrige', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca()] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-fgv-t-1');
  // nenhuma questão chegou com gabarito e nenhuma alternativa aparece como correta
  const linhas = fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/buscar_questoes');
  assert.ok(linhas.length >= 1);
  assert.equal(await page.locator('.qopt.ok').count(), 0);
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="A"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você errou\. Gabarito: B · sua resposta: A/);
  assert.equal(await page.locator('#q-fgv-t-1 .qopt.ok').getAttribute('data-l'), 'B');
  const rpc = fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/responder');
  assert.deepEqual(rpc.map(c => { const { p_tempo_ms, ...b } = c.body; return b; }), [{ p_questao_id: 'fgv-t-1', p_resposta: 'A' }]);
  assert.ok(rpc.every(c => c.body.p_tempo_ms === undefined || Number.isInteger(c.body.p_tempo_ms)));
  assert.deepEqual(await page.evaluate(() => { const a = window.__estudos.state.qb.ans['fgv-t-1']; return [a.a, a.ok, a.c, a.e]; }), ['A', false, 0, 1]);
  await page.waitForTimeout(2000);   // sincronização não reenvia o que o servidor já gravou
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/sincronizar_respostas').length, 0);
  // refazer: agora o gabarito é conhecido e a correção segue o caminho normal
  await page.click('[data-act="q-redo"][data-id="fgv-t-1"]');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres.ok');
  assert.ok(await esperar(() => fake.db.respostas.get('fgv-t-1')?.acertos === 1));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('busca no servidor: sem conexão a questão fica sem correção (nada inventado)', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca(), async ({ route, p }) => { if (p !== '/rest/v1/rpc/responder') return undefined; await route.abort(); return true; }] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-ceb-t-1');
  await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  await page.waitForSelector('.toast, [role="alert"], #toast', { timeout: 5000 }).catch(() => {});
  await page.waitForTimeout(500);
  assert.equal(await page.locator('#q-ceb-t-1 .qres').count(), 0);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['ceb-t-1']), undefined);
  assert.ok(await page.locator('[data-act="q-answer"][data-id="ceb-t-1"]').isEnabled(), 'pode tentar de novo');
  assert.equal(fake.db.respostas.size, 0);
  assert.deepEqual(problemas.filter(x => !/ERR_FAILED|Failed to fetch/.test(x)), []);
  await ctx.close();
});

test('busca no servidor: respostas de questões fora da página não são apagadas nem sobrescritas', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca(), ({ db, p }) => {
    if (p === '/auth/v1/token' && !db.respostas.size) {   // respostas de outro dispositivo, em questões da página 3
      db.respostas.set('pg-20', { questao_id: 'pg-20', marcada: 'C', acertou: false, acertos: 1, erros: 4, respondida_em: '2026-12-01T10:00:00Z' });
      db.respostas.set('pg-21', { questao_id: 'pg-21', marcada: 'C', acertou: true, acertos: 2, erros: 0, respondida_em: '2026-12-01T10:00:00Z' });
    }
    return undefined;
  }] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-fgv-t-1');
  await page.waitForFunction(() => window.__estudos.state.qb.ans['pg-20']?.e === 4);
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres.ok');
  // uma alteração qualquer que dispara a sincronização completa
  await page.evaluate(() => { window.__estudos.state.profile.name = 'Outro nome'; window.__estudos.save(); });
  await page.waitForTimeout(2500);
  const apagou = fake.db.chamadas.filter(c => c.m === 'DELETE' && c.p === '/rest/v1/respostas');
  assert.deepEqual(apagou, [], 'nenhuma resposta apagada');
  const sinc = fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/sincronizar_respostas').flatMap(c => c.body.p_itens.map(i => i.questao_id));
  assert.ok(!sinc.includes('pg-20') && !sinc.includes('pg-21'), 'respostas que já estão no servidor não são reenviadas');
  assert.equal(fake.db.respostas.get('pg-20').erros, 4);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['pg-21'].c), 2);
  // e a página 3 mostra essas questões como respondidas (o servidor manda o gabarito)
  await page.click('[data-act="q-page"][data-p="1"]');
  await page.waitForFunction(() => document.querySelector('.qpg')?.textContent.startsWith('2') && !document.querySelector('#qbsRes[aria-busy="true"]'));
  await page.click('[data-act="q-page"][data-p="2"]');
  await page.waitForSelector('#q-pg-21 .qres.ok');
  assert.match(await page.locator('#q-pg-20 .qres').innerText(), /Você errou/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('busca no servidor: questão própria importada aparece na lista depois de sincronizar', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [rpcsBusca()] });
  await irPara(page, 'questoes');
  await page.waitForSelector('#q-fgv-t-1');
  await page.click('[data-act="q-imp-toggle"]');
  await page.fill('#qImpText', 'Área: Minha Área | Banca: Própria\nMatéria: Testes\nA busca no servidor pagina por cursor.\nGabarito: Certo');
  await page.click('#qImpSave');
  await page.click('[data-act="q-area"][data-v="Minha Área"]');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-u-"]').length === 1, null, { timeout: 8000 });
  assert.ok(fake.db.minhas.some(q => q.area === 'Minha Área'), 'questão gravada no servidor');
  assert.match(await page.locator('.qcard[id^="q-u-"]').innerText(), /pagina por cursor/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('banco sem a migração 0004 (RPC ausente): volta a baixar o banco como antes', async () => {
  const { page, ctx, fake, problemas } = await abrir({ semMigracao: true });
  await irPara(page, 'questoes');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 2);
  assert.ok(fake.db.chamadas.some(c => c.p === '/rest/v1/rpc/opcoes_filtros'), 'tentou a RPC nova');
  assert.ok(fake.db.chamadas.some(c => c.p === '/rest/v1/questoes' && c.q.includes('dono=is.null')), 'usou o select antigo');
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/buscar_questoes').length, 0);
  await page.selectOption('select[data-qf="banca"]', 'Cebraspe');
  await page.waitForFunction(() => document.querySelectorAll('.qcard[id^="q-"]').length === 1);
  await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="C"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  assert.match(await page.locator('#q-ceb-t-1 .qres').innerText(), /Você acertou/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
