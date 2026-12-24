// Testes E2E de conta e LGPD (Sprint 2): aceite dos termos, Minha conta,
// exportação dos dados, exclusão da conta e páginas de termos/privacidade.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { env, abrir, fakeSupabase, SB, UID, painelConta } from './_infra.mjs';

const VERSAO = '2026-12-18-rascunho';

/* Rotas da migração 0006 simuladas. st controla o cenário:
   st.perfil (linha de perfis), st.semColunas (banco sem as colunas novas),
   st.semRpc (RPCs da 0006 ausentes), st.unicoAdmin (exclusão recusada). */
function contaExtras(st) {
  return async ({ route, p, m, url, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };   // true = rota tratada aqui
    if (p === '/auth/v1/signup') { st.signup = body; return json(route, 200, { access_token: 'tok', refresh_token: 'ref', expires_in: 3600, user: { id: UID, email: body.email } }); }
    if (p === '/rest/v1/perfis' && m === 'GET') {
      if (st.semColunas && url.search.includes('versao_termos')) return json(route, 400, { code: '42703', message: 'column perfis.versao_termos does not exist' });
      return json(route, 200, st.perfil ? [st.perfil] : []);
    }
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice('/rest/v1/rpc/'.length) : '';
    if (!['aceitar_termos', 'exportar_meus_dados', 'excluir_minha_conta'].includes(rpc)) return undefined;
    if (st.semRpc) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (rpc === 'aceitar_termos') {
      st.perfil = { ...st.perfil, versao_termos: body.p_versao, aceitou_termos_em: new Date().toISOString() };
      return json(route, 200, { versao_termos: body.p_versao, aceitou_termos_em: st.perfil.aceitou_termos_em });
    }
    if (rpc === 'exportar_meus_dados') return json(route, 200, { formato: 'estudos-concurso/exportacao-lgpd', conta: { id: UID, email: 'teste@exemplo.com' }, perfil: st.perfil, respostas: [{ questao_id: 'fgv-t-1' }] });
    if (rpc === 'excluir_minha_conta') {
      if (st.unicoAdmin) return json(route, 400, { code: 'P0001', message: 'Você é o único administrador. Promova outra conta a administrador antes de excluir a sua.' });
      if (body.p_confirmacao !== 'EXCLUIR') return json(route, 400, { code: '22023', message: 'Confirmação incorreta: digite EXCLUIR.' });
      st.excluida = true; return json(route, 200, { excluida: true });
    }
  };
}
const chamadas = (fake, rpc) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + rpc);

async function abrirConta(st, opts = {}) {
  return abrir({ ...opts, extras: [contaExtras(st)] });
}
async function abrirSemLogin(st, opts = {}) {
  const fake = fakeSupabase({ ...opts, extras: [contaExtras(st)] });
  const ctx = await env.browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await ctx.newPage();
  const problemas = [];
  page.on('console', m => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) problemas.push(m.text()); });
  page.on('pageerror', e => problemas.push(String(e)));
  await page.route(SB + '/**', fake.handler);
  await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
  await page.goto(env.base);
  return { page, ctx, fake, problemas };
}

