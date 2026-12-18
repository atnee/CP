// Testes E2E da resolução de questões v2 (Sprint 2): favoritos, anotação, eliminar
// alternativas, tempo por questão, atalhos, tamanho da letra, modo foco, "Reportar erro"
// e degradação quando o banco ainda não tem a migração 0005.
// Rodar: NODE_PATH=$(npm root -g) node --test tests/e2e/
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara, UID } from './_infra.mjs';

/* backend simulado das tabelas/RPC novas (favoritos, anotacoes, denunciar) */
function backendV2(est = {}) {
  est.fav = est.fav || new Set(); est.notas = est.notas || new Map(); est.den = est.den || [];
  const eq = (url, k) => (url.searchParams.get(k) || '').replace(/^eq\./, '');
  const handler = ({ route, p, m, body, url, json: responder, db }) => {
    const json = async (...a) => { await responder(...a); return true; };   // true = rota tratada (ver _infra.mjs)
    if (est.terceira && !db.oficiais.some(q => q.id === 'fgv-t-2'))
      db.oficiais.push({ ...db.oficiais[0], id: 'fgv-t-2', num: '3', enun: 'Terceira questão' });
    const tabela = p === '/rest/v1/favoritos' || p === '/rest/v1/anotacoes';
    if (est.semTabelas && tabela) return json(route, 404, { code: 'PGRST205', message: "Could not find the table 'public.x' in the schema cache" });
    if (est.semTabelas && p === '/rest/v1/rpc/denunciar') return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.denunciar' });
    if (p === '/rest/v1/favoritos') {
      if (est.falhaFav && m !== 'GET') return json(route, 500, { message: 'falha simulada' });
      if (m === 'GET') return json(route, 200, [...est.fav].map(questao_id => ({ questao_id })));
      if (m === 'POST') { assert.equal(body.user_id, UID); est.fav.add(body.questao_id); return json(route, 201); }
      if (m === 'DELETE') { est.fav.delete(eq(url, 'questao_id')); return json(route, 204); }
    }
    if (p === '/rest/v1/anotacoes') {
      if (m === 'GET') return json(route, 200, [...est.notas].map(([questao_id, texto]) => ({ questao_id, texto, atualizado_em: new Date().toISOString() })));
      if (m === 'POST') { est.notas.set(body.questao_id, body.texto); return json(route, 201); }
      if (m === 'DELETE') { est.notas.delete(eq(url, 'questao_id')); return json(route, 204); }
    }
    if (p === '/rest/v1/rpc/denunciar') {
      if (est.den.length >= 20) return json(route, 400, { code: 'P0001', message: 'limite_diario: você já enviou 20 denúncias nas últimas 24 horas.' });
      if (est.den.some(d => d.p_questao === body.p_questao)) return json(route, 409, { code: '23505', message: 'ja_denunciada: você já tem uma denúncia em aberto para esta questão.' });
      est.den.push(body); return json(route, 200, { id: est.den.length, status: 'aberta' });
    }
  };
  return { est, extras: [handler] };
}
async function abrirV2(est = {}, opts = {}) {
  const b = backendV2(est);
  const r = await abrir({ ...opts, extras: b.extras });
  await irPara(r.page, 'questoes');
  await r.page.waitForSelector('#q-fgv-t-1');
  await r.page.waitForFunction(() => window.__estudos.v2.pronto);
  return { ...r, est: b.est };
}
const chamadas = (fake, p, m) => fake.db.chamadas.filter(c => c.p === p && (!m || c.m === m));

