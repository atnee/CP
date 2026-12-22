// Infra comum dos testes E2E: servidor estático, navegador e Supabase simulado.
// Cada área pode registrar rotas extras com `extras` (lista de funções (ctx) => resposta | undefined).
import { before, after } from 'node:test';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { join, extname, resolve } from 'node:path';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
export const { chromium } = require('playwright');

export const ROOT = resolve(import.meta.dirname, '../..');
export const SB = 'https://wdrmgxennmrtgjbldznz.supabase.co';
export const UID = '11111111-1111-1111-1111-111111111111';
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.json': 'application/json', '.css': 'text/css', '.png': 'image/png' };

export const env = { base: '', browser: null };
let server;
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
  env.base = `http://127.0.0.1:${server.address().port}/`;
  env.browser = await chromium.launch();
});
after(async () => { await env.browser?.close(); server?.close(); });

/* Supabase simulado. opts.semMigracao = banco sem as migrações novas (RPCs ausentes).
   opts.extras = [fn({ route, req, url, p, m, body, db, json, opts })] tratadores extras, chamados antes dos padrões. */
export function fakeSupabase(opts = {}) {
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
    let body; try { body = req.postData() ? JSON.parse(req.postData()) : undefined; } catch { body = undefined; }   // corpo binário (Storage)
    db.chamadas.push({ m, p, q: url.search, body });
    for (const fn of opts.extras || []) { const r = await fn({ route, req, url, p, m, body, db, json, opts }); if (r !== undefined) return r; }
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
    if (p === '/rest/v1/rpc/sincronizar_respostas_v2' && opts.v2) {   // planos: grava o que cabe e devolve as pendentes
      const pend = [], bloq = opts.v2.bloquear || new Set(); let n = 0;
      db.chamadasV2 = (db.chamadasV2 || 0) + 1;
      for (const r of body.p_itens) {
        if (bloq.has(r.questao_id) && !db.respostas.has(r.questao_id)) { pend.push(r.questao_id); continue; }
        const o = db.respostas.get(r.questao_id); if (!o || r.acertos + r.erros > o.acertos + o.erros) { db.respostas.set(r.questao_id, r); n++; }
      }
      return json(route, 200, { gravadas: n, pendentes: pend });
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

export async function abrir(opts = {}) {
  const fake = fakeSupabase(opts);
  const ctx = await env.browser.newContext({ viewport: { width: 1280, height: 900 }, ...(opts.contexto || {}) });
  const page = await ctx.newPage();
  const problemas = [], externos = [];
  page.on('console', m => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) problemas.push(m.text()); });
  page.on('pageerror', e => problemas.push(String(e)));
  await page.route(SB + '/**', fake.handler);
  await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
  page.on('request', r => { const u = r.url(); if (!u.startsWith(env.base) && !u.startsWith(SB) && !/fonts\./.test(u) && !u.startsWith('data:') && !u.startsWith('blob:')) externos.push(u); });
  await page.goto(env.base);
  await page.fill('#authEmail', 'teste@exemplo.com');
  await page.fill('#authPass', 'senha-de-teste');
  await page.click('#authForm button[type=submit]');
  await page.waitForSelector('#auth', { state: 'detached' });
  return { page, ctx, fake, problemas, externos };
}
export const esperar = async (cond, ms = 8000) => { const t = Date.now(); while (!cond()) { if (Date.now() - t > ms) return false; await new Promise(r => setTimeout(r, 100)); } return true; };
export const irPara = async (page, tab) => {   // em telas estreitas o menu lateral abre pelo botão "Mais"
  const item = page.locator(`#side [data-act="tab"][data-tab="${tab}"]`);
  if (await page.locator('#navInf').isVisible() && !await page.locator('.app.menu-aberto').count()) { await page.click('#navInf [data-act="menu-abrir"]'); await item.waitFor({ state: 'visible' }); }
  await item.click();
};
/* a conta fica em Configurações */
export const painelConta = async page => { await irPara(page, 'config'); await page.click('#view [data-act="conta-abrir"]'); };