test('cadastro exige aceitar os termos e registra o aceite no perfil', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: null, aceitou_termos_em: null } };
  const { page, ctx, fake, problemas } = await abrirSemLogin(st);
  await page.click('[data-auth="criar"]');
  const cb = page.locator('#authTermos');
  assert.equal(await cb.isChecked(), false);
  assert.equal(await page.locator('label[for="authTermos"] a[href="termos.html"][target="_blank"]').count(), 1);
  assert.equal(await page.locator('label[for="authTermos"] a[href="privacidade.html"][target="_blank"]').count(), 1);
  await page.fill('#authEmail', 'novo@exemplo.com');
  await page.fill('#authPass', 'senha-de-teste');
  await page.click('#authForm button[type=submit]');
  assert.match(await page.locator('.auth-msg').innerText(), /aceite os Termos/);
  assert.equal(st.signup, undefined, 'sem aceite não chama o cadastro');
  await page.fill('#authPass', 'senha-de-teste');
  await page.check('#authTermos');
  await page.click('#authForm button[type=submit]');
  await page.waitForSelector('#auth', { state: 'detached' });
  assert.equal(st.signup.email, 'novo@exemplo.com');
  await page.waitForFunction(() => !localStorage.getItem('estudosConcurso.termosPendentes'));
  assert.deepEqual(chamadas(fake, 'aceitar_termos').map(c => c.body), [{ p_versao: VERSAO }]);
  assert.equal(await page.locator('[data-conta="termos"]').count(), 0, 'quem aceitou no cadastro não vê o aviso');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('conta antiga sem aceite vê aviso educado (Esc não fecha) e aceita', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: null } };
  const { page, ctx, fake, problemas } = await abrirConta(st);
  const dlg = page.locator('[data-conta="termos"][role="dialog"][aria-modal="true"]');
  await dlg.waitFor();
  assert.equal(await dlg.locator('a[href="termos.html"]').count(), 1);
  assert.equal(await dlg.locator('a[href="privacidade.html"]').count(), 1);
  assert.equal(await page.evaluate(() => document.activeElement.dataset.act), 'conta-termos-aceitar', 'foco no botão ao abrir');
  await page.keyboard.press('Escape');
  assert.equal(await dlg.count(), 1, 'aviso de aceite é obrigatório');
  await page.click('[data-act="conta-termos-aceitar"]');
  await dlg.waitFor({ state: 'detached' });
  assert.deepEqual(chamadas(fake, 'aceitar_termos').map(c => c.body), [{ p_versao: VERSAO }]);
  assert.equal(st.perfil.versao_termos, VERSAO);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('versão atual já aceita: nenhum aviso', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: VERSAO, aceitou_termos_em: '2026-12-18T10:00:00Z' } };
  const { page, ctx, fake, problemas } = await abrirConta(st);
  await page.waitForTimeout(800);
  assert.equal(await page.locator('[data-conta="termos"]').count(), 0);
  assert.equal(chamadas(fake, 'aceitar_termos').length, 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Minha conta: dados da conta, links, Esc fecha e devolve o foco', async () => {
  const st = { perfil: { papel: 'admin', versao_termos: VERSAO, aceitou_termos_em: '2026-12-18T10:00:00Z' } };
  const { page, ctx, problemas } = await abrirConta(st);
  await painelConta(page);
  const dlg = page.locator('[data-conta="painel"][role="dialog"][aria-modal="true"]');
  await dlg.waitFor();
  assert.equal(await page.locator('#contaEmail').innerText(), 'teste@exemplo.com');
  assert.equal(await page.locator('#contaPapel').innerText(), 'Administrador');
  assert.match(await page.locator('#contaTermos').innerText(), new RegExp(VERSAO));
  assert.equal(await dlg.locator('a[href="termos.html"][target="_blank"]').count(), 1);
  assert.equal(await page.evaluate(() => document.activeElement.dataset.act), 'conta-fechar');
  await page.keyboard.press('Escape');
  await dlg.waitFor({ state: 'detached' });
  assert.equal(await page.evaluate(() => document.activeElement.dataset.act), 'conta-abrir', 'foco volta para o botão');
  assert.equal(await page.locator('#view a[href="privacidade.html"]').count(), 1, 'links em Configurações');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Baixar meus dados: chama exportar_meus_dados e baixa JSON', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: VERSAO } };
  const { page, ctx, fake, problemas } = await abrirConta(st);
  await painelConta(page);
  await page.locator('[data-conta="painel"]').waitFor();
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('[data-act="conta-baixar"]')]);
  assert.match(dl.suggestedFilename(), /^meus-dados-estudos-\d{4}-\d{2}-\d{2}\.json$/);
  const j = JSON.parse(await readFile(await dl.path(), 'utf8'));
  assert.equal(j.conta.email, 'teste@exemplo.com');
  assert.equal(j.respostas.length, 1);
  assert.equal(chamadas(fake, 'exportar_meus_dados').length, 1);
  await page.waitForFunction(() => /Arquivo baixado/.test(document.getElementById('contaMsg').textContent));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Excluir minha conta: exige EXCLUIR, limpa o navegador e sai', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: VERSAO } };
  const { page, ctx, fake, problemas } = await abrirConta(st);
  await painelConta(page);
  await page.click('[data-act="conta-excluir"]');
  const dlg = page.locator('[data-conta="excluir"][role="dialog"]');
  await dlg.waitFor();
  assert.equal(await page.evaluate(() => document.activeElement.id), 'contaConf', 'foco no campo de confirmação');
  assert.match(await dlg.innerText(), /não é possível desfazer/i);
  const ok = page.locator('[data-act="conta-excluir-ok"]');
  assert.ok(await ok.isDisabled());
  await page.fill('#contaConf', 'excluir');
  assert.ok(await ok.isDisabled(), 'minúsculas não confirmam');
  await page.fill('#contaConf', 'EXCLUIR');
  assert.ok(await ok.isEnabled());
  await ok.click();
  await page.waitForSelector('#auth');
  assert.match(await page.locator('.auth-msg').innerText(), /conta e seus dados foram excluídos/);
  assert.deepEqual(chamadas(fake, 'excluir_minha_conta').map(c => c.body), [{ p_confirmacao: 'EXCLUIR' }]);
  assert.ok(st.excluida);
  const restos = await page.evaluate(() => Object.keys(localStorage).filter(k => k.startsWith('estudosConcurso')));
  assert.deepEqual(restos, [], 'nada do app fica no navegador');
  assert.equal(await page.locator('[data-act="conta-abrir"]').count(), 0, 'saiu da conta');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('Excluir: único administrador recebe a mensagem e continua logado', async () => {
  const st = { perfil: { papel: 'admin', versao_termos: VERSAO }, unicoAdmin: true };
  const { page, ctx, problemas } = await abrirConta(st);
  await painelConta(page);
  await page.click('[data-act="conta-excluir"]');
  await page.fill('#contaConf', 'EXCLUIR');
  await page.click('[data-act="conta-excluir-ok"]');
  await page.waitForFunction(() => /único administrador/.test(document.getElementById('contaMsg').textContent));
  assert.equal(await page.locator('#auth').count(), 0);
  assert.ok(await page.evaluate(() => !!localStorage.getItem('estudosConcurso.sessao')));
  await page.click('[data-act="conta-voltar"]');
  await page.locator('[data-conta="painel"]').waitFor();
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('banco sem a migração 0006: nada bloqueia e as ações explicam o que fazer', async () => {
  const st = { perfil: { papel: 'estudante' }, semColunas: true, semRpc: true };
  const { page, ctx, fake, problemas } = await abrirSemLogin(st);
  await page.click('[data-auth="criar"]');
  await page.fill('#authEmail', 'velho@exemplo.com');
  await page.fill('#authPass', 'senha-de-teste');
  await page.check('#authTermos');
  await page.click('#authForm button[type=submit]');
  await page.waitForSelector('#auth', { state: 'detached' });
  await page.waitForTimeout(800);
  assert.equal(await page.locator('[data-conta="termos"]').count(), 0, 'sem aviso bloqueante');
  await painelConta(page);
  await page.locator('[data-conta="painel"]').waitFor();
  assert.equal(await page.locator('#contaPapel').innerText(), 'Estudante');
  assert.match(await page.locator('#contaTermos').innerText(), /Indisponível/);
  await page.click('[data-act="conta-baixar"]');
  await page.waitForFunction(() => /Exportar backup/.test(document.getElementById('contaMsg').textContent));
  await page.click('[data-act="conta-excluir"]');
  await page.fill('#contaConf', 'EXCLUIR');
  await page.click('[data-act="conta-excluir-ok"]');
  await page.waitForFunction(() => /ainda não está disponível/.test(document.getElementById('contaMsg').textContent));
  assert.equal(await page.locator('#auth').count(), 0, 'continua logado');
  assert.equal(chamadas(fake, 'excluir_minha_conta').length, 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('banco antigo também sem RPCs 0002 (semMigracao): login segue normal', async () => {
  const st = { perfil: null, semColunas: true, semRpc: true };
  const { page, ctx, problemas } = await abrirConta(st, { semMigracao: true });
  await page.waitForTimeout(800);
  assert.equal(await page.locator('[data-conta="termos"]').count(), 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

for (const [arq, titulo] of [['termos.html', /Termos de uso/], ['privacidade.html', /Política de privacidade/]])
test(`${arq}: rascunho, noindex e versão`, async () => {
  const page = await env.browser.newPage();
  const erros = []; page.on('pageerror', e => erros.push(String(e)));
  const r = await page.goto(env.base + arq);
  assert.equal(r.status(), 200);
  assert.match(await page.locator('h1').innerText(), titulo);
  assert.equal(await page.getAttribute('meta[name="robots"]', 'content'), 'noindex');
  assert.equal(await page.getAttribute('html', 'lang'), 'pt-BR');
  assert.match(await page.locator('.rascunho').innerText(), /Rascunho — pendente de revisão jurídica/);
  assert.equal(await page.locator('#versao').innerText(), VERSAO);
  const txt = await page.locator('body').innerText();
  assert.match(txt, /\[NOME DO CONTROLADOR\]/);
  if (arq === 'privacidade.html') { assert.match(txt, /Supabase/); assert.match(txt, /art\. 18/); assert.match(txt, /localStorage/); }
  assert.deepEqual(erros, []);
  await page.close();
});

test('versão dos termos no app é a mesma das páginas', async () => {
  const html = await readFile(new URL('../../index.html', import.meta.url), 'utf8');
  assert.match(html, new RegExp(`const TERMOS_VERSAO = '${VERSAO}'`));
});

/* auditoria 24/12/2026: link de login de outra conta não troca a sessão sem perguntar */
const usuarioDoLink = u => async ({ route, p, m, json }) => { if (p === '/auth/v1/user' && m === 'GET') { await json(route, 200, u); return true; } };
const sessaoAtual = page => page.evaluate(() => (JSON.parse(localStorage.getItem('estudosConcurso.sessao') || 'null') || { user: {} }).user.email);

test('link de login de outra conta pergunta antes de trocar a sessão', async () => {
  const { page, ctx, fake, problemas } = await abrir({ extras: [usuarioDoLink({ id: '22222222-2222-2222-2222-222222222222', email: 'outra@exemplo.com' })] });
  const link = env.base + '#access_token=de-outro&refresh_token=r&expires_in=3600&type=signup';
  await page.goto('about:blank'); await page.goto(link);
  await page.waitForSelector('[role="alertdialog"]');
  assert.match(await page.textContent('#dlgM'), /outra@exemplo\.com.*teste@exemplo\.com/);
  assert.equal(await sessaoAtual(page), 'teste@exemplo.com');
  await page.click('[data-dlg="no"]');
  await page.waitForSelector('[role="alertdialog"]', { state: 'detached' });
  assert.equal(await sessaoAtual(page), 'teste@exemplo.com');
  assert.ok(!page.url().includes('access_token'), 'o token sai do endereço');
  await page.goto('about:blank'); await page.goto(link);
  await page.click('[data-dlg="yes"]');
  await page.waitForFunction(() => JSON.parse(localStorage.getItem('estudosConcurso.sessao')).user.email === 'outra@exemplo.com');
  assert.ok(fake.db.chamadas.length > 0); assert.deepEqual(problemas, []);
  await ctx.close();
});

test('link de confirmação do próprio cadastro entra direto; sem login e sem cadastro, pergunta', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: VERSAO, aceitou_termos_em: new Date().toISOString() } };
  const fake = fakeSupabase({ extras: [usuarioDoLink({ id: UID, email: 'Novo@exemplo.com' }), contaExtras(st)] });
  for (const cadastrou of [true, false]) {
    const ctx = await env.browser.newContext(); const page = await ctx.newPage();
    await page.route(SB + '/**', fake.handler); await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
    await page.goto(env.base);
    if (cadastrou) await page.evaluate(() => localStorage.setItem('estudosConcurso.termosPendentes', JSON.stringify({ versao: 'x', email: 'novo@exemplo.com', em: new Date().toISOString() })));
    await page.goto('about:blank'); await page.goto(env.base + '#access_token=t&refresh_token=r&expires_in=3600&type=signup');
    if (cadastrou) { await page.waitForFunction(() => localStorage.getItem('estudosConcurso.sessao')); assert.equal(await page.locator('[role="alertdialog"]').count(), 0); }
    else { await page.waitForSelector('[role="alertdialog"]'); assert.equal(await sessaoAtual(page), undefined); }
    await ctx.close();
  }
});

test('senha nova exige 10 caracteres; entrar aceita senha antiga menor', async () => {
  const st = { perfil: { papel: 'estudante', versao_termos: VERSAO, aceitou_termos_em: new Date().toISOString() } };
  const { page, ctx, fake } = await abrirSemLogin(st);
  await page.click('[data-auth="criar"]');
  await page.fill('#authEmail', 'novo@exemplo.com'); await page.fill('#authPass', 'curta1234'); await page.check('#authTermos');
  await page.click('#authForm button[type=submit]');
  assert.match(await page.textContent('.auth-msg'), /pelo menos 10/);
  assert.equal(fake.db.chamadas.filter(c => c.p === '/auth/v1/signup').length, 0);
  await page.click('[data-auth="entrar"]');
  await page.fill('#authEmail', 'teste@exemplo.com'); await page.fill('#authPass', 'antiga');
  await page.click('#authForm button[type=submit]');
  await page.waitForSelector('#auth', { state: 'detached' });
  await ctx.close();
});