test('estrela de favorito: otimista, persiste e desfaz quando o servidor falha', async () => {
  const { page, ctx, est, problemas } = await abrirV2();
  const star = '#q-fgv-t-1 [data-act="v2-fav"]';
  assert.equal(await page.getAttribute(star, 'aria-pressed'), 'false');
  await page.click(star);
  assert.equal(await page.getAttribute(star, 'aria-pressed'), 'true', 'muda na hora');
  assert.ok(await esperar(() => est.fav.has('fgv-t-1')), 'gravou em favoritos');
  await page.click(star);
  assert.ok(await esperar(() => !est.fav.has('fgv-t-1')), 'removeu dos favoritos');
  est.falhaFav = true;
  await page.click(star);
  await page.waitForFunction(s => document.querySelector(s).getAttribute('aria-pressed') === 'false', star);
  assert.match(await page.locator('#toasts').innerText(), /Não foi possível salvar o favorito/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('anotação: salva sozinha (com espera), guarda cópia local e reaparece', async () => {
  const { page, ctx, fake, est, problemas } = await abrirV2({ notas: new Map([['ceb-t-1', 'nota que veio do servidor']]) });
  await page.click('#q-fgv-t-1 [data-act="v2-nota"]');
  const ta = '#qnt-fgv-t-1';
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qnt-fgv-t-1', 'foco vai para a anotação');
  await page.type(ta, 'Lembrar: art. 5º', { delay: 15 });
  assert.ok(await esperar(() => est.notas.get('fgv-t-1') === 'Lembrar: art. 5º', 4000), 'enviou ao servidor');
  assert.equal(chamadas(fake, '/rest/v1/anotacoes', 'POST').length, 1, 'uma gravação só, depois de parar de digitar');
  // o servidor (simulado) registra antes de o navegador processar a resposta: espera a confirmação local
  await page.waitForFunction(uid => JSON.parse(localStorage.getItem('estudosConcurso.v2.' + uid) || '{}').notas?.['fgv-t-1']?.pend === false, UID);
  assert.match(await page.locator('#qns-fgv-t-1').innerText(), /salva/i);
  const local = await page.evaluate(uid => JSON.parse(localStorage.getItem('estudosConcurso.v2.' + uid)).notas['fgv-t-1'], UID);
  assert.equal(local.t, 'Lembrar: art. 5º'); assert.equal(local.pend, false);
  // nota do servidor aparece na outra questão (indicador no botão)
  assert.equal(await page.locator('#q-ceb-t-1 .qv2-dot').count(), 1);
  await page.click('#q-ceb-t-1 [data-act="v2-nota"]');
  assert.equal(await page.inputValue('#qnt-ceb-t-1'), 'nota que veio do servidor');
  // apagar o texto apaga no servidor
  await page.fill(ta, '');
  assert.ok(await esperar(() => !est.notas.has('fgv-t-1'), 4000), 'anotação vazia é apagada');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('eliminar alternativa: botão ✕ e botão direito, só neste aparelho', async () => {
  const { page, ctx, problemas } = await abrirV2();
  await page.click('#q-fgv-t-1 [data-act="v2-elim"][data-el="C"]');
  assert.equal(await page.locator('#q-fgv-t-1 .qv2-alt.is-elim').count(), 1);
  assert.equal(await page.getAttribute('#q-fgv-t-1 [data-act="v2-elim"][data-el="C"]', 'aria-pressed'), 'true');
  await page.click('#q-fgv-t-1 [data-act="q-pick"][data-l="D"]', { button: 'right' });
  assert.equal(await page.locator('#q-fgv-t-1 .qv2-alt.is-elim').count(), 2, 'botão direito também risca');
  assert.equal(await page.getAttribute('#q-fgv-t-1 [data-act="q-pick"][data-l="D"]', 'aria-pressed'), 'false', 'botão direito não marca');
  const local = await page.evaluate(uid => JSON.parse(localStorage.getItem('estudosConcurso.v2.' + uid)).elim['fgv-t-1'], UID);
  assert.deepEqual(local, ['C', 'D']);
  await page.click('#q-fgv-t-1 [data-act="v2-elim"][data-el="C"]');
  assert.equal(await page.locator('#q-fgv-t-1 .qv2-alt.is-elim').count(), 1, 'clicar de novo desfaz');
  assert.equal(await page.locator('#q-ceb-t-1 [data-act="v2-elim"]').count(), 0, 'certo/errado não tem eliminar');
  // depois de responder, os botões de riscar somem
  await page.click('#q-fgv-t-1 [data-act="q-pick"][data-l="B"]');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.equal(await page.locator('#q-fgv-t-1 [data-act="v2-elim"]').count(), 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('atalhos de teclado: escolher, responder com tempo, navegar, favoritar, anotar e ajuda', async () => {
  const { page, ctx, fake, est, problemas } = await abrirV2();
  await page.waitForTimeout(300);
  await page.keyboard.press('b');   // sem foco em nada: vale a primeira questão
  assert.equal(await page.getAttribute('#q-fgv-t-1 [data-act="q-pick"][data-l="B"]', 'aria-pressed'), 'true');
  await page.keyboard.press('Shift+D');
  assert.equal(await page.locator('#q-fgv-t-1 .qv2-alt.is-elim').count(), 1, 'Shift+letra risca');
  await page.keyboard.press('Enter');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.ok(await esperar(() => chamadas(fake, '/rest/v1/rpc/responder').length === 1));
  const corpo = chamadas(fake, '/rest/v1/rpc/responder')[0].body;
  assert.equal(corpo.p_resposta, 'B');
  assert.ok(Number.isInteger(corpo.p_tempo_ms) && corpo.p_tempo_ms >= 300 && corpo.p_tempo_ms < 60000, 'tempo gasto em ms: ' + corpo.p_tempo_ms);
  await page.keyboard.press('ArrowRight');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'q-ceb-t-1', '→ vai para a próxima questão');
  await page.keyboard.press('c');
  assert.equal(await page.getAttribute('#q-ceb-t-1 [data-act="q-pick"][data-l="C"]', 'aria-pressed'), 'true');
  await page.keyboard.press('f');
  assert.ok(await esperar(() => est.fav.has('ceb-t-1')), 'F favorita');
  await page.keyboard.press('n');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'qnt-ceb-t-1', 'N abre a anotação');
  await page.keyboard.type('e b f ?');   // digitando: nada de atalho
  assert.equal(await page.inputValue('#qnt-ceb-t-1'), 'e b f ?');
  assert.equal(await page.getAttribute('#q-ceb-t-1 [data-act="q-pick"][data-l="C"]', 'aria-pressed'), 'true', 'E na anotação não marcou Errado');
  assert.ok(est.fav.has('ceb-t-1'), 'F na anotação não desfavoritou');
  assert.equal(await page.locator('#dialog-root [role=dialog]').count(), 0, '? na anotação não abriu ajuda');
  await page.keyboard.press('Enter');
  assert.equal(chamadas(fake, '/rest/v1/rpc/responder').length, 1, 'Enter na anotação não responde');
  await page.locator('#q-ceb-t-1').focus();
  await page.keyboard.press('ArrowLeft');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'q-fgv-t-1', '← volta');
  await page.keyboard.press('?');
  await page.waitForSelector('#dialog-root [role=dialog][aria-modal=true]');
  assert.match(await page.locator('#dialog-root').innerText(), /Atalhos de teclado[\s\S]*Favoritar/);
  assert.equal(await page.evaluate(() => document.activeElement.closest('[role=dialog]') !== null), true, 'foco dentro do diálogo');
  await page.keyboard.press('Tab'); await page.keyboard.press('Tab');
  assert.equal(await page.evaluate(() => document.activeElement.closest('[role=dialog]') !== null), true, 'foco preso no diálogo');
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#dialog-root [role=dialog]').count(), 0, 'Esc fecha');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('tamanho da letra e modo foco (preferências guardadas)', async () => {
  const { page, ctx, problemas } = await abrirV2();
  const tam = () => page.evaluate(() => parseFloat(getComputedStyle(document.querySelector('#q-fgv-t-1 .qtext')).fontSize));
  const antes = await tam();
  await page.click('[data-act="v2-fonte"][data-d="1"]');
  await page.click('[data-act="v2-fonte"][data-d="1"]');
  assert.ok(await tam() > antes + 2, 'A+ aumenta a letra');
  assert.match(await page.locator('.qv2-fz-v').innerText(), /120%/);
  await page.click('[data-act="v2-foco"]');
  assert.equal(await page.isVisible('#side'), false, 'modo foco esconde o menu');
  assert.equal(await page.isVisible('.qhero'), false);
  assert.equal(await page.isVisible('#q-fgv-t-1'), true);
  const prefs = await page.evaluate(() => JSON.parse(localStorage.getItem('estudosConcurso.v2prefs')));
  assert.deepEqual(prefs, { fz: 2, foco: true });
  await page.locator('#q-fgv-t-1').focus();
  await page.keyboard.press('Escape');
  assert.equal(await page.isVisible('#side'), true, 'Esc sai do modo foco');
  await page.click('[data-act="tab"][data-tab="editais"]');
  assert.equal(await page.isVisible('#side'), true);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('reportar erro: validação, envio, já reportada e limite diário', async () => {
  const { page, ctx, est, problemas } = await abrirV2({ terceira: true, den: [{ p_questao: 'ceb-t-1', p_motivo: 'outro', p_detalhe: 'x' }] });
  await page.click('#q-fgv-t-1 [data-act="v2-reportar"]');
  await page.waitForSelector('#dialog-root form[role=dialog][aria-modal=true]');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'v2RpM', 'foco no motivo');
  await page.selectOption('#v2RpM', 'outro');
  await page.click('#v2RpOk');
  assert.match(await page.locator('#v2RpE').innerText(), /Descreva o problema/);
  await page.fill('#v2RpX', 'Gabarito definitivo é a letra A.');
  await page.click('#v2RpOk');
  await page.waitForSelector('#dialog-root form', { state: 'detached' });
  assert.match(await page.locator('#toasts').innerText(), /relato foi enviado/);
  assert.deepEqual(est.den.at(-1), { p_questao: 'fgv-t-1', p_motivo: 'outro', p_detalhe: 'Gabarito definitivo é a letra A.' });
  assert.equal(await page.isDisabled('#q-fgv-t-1 [data-act="v2-reportar"]'), true);
  assert.match(await page.locator('#q-fgv-t-1 [data-act="v2-reportar"]').innerText(), /Erro reportado/);
  // já existe denúncia aberta desta questão
  await page.click('#q-ceb-t-1 [data-act="v2-reportar"]');
  await page.click('#v2RpOk');
  await page.waitForSelector('#v2RpE:not([hidden])');
  assert.match(await page.locator('#v2RpE').innerText(), /já reportou esta questão/);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#dialog-root form').count(), 0);
  assert.equal(await page.isDisabled('#q-ceb-t-1 [data-act="v2-reportar"]'), true, 'já reportada fica marcada');
  // limite diário
  for (let i = 0; i < 20; i++) est.den.push({ p_questao: 'outra-' + i });
  await page.click('#q-fgv-t-2 [data-act="v2-reportar"]');
  await page.click('#v2RpOk');
  await page.waitForSelector('#v2RpE:not([hidden])');
  assert.match(await page.locator('#v2RpE').innerText(), /limite de 20 relatos por dia/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('banco sem a migração 0005: recursos somem com aviso e a tela continua funcionando', async () => {
  const { page, ctx, fake, problemas } = await abrirV2({ semTabelas: true });
  await page.waitForSelector('.qv2-aviso');
  assert.match(await page.locator('.qv2-aviso').innerText(), /Favoritos.*anotações sincronizadas.*reportar erro.*atualização do servidor/);
  assert.equal(await page.locator('[data-act="v2-fav"]').count(), 0, 'sem estrela');
  assert.equal(await page.locator('[data-act="v2-reportar"]').count(), 0, 'sem reportar erro');
  // anotação continua, só neste aparelho
  await page.click('#q-fgv-t-1 [data-act="v2-nota"]');
  await page.type('#qnt-fgv-t-1', 'só local');
  await page.waitForFunction(() => /só neste aparelho/.test(document.getElementById('qns-fgv-t-1').textContent), null, { timeout: 4000 });
  assert.equal(chamadas(fake, '/rest/v1/anotacoes', 'POST').length, 0, 'não tenta gravar em tabela que não existe');
  // atalhos e resposta seguem normais
  await page.locator('#q-fgv-t-1').focus();
  await page.keyboard.press('b'); await page.keyboard.press('Enter');
  await page.waitForSelector('#q-fgv-t-1 .qres');
  assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você acertou/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('banco sem nenhuma migração (RPCs ausentes): nada quebra', async () => {
  const { page, ctx, problemas } = await abrirV2({ semTabelas: true }, { semMigracao: true });
  await page.click('#q-ceb-t-1 [data-act="q-pick"][data-l="C"]');
  await page.click('[data-act="q-answer"][data-id="ceb-t-1"]');
  assert.match(await page.locator('#q-ceb-t-1 .qres').innerText(), /Você acertou/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
