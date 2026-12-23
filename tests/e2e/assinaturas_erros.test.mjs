// Testes E2E do Sprint 8 no painel e no site: aba Assinaturas (migração 0025), aba Erros e
// aviso de erros (0026), envio de figura nova no cadastro de questões (0024).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, abrir, esperar } from './_infra.mjs';

const VERSAO = '2026-12-18-rascunho';
const PNG = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
const U = n => `22222222-2222-2222-2222-22222222222${n}`;
const ass = (id, extra) => ({ id, user_id: U(id), email: `conta${id}@exemplo.com`, plano_id: 'premium', plano_nome: 'Premium', situacao: 'ativa', vigente: true, vencendo: false, renova: false, origem: 'cortesia', ciclo: null,
  inicio: '2026-12-01T12:00:00Z', fim: null, cancelada_em: null, inadimplente_desde: null, observacao: null, concedido_por_email: 'adm@exemplo.com', ...extra });

function banco(st) {
  Object.assign(st, { chamou: [], figs: {}, erros: st.erros || [] });
  st.ass = st.ass || [ass(3), ass(2, { origem: 'provedor', ciclo: 'mensal', renova: true, fim: '2027-01-15T12:00:00Z', concedido_por_email: null }), ass(1, { vigente: false, situacao: 'expirada', fim: '2026-12-05T12:00:00Z', observacao: '<b>teste</b>' })];
  return async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel, versao_termos: VERSAO, aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    if (p.startsWith('/storage/')) { st.chamou.push({ rpc: 'storage', body: p }); return json(route, 200, {}); }
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : '';
    if (!rpc) return undefined;
    st.chamou.push({ rpc, body });
    if ((st.sem || []).includes(rpc)) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (rpc === 'admin_assinaturas') {
      const f = body.p_filtros, l = st.ass.filter(a => (!f.situacao || (f.situacao === 'vigente' ? a.vigente : f.situacao === 'encerrada' ? !a.vigente : false)) && (!f.busca || a.email.includes(f.busca)) && (!f.origem || a.origem === f.origem));
      return json(route, 200, { itens: l, total: l.length, resumo: { vigentes: st.ass.filter(a => a.vigente).length, pagas: 1, vencendo: 0, inadimplentes: 0 }, planos: [{ id: 'gratis', nome: 'Grátis' }, { id: 'premium', nome: 'Premium' }], proximo: null });
    }
    if (rpc === 'admin_encerrar_assinatura') {
      const a = st.ass.find(x => x.id === body.p_id);
      if (!a.vigente || st.trocada) return json(route, 400, { code: 'P0001', message: 'Esta assinatura não está mais vigente ou é paga. Atualize a lista.' });
      a.vigente = false; a.situacao = 'cancelada'; return json(route, 200, {});
    }
    if (rpc === 'admin_conceder_plano') return json(route, 200, {});
    if (rpc === 'admin_usuarios') return json(route, 200, { itens: st.ass.filter(a => a.email.includes(body.p_busca || '')).map(a => ({ user_id: a.user_id, email: a.email, papel: 'estudante' })), proximo: null });
    if (rpc === 'admin_planos') return json(route, 200, [{ id: 'gratis', nome: 'Grátis', ativo: true, limites: {}, recursos: [], ordem: 0 }, { id: 'premium', nome: 'Premium', ativo: true, limites: {}, recursos: [], ordem: 1 }]);
    if (rpc === 'configuracoes_publicas') return json(route, 200, { cobranca_ativa: false });
    if (rpc === 'admin_assinaturas_usuario') return json(route, 200, { assinaturas: st.ass.filter(a => a.user_id === body.p_user).map(a => ({ ...a, status: a.situacao })) });
    if (rpc === 'admin_erros') { const l = st.erros.filter(e => !!e.resolvido_em === (body.p_situacao === 'resolvidos')); return json(route, 200, { abertos: st.erros.filter(e => !e.resolvido_em).length, resolvidos: st.erros.filter(e => e.resolvido_em).length, ultimas_24h: 1, itens: l }); }
    if (rpc === 'admin_resolver_erro') { st.erros.find(e => e.assinatura === body.p_assinatura).resolvido_em = body.p_resolvido ? '2026-12-23T10:00:00Z' : null; return json(route, 200, {}); }
    if (rpc === 'registrar_erro') return json(route, 200, true);
    if (rpc === 'admin_questoes') return json(route, 200, { itens: [], contagem: {}, total: 0, proximo: null });
    if (rpc === 'admin_taxonomia') return json(route, 200, { areas: [], disciplinas: [], assuntos: [], bancas: [], orgaos: [] });
    if (rpc === 'admin_nova_figura') { const nova = !Object.values(st.figs).includes(body.p_dados), id = 'f' + 'a'.repeat(20); st.figs[id] = body.p_dados; return json(route, 200, { id, nova }); }
    if (rpc === 'admin_registrar_imagem') return json(route, 200, {});
    return undefined;
  };
}
async function painel(st, aba) {
  const r = await abrir({ extras: [banco(st)], ...(st.contexto ? { contexto: st.contexto } : {}) });
  await r.page.goto(env.base + 'admin.html#' + aba);
  await r.page.waitForSelector('#painel');
  return r;
}
const chamou = (st, rpc) => st.chamou.filter(c => c.rpc === rpc).map(c => c.body);

