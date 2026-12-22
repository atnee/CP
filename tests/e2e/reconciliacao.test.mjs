// Testes E2E da conferência com o Asaas no painel (Sprint 7, migração 0021 e função
// asaas-reconciliar). Nada sai para o Asaas: a função é simulada.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, env } from './_infra.mjs';

const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' };
const PAG = { ambiente: 'sandbox', checkout_ativo: false, assinaturas_renovando: 1, pedidos_pendentes: 0, eventos: [] };
const ULTIMA = { id: 3, origem: 'cron', status: 'concluida', motivo: null, inicio: '2026-12-22T06:10:00Z', fim: '2026-12-22T06:11:00Z', verificados: 12, corrigidos: 1, erros: 2, atencao: 1, restantes: 0, freio: false };
const REC = { ambiente: 'sandbox', ultima: ULTIMA, na_fila: 12, atrasados: 0, avisos_presos: 0, pendencias_total: 0, pendencias: [] };
const PEND = [{ criado_em: '2026-12-22T06:10:00Z', pedido_id: 'p1', codigo: 'cancelada_aqui_ativa_no_asaas', assinatura: 'sub_<img src=x>', pagamento: null },
  { criado_em: '2026-12-22T06:10:00Z', pedido_id: 'p2', codigo: 'valor_divergente', assinatura: 'sub_2', pagamento: 'pay_2' }];

async function painel(st, contexto) {
  st.funcao = [];
  const ex = async ({ route, req, p, m, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: 'admin', versao_termos: '2026-12-18-rascunho' }]);
    if (p === '/rest/v1/rpc/configuracoes_publicas') return json(route, 200, { cobranca_ativa: false });
    if (p === '/rest/v1/rpc/admin_planos') return json(route, 200, []);
    if (p === '/rest/v1/rpc/admin_pagamentos') return json(route, 200, PAG);
    if (p === '/rest/v1/rpc/admin_reconciliacao') return st.rec ? json(route, 200, st.rec) : json(route, 404, { code: 'PGRST202', message: 'Could not find the function' });
    if (p === '/functions/v1/asaas-reconciliar') {
      st.funcao.push({ auth: req.headers().authorization, corpo: req.postData() });
      const r = await st.resposta();
      if (r.cair) { await route.abort(); return true; }
      await route.fulfill({ status: r.status || 200, headers: CORS, contentType: 'application/json', body: JSON.stringify(r.corpo) });
      return true;
    }
  };
  const r = await abrir({ extras: [ex], ...(contexto ? { contexto } : {}) });
  await r.page.goto(env.base + 'admin.html#planos');
  await r.page.waitForSelector('#pagSwitch');
  return r;
}

test('conferência: mostra a última, confere na hora e volta o foco ao botão', async () => {
  let soltar; const espera = new Promise(r => { soltar = r; });
  const st = { rec: REC, resposta: async () => { await espera; st.rec = { ...REC, ultima: { ...ULTIMA, id: 4, origem: 'admin', verificados: 20 } }; return { corpo: { execucao: 4, status: 'concluida', motivo: null, verificados: 20, corrigidos: 3, erros: 0, atencao: 0, restantes: 0, freio: false } }; } };
  const { page, ctx, problemas } = await painel(st);
  assert.match(await page.innerText('#recUltima'), /automática.*Concluída[\s\S]*12 conferido\(s\) · 1 corrigido\(s\) · 2 com erro/);
  assert.match(await page.innerText('#recBox'), /Nenhuma pendência/);
  await page.focus('[data-act="rec-agora"]'); await page.keyboard.press('Enter');
  await page.waitForSelector('[data-act="rec-agora"]:disabled');
  await page.click('[data-act="pag-atualizar"]'); await page.waitForTimeout(300);
  assert.ok(await page.isDisabled('[data-act="rec-agora"]'), 'atualizar no meio não libera outro clique');
  await page.evaluate(() => document.activeElement.blur());
  soltar();
  await page.waitForSelector('[data-act="rec-agora"]:not(:disabled)');
  assert.match(await page.innerText('#toasts'), /20 conferido\(s\), 3 corrigido\(s\)/);
  assert.match(await page.innerText('#recUltima'), /pelo painel/);
  assert.equal(await page.evaluate(() => document.activeElement.dataset.act), 'rec-agora');
  assert.deepEqual(st.funcao, [{ auth: 'Bearer tok', corpo: null }]);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('conferência: pendências, freio e atrasos aparecem sem virar HTML; cabe no celular', async () => {
  const st = { rec: { ...REC, ultima: { ...ULTIMA, status: 'falhou', motivo: 'chave_recusada', freio: true, restantes: 5 }, atrasados: 4, avisos_presos: 2, pendencias_total: 7, pendencias: PEND } };
  const { page, ctx, problemas } = await painel(st, { viewport: { width: 390, height: 800 } });
  const t = await page.innerText('#recBox');
  for (const re of [/Interrompida: o Asaas recusou a chave/, /Nada foi cancelado/, /5 ficaram para a próxima/, /4 pedido\(s\) sem conferência/, /2 aviso\(s\) sem pedido/, /Atenção \(7\)/, /ativa no Asaas: cancele lá/, /Valor menor que o do plano/, /sub_<img src=x>/]) assert.match(t, re);
  assert.equal(await page.locator('#recPend img').count(), 0);
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'sem rolagem lateral');
  if (process.env.FOTO) await page.locator('#blocoPagamentos').screenshot({ path: process.env.FOTO + '-reconc.png' });
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('conferência: função ausente, recusa e queda explicam o motivo e liberam o botão', async () => {
  const st = { rec: { ...REC, ultima: null } };
  const { page, ctx } = await painel(st);
  assert.match(await page.innerText('#recUltima'), /Nenhuma conferência/);
  for (const [r, re] of [[{ status: 404, corpo: { code: 'NOT_FOUND' } }, /ainda não está instalada/], [{ cair: true }, /pode não estar instalada/], [{ status: 409, corpo: { erro: 'Já há uma conferência em andamento.' } }, /em andamento/],
    [{ status: 500, corpo: {} }, /Não foi possível concluir/], [{ corpo: { status: 'falhou', motivo: 'asaas_fora_do_ar' } }, /interrompida: o Asaas não respondeu/]]) {
    st.resposta = () => r;
    await page.evaluate(() => { document.querySelector('#toasts').textContent = ''; });
    await page.click('[data-act="rec-agora"]');
    await page.waitForFunction(s => new RegExp(s).test(document.querySelector('#toasts').innerText), re.source);
    await page.waitForSelector('[data-act="rec-agora"]:not(:disabled)');
  }
  await ctx.close();
});

test('conferência: banco sem a 0021 mostra o aviso, sem botão, e o resto do bloco funciona', async () => {
  const { page, ctx, problemas } = await painel({ rec: null });
  assert.match(await page.innerText('#recSem'), /0021/);
  assert.equal(await page.locator('[data-act="rec-agora"]').count(), 0);
  assert.ok(await page.isVisible('#pagSwitch'));
  assert.deepEqual(problemas, []);
  await ctx.close();
});
