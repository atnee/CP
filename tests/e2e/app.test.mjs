// Testes E2E de regressão do app (index.html) com o Supabase simulado.
// Rodar: node --test tests/e2e/   (precisa do pacote "playwright" e do Chromium)
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile, writeFile, mkdtemp } from 'node:fs/promises';
import { join, extname, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const { chromium } = require('playwright');

const ROOT = resolve(import.meta.dirname, '../..');
const SB = 'https://wdrmgxennmrtgjbldznz.supabase.co';
const UID = '11111111-1111-1111-1111-111111111111';
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.json': 'application/json', '.css': 'text/css' };

let server, base, browser;
before(async () => {
  server = createServer(async (req, res) => {
    try {
      const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
      const file = join(ROOT, path === '/' ? 'index.html' : path);
      if (!file.startsWith(ROOT)) throw new Error('fora da raiz');
      const body = await readFile(file);
      res.writeHead(200, { 'Content-Type': TYPES[extname(file)] || 'application/octet-stream' }); res.end(body);
    } catch { res.writeHead(404); res.end(); }
  });
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${server.address().port}/`;
  browser = await chromium.launch();
});
after(async () => { await browser?.close(); server?.close(); });

/* Supabase simulado. opts.semMigracao = banco sem a migração 0002 (RPCs ausentes). */
function fakeSupabase(opts = {}) {
  const db = {
    oficiais: [
      { id: 'fgv-t-1', src: 'oficial', area: 'Direito', banca: 'FGV', orgao: 'OAB', ano: 2025, cargo: 'Advogado', prova: 'OAB Teste', num: '1', materia: 'Ética', tipo: 'ME', ctx: '', enun: 'Qual alternativa está correta?', alts: { A: 'Errada', B: 'Correta', C: 'Outra', D: 'Mais uma', E: 'Última' }, gab: 'B', img: [], fonte: '' },
      { id: 'ceb-t-1', src: 'oficial', area: 'Engenharia Elétrica', banca: 'Cebraspe', orgao: 'CNJ', ano: 2024, cargo: 'Analista', prova: 'CNJ Teste', num: '2', materia: 'Circuitos', tipo: 'CE', ctx: '', enun: 'A lei de Ohm relaciona tensão, corrente e resistência.', alts: null, gab: 'C', img: [], fonte: '' }
    ],
    minhas: [], respostas: new Map(), estado: null, chamadas: []
  };
  const json = (route, status, body) => route.fulfill({ status, contentType: 'application/json', body: body === undefined ? '' : JSON.stringify(body) });
  async function handler(route) {
    const req = route.request(); const url = new URL(req.url()); const p = url.pathname; const m = req.method();
    const body = req.postData() ? JSON.parse(req.postData()) : undefined;
    db.chamadas.push({ m, p, q: url.search, body });
    if (p === '/auth/v1/token') return json(route, 200, { access_token: 'tok', refresh_token: 'ref', expires_in: 3600, user: { id: UID, email: 'teste@exemplo.com' } });
    if (p === '/auth/v1/logout') return json(route, 204);
    if (p === '/rest/v1/questoes' && m === 'GET') return json(route, 200, url.search.includes('dono=is.null') ? db.oficiais : db.minhas);
    if (p === '/rest/v1/questoes' && m === 'POST') { for (const r of [].concat(body)) { db.minhas = db.minhas.filter(x => x.id !== r.id).concat(r); } return json(route, 201); }
    if (p === '/rest/v1/imagens') return json(route, 200, []);
    if (p === '/rest/v1/respostas' && m === 'GET') return json(route, 200, [...db.respostas.values()]);
    if (p === '/rest/v1/respostas' && m === 'POST') {
      if (!opts.semMigracao) return json(route, 403, { code: '42501', message: 'permission denied for table respostas' });
      for (const r of [].concat(body)) db.respostas.set(r.questao_id, r); return json(route, 201);
    }
    if (p === '/rest/v1/estado_usuario' && m === 'GET') return json(route, 200, db.estado ? [db.estado] : []);
    if (p === '/rest/v1/estado_usuario' && m === 'POST') { if (opts.atrasoEstado) await new Promise(r => setTimeout(r, opts.atrasoEstado)); db.estado = body; return json(route, 201); }
    if (p.startsWith('/rest/v1/rpc/') && opts.semMigracao) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function' });
    if (p === '/rest/v1/rpc/responder') {
      if (opts.atrasoResponder) await new Promise(r => setTimeout(r, opts.atrasoResponder));
      const q = db.oficiais.concat(db.minhas).find(x => x.id === body.p_questao_id);
      const ok = body.p_resposta === q.gab; const prev = db.respostas.get(q.id) || { acertos: 0, erros: 0 };
      const row = { questao_id: q.id, marcada: body.p_resposta, acertou: ok, acertos: prev.acertos + (ok ? 1 : 0), erros: prev.erros + (ok ? 0 : 1), respondida_em: new Date().toISOString() };
      db.respostas.set(q.id, row);
      return json(route, 200, { correta: ok, gabarito: q.gab, acertos: row.acertos, erros: row.erros, respondida_em: row.respondida_em });
    }
    if (p === '/rest/v1/rpc/sincronizar_respostas') {   // mesma regra do banco: fica o registro com mais tentativas
      let n = 0;
      for (const r of body.p_itens) { const o = db.respostas.get(r.questao_id); if (!o || r.acertos + r.erros > o.acertos + o.erros) { db.respostas.set(r.questao_id, r); n++; } }
      return json(route, 200, n);
    }
    if (m === 'DELETE') return json(route, 204);
    return json(route, 404, { message: 'rota não simulada: ' + m + ' ' + p });
  }
  return { db, handler };
}

async function abrir(opts) {
  const fake = fakeSupabase(opts);
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await ctx.newPage();
  const problemas = [], externos = [];
  page.on('console', m => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) problemas.push(m.text()); });
  page.on('pageerror', e => problemas.push(String(e)));
  await page.route(SB + '/**', fake.handler);
  await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
  page.on('request', r => { const u = r.url(); if (!u.startsWith(base) && !u.startsWith(SB) && !/fonts\./.test(u) && !u.startsWith('data:') && !u.startsWith('blob:')) externos.push(u); });
  await page.goto(base);
  await page.fill('#authEmail', 'teste@exemplo.com');
  await page.fill('#authPass', 'senha-de-teste');
  await page.click('#authForm button[type=submit]');
  await page.waitForSelector('#auth', { state: 'detached' });
  return { page, ctx, fake, problemas, externos };
}
const esperar = async (cond, ms = 8000) => { const t = Date.now(); while (!cond()) { if (Date.now() - t > ms) return false; await new Promise(r => setTimeout(r, 100)); } return true; };
const irPara = async (page, tab) => { await page.click(`[data-act="tab"][data-tab="${tab}"]`); };

test('login, banco de questões e filtros', async () => {
  const { page, ctx, problemas, externos } = await abrir();
  await irPara(page, 'questoes');
  await page.waitForSelector('.qcard');
  assert.equal(await page.locator('.qcard').count(), 2);
  await page.selectOption('select[data-qf="banca"]', 'Cebraspe');
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 1);
  assert.match(await page.locator('.qcard').first().innerText(), /lei de Ohm/);
  assert.deepEqual(problemas, []); assert.deepEqual(externos, [], 'nenhum script/CDN de terceiros');
  await ctx.close();
});

test('responder usa a correção do servidor (responder)', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você acertou/);
  await page.waitForFunction(() => window.__estudos.state.qb.ans['fgv-t-1']?.c === 1);
  const rpc = fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/responder');
  assert.equal(rpc.length, 1); assert.deepEqual(rpc[0].body, { p_questao_id: 'fgv-t-1', p_resposta: 'B' });
  await page.waitForTimeout(1800);   // deixa a sincronização rodar
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/respostas' && c.m === 'POST').length, 0, 'não grava respostas direto');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('resposta lenta do servidor não conta em dobro', async () => {
  const { page, ctx, fake, problemas } = await abrir({ atrasoResponder: 3000 });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  assert.ok(await esperar(() => fake.db.respostas.has('fgv-t-1'), 8000));
  await page.waitForTimeout(2500);
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/sincronizar_respostas').length, 0, 'resposta em andamento não vai pela sincronização');
  assert.equal(fake.db.respostas.get('fgv-t-1').acertos, 1);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['fgv-t-1'].c), 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

for (const [nome, opts] of [['servidor lento', { atrasoResponder: 2500 }], ['correção termina no meio da sincronização', { atrasoResponder: 2000, atrasoEstado: 2000 }]])
test(`refazer e responder de novo (${nome}): nada se perde`, async () => {
  const { page, ctx, fake, problemas } = await abrir(opts);
  await irPara(page, 'questoes');
  for (let i = 0; i < 2; i++) {
    await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="B"]');
    await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
    if (i === 0) await page.click('[data-act="q-redo"][data-id="fgv-t-1"]');
  }
  assert.ok(await esperar(() => (fake.db.respostas.get('fgv-t-1')?.acertos || 0) === 2, 10000), 'servidor fica com 2 acertos');
  assert.equal(fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/responder').length, 1, 'segunda resposta vai pela sincronização');
  await page.waitForTimeout(3000);
  assert.equal(await page.evaluate(() => window.__estudos.state.qb.ans['fgv-t-1'].c), 2, 'resposta antiga do servidor não sobrescreve a nova');
  assert.equal(fake.db.respostas.get('fgv-t-1').acertos, 2);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('compatível com banco ainda sem a migração 0002', async () => {
  const { page, ctx, fake, problemas } = await abrir({ semMigracao: true });
  await irPara(page, 'questoes');
  await page.click('[data-act="q-pick"][data-id="ceb-t-1"][data-l="E"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  assert.match(await page.locator('#q-ceb-t-1 .qres').innerText(), /Você errou/);
  assert.ok(await esperar(() => fake.db.respostas.has('ceb-t-1')), 'sincronizou pela tabela antiga');
  assert.equal(fake.db.respostas.get('ceb-t-1').acertou, false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('importar questão própria (ID u-…) e sincronizar', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await irPara(page, 'questoes');
  await page.click('[data-act="q-imp-toggle"]');
  await page.fill('#qImpText', 'Banca: FGV | Matéria: Teste\nQuanto é 2 + 2?\nA) 3\nB) 4\nC) 5\nGabarito: B');
  await page.click('#qImpSave:not([disabled])');
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 3);
  assert.ok(await esperar(() => fake.db.minhas.length === 1), 'questão própria sincronizada'); assert.match(fake.db.minhas[0].id, /^u-/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('importar edital em PDF (pdf.js do próprio site, com CSP)', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'edital-'));
  const gerador = await browser.newPage();
  await gerador.setContent(`<pre style="font:14px sans-serif">LÍNGUA PORTUGUESA
1 Compreensão e interpretação de textos.
2 Ortografia oficial.
CIRCUITOS ELÉTRICOS
1 Leis de Kirchhoff.
2 Teoremas de Thévenin e Norton.</pre>`);
  const pdf = join(dir, 'edital.pdf'); await writeFile(pdf, await gerador.pdf()); await gerador.close();
  const { page, ctx, problemas, externos } = await abrir();
  await irPara(page, 'editais');
  await page.click('[data-act="imp-toggle"]');
  await page.setInputFiles('#edFile', pdf);
  await page.waitForSelector('#impSave:not([disabled])', { timeout: 15000 });
  const prev = await page.locator('#impPreview').innerText();
  assert.match(prev, /2 disciplinas e 4 assuntos/); assert.match(prev, /CIRCUITOS ELÉTRICOS/);
  assert.deepEqual(problemas, []); assert.deepEqual(externos, []);
  await ctx.close();
});