test('assinaturas: lista, filtros, encerrar concessão e abrir a conta em Planos', async () => {
  const st = { papel: 'admin' };
  const { page, ctx, problemas } = await painel(st, 'assinaturas');
  await page.waitForSelector('[data-asn="3"]');
  assert.deepEqual(chamou(st, 'admin_assinaturas')[0], { p_filtros: { situacao: 'vigente' }, p_cursor: null, p_limite: 20 });
  assert.match(await page.textContent('#asnResumo'), /Vigentes: 2.*Pagas: 1/s);
  assert.match(await page.textContent('[data-asn="2"]'), /Assinatura paga mensal.*renova em 15\/01\/2027/s);
  assert.equal(await page.locator('[data-asn="2"] [data-act=asn-encerrar]').count(), 0, 'assinatura paga não se encerra por aqui');
  await page.selectOption('#asnSit', ''); await page.click('form[data-form=asn] button[type=submit]');
  await page.waitForSelector('[data-asn="1"]');
  assert.match(await page.textContent('[data-asn="1"]'), /Expirada.*terminou em 05\/12\/2026.*<b>teste<\/b>/s);
  await page.click('[data-asn="3"] [data-act=asn-encerrar]');
  await page.click('[data-dlg=nao]');
  assert.equal(chamou(st, 'admin_encerrar_assinatura').length, 0);
  await page.click('[data-asn="3"] [data-act=asn-encerrar]');
  assert.match(await page.textContent('.dlg'), /conta3@exemplo\.com perde o plano Premium/);
  await page.click('[data-dlg=sim]');
  await page.waitForFunction(() => /Cancelada/.test(document.querySelector('[data-asn="3"]').textContent));
  assert.deepEqual(chamou(st, 'admin_encerrar_assinatura'), [{ p_id: 3 }]);
  await page.click('[data-asn="2"] [data-act=asn-conta]');
  await page.waitForSelector(`#plaConta[data-conta="${U(2)}"]`);
  await page.waitForSelector('#plaAtual[data-vigente="premium"]');
  // mudou o plano em Planos: a lista é lida de novo ao voltar
  const antes = chamou(st, 'admin_assinaturas').length;
  await page.selectOption('#conPlano', 'premium'); await page.click('form[data-form=conceder] button[type=submit]'); await page.click('[data-dlg=sim]');
  assert.ok(await esperar(() => chamou(st, 'admin_conceder_plano').length === 1)); await page.waitForFunction(() => /concedido/.test(document.querySelector('#toasts').textContent));
  await page.click('#aba-assinaturas');
  assert.ok(await esperar(() => chamou(st, 'admin_assinaturas').length === antes + 1));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('assinaturas: suporte só consulta; sem a 0025 explica o que falta', async () => {
  let r = await painel({ papel: 'suporte' }, 'assinaturas');
  await r.page.waitForSelector('[data-asn="3"]');
  assert.equal(await r.page.locator('.ass-item button').count(), 0);
  assert.equal(await r.page.locator('#aba-erros').count(), 0);
  await r.ctx.close();
  r = await painel({ papel: 'admin', sem: ['admin_assinaturas', 'admin_erros'] }, 'assinaturas');
  await r.page.waitForSelector('#asnSemMigracao');
  await r.page.click('#aba-erros'); await r.page.waitForSelector('#errSemMigracao');
  assert.deepEqual(r.problemas, []);
  await r.ctx.close();
});

test('erros: lista, resolve e reabre', async () => {
  const st = { papel: 'admin', erros: [{ assinatura: 'abc', pagina: 'app', mensagem: 'TypeError: <img src=x>', local: 'index.html:10:5', navegador: 'Chrome 140', ocorrencias: 3, primeira_em: '2026-12-22T10:00:00Z', ultima_em: '2026-12-23T10:00:00Z', resolvido_em: null, reaberto_em: null }] };
  const { page, ctx, problemas } = await painel(st, 'erros');
  await page.waitForSelector('[data-err=abc]');
  assert.match(await page.textContent('[data-err=abc]'), /3 vezes.*<img src=x>.*index\.html:10:5/s);
  await page.click('[data-act=err-resolver]');
  await page.waitForFunction(() => /Nenhum erro em aberto/.test(document.querySelector('#errTotal').textContent));
  await page.click('#errChip-resolvidos'); await page.waitForSelector('[data-err=abc]');
  await page.click('[data-act=err-resolver]');
  await page.waitForFunction(() => /Nenhum erro resolvido/.test(document.querySelector('#errTotal').textContent));
  assert.deepEqual(chamou(st, 'admin_resolver_erro'), [{ p_assinatura: 'abc', p_resolvido: true }, { p_assinatura: 'abc', p_resolvido: false }]);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('aviso de erros: manda só erro do site, sem repetir, e para sem a migração', async () => {
  const st = { papel: 'estudante' };
  const { page, ctx } = await abrir({ extras: [banco(st)] });
  // de verdade: exceção e promessa rejeitada em código servido pelo próprio site
  await page.route('**/quebra.js*', r => r.fulfill({ contentType: 'text/javascript', body: 'window.quebra = () => { setTimeout(() => { throw new Error("quebrou aqui"); }); Promise.reject(new TypeError("x is not a function")); };' }));
  await page.addScriptTag({ url: 'quebra.js?v=segredo' });
  await page.evaluate(() => { quebra(); quebra(); });
  assert.ok(await esperar(() => chamou(st, 'registrar_erro').length >= 2));
  await page.evaluate(() => {   // nada disto é defeito do site
    Promise.reject(new TypeError('Failed to fetch')); Promise.reject(Object.assign(new Error('http 400'), { status: 400 })); Promise.reject('texto');
    dispatchEvent(new ErrorEvent('error', { message: 'Script error.' }));
    dispatchEvent(new ErrorEvent('error', { message: 'de extensão', filename: 'chrome-extension://abc/x.js', lineno: 1 }));
    ERROS.http(404, 'rpc/a'); ERROS.http(503, 'questoes?enun=ilike.segredo'); ERROS.http(500, 'rpc/registrar_erro');
  });
  assert.ok(await esperar(() => chamou(st, 'registrar_erro').length >= 3));
  await page.waitForTimeout(300);
  const l = chamou(st, 'registrar_erro');
  assert.equal(l.length, 3, JSON.stringify(l));
  assert.deepEqual(l.map(x => x.p_mensagem).sort(), ['HTTP 503 em questoes', 'TypeError: x is not a function', 'Uncaught Error: quebrou aqui']);
  assert.ok(l.every(x => x.p_pagina === 'app' && /^Chrome \d+/.test(x.p_navegador) && !/segredo/.test(JSON.stringify(x))));
  assert.match(l.find(x => /quebrou/.test(x.p_mensagem)).p_local, /^quebra\.js:1:\d+$/);
  await ctx.close();
  const st2 = { papel: 'estudante', sem: ['registrar_erro'] };
  const r = await abrir({ extras: [banco(st2)] });
  await r.page.evaluate(async () => { ERROS.http(500, 'a'); await new Promise(x => setTimeout(x, 400)); ERROS.http(500, 'b'); await new Promise(x => setTimeout(x, 200)); });
  assert.equal(chamou(st2, 'registrar_erro').length, 1);
  await r.ctx.close();
});

test('aviso de erros: o que quebra antes do login espera por ele; site funciona sem o arquivo', async () => {
  const ctx = await env.browser.newContext(), page = await ctx.newPage();
  await page.route('**/assets/erros.js*', r => r.abort());
  await page.goto(env.base); await page.waitForSelector('#authForm');
  assert.equal(await page.evaluate(() => typeof window.ERROS), 'undefined');
  await page.unroute('**/assets/erros.js*');
  await page.goto('about:blank'); await page.goto(env.base); await page.waitForSelector('#authForm');
  const enviados = await page.evaluate(async () => {
    const l = []; let logado = false;
    ERROS.iniciar({ pagina: 'app', logado: () => logado, enviar: async b => { l.push(b.p_mensagem); } });
    for (let i = 0; i < 8; i++) ERROS.http(500, 'r' + i);
    const antes = l.length; logado = true; ERROS.soltar();
    for (let i = 0; i < 20; i++) ERROS.http(500, 's' + i);
    return [antes, l.length];
  });
  assert.deepEqual(enviados, [0, 10], '5 da fila, no máximo 10 por página');
  await ctx.close();
});

test('questões: envia figura nova, reduz a grande, recusa o que não é imagem', async () => {
  const st = { papel: 'admin' };
  const { page, ctx, problemas } = await painel(st, 'questoes');
  await page.click('[data-act=qst-nova]'); await page.waitForSelector('#qstFigArq');
  await page.setInputFiles('#qstFigArq', { name: 'a.png', mimeType: 'image/png', buffer: Buffer.from('não é imagem') });
  await page.waitForFunction(() => /não abre como imagem/.test(document.querySelector('#toasts').textContent));
  await page.setInputFiles('#qstFigArq', { name: 'a.gif', mimeType: 'image/gif', buffer: Buffer.from('GIF89a') });
  await page.waitForFunction(() => /Envie uma imagem PNG/.test(document.querySelector('#toasts').textContent));
  assert.equal(chamou(st, 'admin_nova_figura').length, 0);
  await page.setInputFiles('#qstFigArq', { name: 'a.png', mimeType: 'image/png', buffer: Buffer.from(PNG.split(',')[1], 'base64') });
  await page.waitForSelector('#qstFigs .qst-figs img');
  assert.equal(chamou(st, 'admin_nova_figura')[0].p_dados, PNG);
  assert.equal(await page.locator('#qstPrevia .qst-fig img').count(), 1);
  assert.ok(await esperar(() => chamou(st, 'admin_registrar_imagem').length === 1), 'admin já deixa a cópia no Storage');
  // ruído em 2400 px não cabe em PNG de 1 MB: reduz e passa a JPEG
  const grande = await page.evaluate(() => { const c = document.createElement('canvas'); c.width = 2400; c.height = 1200; const g = c.getContext('2d'), d = g.createImageData(2400, 1200); for (let i = 0; i < d.data.length; i++) d.data[i] = i % 4 === 3 ? 255 : Math.random() * 256; g.putImageData(d, 0, 0); return c.toDataURL('image/png').split(',')[1]; });
  await page.setInputFiles('#qstFigArq', { name: 'g.png', mimeType: 'image/png', buffer: Buffer.from(grande, 'base64') });
  assert.ok(await esperar(() => chamou(st, 'admin_nova_figura').length === 2, 20000));
  const d = chamou(st, 'admin_nova_figura')[1].p_dados;
  assert.match(d, /^data:image\/jpeg;base64,/); assert.ok(d.length * 0.75 <= 1024 * 1024 + 100);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
