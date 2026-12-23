// Testes E2E do painel administrativo (Sprint 3): admin.html reaproveita a
// sessão do app, mostra só as seções do papel e chama as RPCs da migração 0008.
// O Supabase simulado repete as checagens de papel do banco (42501).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, abrir, esperar, SB, UID } from './_infra.mjs';

const VERSAO = '2026-12-18-rascunho';
const PODE = {
  admin_denuncias: ['admin', 'editor', 'moderador'], admin_moderar_denuncia: ['admin', 'editor', 'moderador'],
  admin_usuarios: ['admin'], admin_definir_papel: ['admin'], admin_auditoria: ['admin', 'suporte'], admin_indicadores: ['admin']
};

function novoEstado(papel) {
  return {
    papel,
    denuncias: [
      { id: 7, status: 'aberta', motivo: 'gabarito_errado', detalhe: 'O gabarito certo é A', resposta: null, criado_em: '2026-12-17T10:00:00Z', resolvido_em: null,
        outras_denuncias: 0, historico: [],
        questao: { id: 'fgv-t-1', oficial: true, tipo: 'ME', banca: 'FGV', orgao: 'OAB', ano: 2025, enun: 'Qual alternativa está correta?', alts: { A: 'Errada', B: 'Correta' }, gab: 'B', situacao: 'ativa' } },
      { id: 8, status: 'aberta', motivo: 'outro', detalhe: 'Repetida', resposta: null, criado_em: '2026-12-17T11:00:00Z', resolvido_em: null,
        outras_denuncias: 0, historico: [],
        questao: { id: 'ceb-t-1', oficial: true, tipo: 'CE', banca: 'Cebraspe', enun: 'A lei de Ohm…', alts: null, gab: 'C', situacao: 'ativa' } }
    ],
    usuarios: [
      { user_id: UID, email: 'teste@exemplo.com', papel, criado_em: '2026-11-01T10:00:00Z', ultima_atividade: '2026-12-17T10:00:00Z', tentativas: 12, questoes_respondidas: 9 },
      { user_id: '22222222-2222-2222-2222-222222222222', email: 'aluna@exemplo.com', papel: 'estudante', criado_em: '2026-12-10T10:00:00Z', ultima_atividade: null, tentativas: 0, questoes_respondidas: 0 }
    ],
    logs: [{ id: 1, ocorrido_em: '2026-12-16T10:00:00Z', acao: 'conta_excluida', alvo: 'usuario:x', detalhes: {}, ator: null, ator_email: null }],
    moderacoes: [], trocas: []
  };
}

function adminExtras(st) {
  return async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel, versao_termos: VERSAO, aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice('/rest/v1/rpc/'.length) : '';
    if (!PODE[rpc]) return undefined;
    if (st.semMigracao) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (!PODE[rpc].includes(st.papel)) return json(route, 403, { code: '42501', message: 'Acesso negado: esta área é restrita à equipe.' });
    if (rpc === 'admin_denuncias') {
      const f = body.p_filtros || {};
      const itens = st.denuncias.filter(d => (!f.status || d.status === f.status) && (!f.motivo || d.motivo === f.motivo));
      const contagem = {}; for (const d of st.denuncias) contagem[d.status] = (contagem[d.status] || 0) + 1;
      return json(route, 200, { itens, proximo: null, contagem, pode_ver_email: st.papel === 'admin' });
    }
    if (rpc === 'admin_moderar_denuncia') {
      const d = st.denuncias.find(x => x.id === body.p_id);
      st.moderacoes.push(body);
      d.status = body.p_status; d.resposta = body.p_resposta;
      if (body.p_situacao_questao) d.questao.situacao = body.p_situacao_questao;
      if (body.p_status !== 'em_analise') d.resolvido_em = new Date().toISOString();
      st.logs.unshift({ id: st.logs.length + 1, ocorrido_em: new Date().toISOString(), acao: 'denuncia_moderada', alvo: 'denuncia:' + d.id, detalhes: { status: d.status }, ator: UID, ator_email: 'teste@exemplo.com' });
      return json(route, 200, { id: d.id, status: d.status, resposta: d.resposta, situacao_questao: d.questao.situacao });
    }
    if (rpc === 'admin_usuarios') {
      const b = (body.p_busca || '').toLowerCase();
      return json(route, 200, { itens: st.usuarios.filter(u => u.email.includes(b)), proximo: null, admins: st.usuarios.filter(u => u.papel === 'admin').length });
    }
    if (rpc === 'admin_definir_papel') {
      const u = st.usuarios.find(x => x.user_id === body.p_user);
      if (u.papel === 'admin' && st.usuarios.filter(x => x.papel === 'admin').length <= 1)
        return json(route, 400, { code: 'P0001', message: 'Esta é a última conta de administrador. Promova outra conta antes de mudar este papel.' });
      const anterior = u.papel; u.papel = body.p_papel; st.trocas.push(body);
      return json(route, 200, { user_id: u.user_id, papel: u.papel, anterior, alterado: true });
    }
    if (rpc === 'admin_auditoria') return json(route, 200, { itens: st.logs, proximo: null, acoes: [...new Set(st.logs.map(l => l.acao))] });
    if (rpc === 'admin_indicadores') {
      const hoje = new Date();
      const dias = Array.from({ length: 30 }, (_, i) => { const d = new Date(hoje); d.setDate(d.getDate() - 29 + i); return { dia: d.toISOString().slice(0, 10), respostas: i === 29 ? 5 : (i === 19 ? 2 : 0) }; });
      return json(route, 200, { gerado_em: hoje.toISOString(), usuarios_total: 42, novos_7d: 3, novos_30d: 9, ativos_7d: 4, ativos_30d: 11, denuncias_abertas: 2, denuncias_em_analise: 0, respostas_por_dia: dias });
    }
  };
}

/* entra no app (index.html) com o papel dado e depois abre o painel na mesma aba */
async function abrirPainel(papel, extra = {}) {
  const st = { ...novoEstado(papel), ...extra };
  const r = await abrir({ extras: [adminExtras(st)] });
  return { ...r, st };
}
async function irAoPainel(page) {
  await page.goto(env.base + 'admin.html');
  await page.waitForFunction(() => !/Carregando/.test(document.querySelector('#conteudo').textContent) || document.querySelector('#painel'));
}
const abas = page => page.$$eval('[role=tab]', els => els.map(e => e.textContent.trim()));
const rpcs = (fake, nome) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + nome);

test('painel: sem login mostra aviso com link para o app', async () => {
  const ctx = await env.browser.newContext();
  const page = await ctx.newPage();
  const erros = []; page.on('pageerror', e => erros.push(String(e)));
  await page.route(SB + '/**', r => r.fulfill({ status: 500, body: '' }));
  await page.route(/fonts\.(googleapis|gstatic)\.com/, r => r.abort());
  await page.goto(env.base + 'admin.html');
  await page.waitForSelector('#semAcesso');
  assert.match(await page.textContent('#semAcesso'), /Faça login/);
  assert.equal(await page.locator('#semAcesso a[href="index.html"]').count(), 1);
  assert.equal(await page.locator('[role=tab]').count(), 0);
  assert.deepEqual(erros, []);
  await ctx.close();
});

test('painel: estudante não vê o link no app e recebe "Acesso restrito"', async () => {
  const { page, ctx, fake, problemas } = await abrirPainel('estudante');
  await esperar(() => fake.db.chamadas.some(c => c.p === '/rest/v1/perfis'));
  await page.waitForTimeout(300);
  assert.equal(await page.locator('#navAdmin').count(), 0, 'link do painel aparece para estudante');
  await irAoPainel(page);
  await page.waitForSelector('#semAcesso');
  assert.match(await page.textContent('#semAcesso'), /Acesso restrito/);
  assert.equal(await page.locator('#semAcesso a[href="index.html"]').count(), 1);
  assert.equal(await page.locator('[role=tab]').count(), 0);
  assert.equal(fake.db.chamadas.filter(c => c.p.startsWith('/rest/v1/rpc/admin_')).length, 0, 'painel chamou RPC admin para estudante');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('painel: moderador vê o link, só a aba Denúncias e modera uma denúncia', async () => {
  const { page, ctx, fake, st, problemas } = await abrirPainel('moderador');
  await page.waitForSelector('#navAdmin[href="admin.html"]');
  await irAoPainel(page);
  await page.waitForSelector('[data-den="7"]');
  assert.deepEqual(await abas(page), ['Denúncias']);
  // questão com gabarito para a equipe
  assert.match(await page.textContent('[data-den="7"] .questao'), /Gabarito:\s*B/);
  assert.equal(await page.locator('[data-den="7"] .alts li.gab').count(), 1);
  // sem e-mail do autor para moderador
  assert.doesNotMatch(await page.textContent('[data-den="7"]'), /por .*@/);

  // filtro por motivo
  await page.selectOption('#denMotivo', 'gabarito_errado');
  await page.click('form[data-form=den] button[type=submit]');
  await page.waitForFunction(() => !document.querySelector('[data-den="8"]'));
  assert.deepEqual(rpcs(fake, 'admin_denuncias').at(-1).body.p_filtros, { ordem: 'antigas', status: 'aberta', motivo: 'gabarito_errado' });

  // rejeitar sem nota é barrado no navegador
  await page.click('[data-den="7"] [data-act=moderar][data-status=rejeitada]');
  await page.waitForSelector('.toast.err');
  assert.equal(st.moderacoes.length, 0);

  // em análise
  await page.click('[data-den="7"] [data-act=moderar][data-status=em_analise]');
  await esperar(() => st.moderacoes.length === 1);
  assert.equal(st.moderacoes[0].p_status, 'em_analise');
  await page.waitForSelector('.toast.ok');

  // resolver com nota e marcando a questão como anulada (pede confirmação)
  await page.selectOption('#denStatus', '');
  await page.click('form[data-form=den] button[type=submit]');
  await page.waitForSelector('[data-den="7"] .badge[data-st=em_analise]');
  await page.fill('#resp-7', 'Gabarito revisado; questão anulada.');
  await page.selectOption('#sit-7', 'anulada');
  await page.click('[data-den="7"] [data-act=moderar][data-status=resolvida]');
  await page.waitForSelector('[role=dialog]');
  await page.click('[data-dlg=sim]');
  await esperar(() => st.moderacoes.length === 2);
  assert.deepEqual(st.moderacoes[1], { p_id: 7, p_status: 'resolvida', p_resposta: 'Gabarito revisado; questão anulada.', p_situacao_questao: 'anulada' });
  await page.waitForSelector('[data-den="7"] .badge[data-st=resolvida]');
  assert.match(await page.textContent('[data-den="7"] [data-situacao]'), /Anulada/);

  // nenhuma RPC só de admin foi chamada
  for (const n of ['admin_usuarios', 'admin_indicadores', 'admin_auditoria', 'admin_definir_papel']) assert.equal(rpcs(fake, n).length, 0, n);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('painel: suporte vê só Auditoria e Assinaturas', async () => {
  const { page, ctx, problemas } = await abrirPainel('suporte');
  await page.waitForSelector('#navAdmin');
  await page.reload();   // sessão já guardada: o link volta depois de ler o perfil
  await page.waitForSelector('#navAdmin');
  await irAoPainel(page);
  await page.waitForSelector('[data-log="1"]');
  assert.deepEqual(await abas(page), ['Auditoria', 'Assinaturas']);
  assert.match(await page.textContent('[data-log="1"]'), /sistema/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('painel: admin vê todas as seções, troca papel com confirmação e vê indicadores reais', async () => {
  const { page, ctx, fake, st, problemas } = await abrirPainel('admin');
  await page.waitForSelector('#navAdmin');
  await irAoPainel(page);
  await page.waitForSelector('[data-den="7"]');
  assert.deepEqual(await abas(page), ['Denúncias', 'Usuários e papéis', 'Auditoria', 'Indicadores', 'Planos e cobrança', 'Assinaturas', 'Figuras', 'Taxonomia', 'Questões', 'Erros']);

  // usuários: busca e troca de papel
  await page.click('[data-act=secao][data-secao=usuarios]');
  await page.waitForSelector('[data-usr="22222222-2222-2222-2222-222222222222"]');
  await page.fill('#usrBusca', 'aluna');
  await page.click('form[data-form=usr] button[type=submit]');
  await page.waitForFunction(uid => !document.querySelector(`[data-usr="${uid}"]`), UID);
  assert.equal(rpcs(fake, 'admin_usuarios').at(-1).body.p_busca, 'aluna');
  // cancelar a confirmação não troca nada
  await page.selectOption('[data-papel-de="22222222-2222-2222-2222-222222222222"]', 'moderador');
  await page.waitForSelector('[role=dialog]');
  await page.click('[data-dlg=nao]');
  assert.equal(st.trocas.length, 0);
  assert.equal(await page.inputValue('[data-papel-de="22222222-2222-2222-2222-222222222222"]'), 'estudante');
  // confirmar troca
  await page.selectOption('[data-papel-de="22222222-2222-2222-2222-222222222222"]', 'moderador');
  await page.click('[data-dlg=sim]');
  await esperar(() => st.trocas.length === 1);
  assert.deepEqual(st.trocas[0], { p_user: '22222222-2222-2222-2222-222222222222', p_papel: 'moderador' });
  await page.waitForSelector('.toast.ok');

  // último admin: o erro do banco aparece e o seletor volta ao papel anterior
  await page.fill('#usrBusca', '');
  await page.click('form[data-form=usr] button[type=submit]');
  await page.waitForSelector(`[data-papel-de="${UID}"]`);
  await page.selectOption(`[data-papel-de="${UID}"]`, 'estudante');
  await page.click('[data-dlg=sim]');
  await page.waitForFunction(() => [...document.querySelectorAll('.toast.err')].some(t => /última conta de administrador/.test(t.textContent)));
  assert.equal(await page.inputValue(`[data-papel-de="${UID}"]`), 'admin');

  // auditoria
  await page.click('[data-act=secao][data-secao=auditoria]');
  await page.waitForSelector('[data-log="1"]');

  // indicadores: números vindos da RPC e barras em CSS
  await page.click('[data-act=secao][data-secao=indicadores]');
  await page.waitForSelector('[data-ind="usuarios_total"]');
  assert.match(await page.textContent('[data-ind="usuarios_total"]'), /42/);
  assert.match(await page.textContent('[data-ind="ativos_30d"]'), /11/);
  assert.match(await page.textContent('[data-ind="denuncias_abertas"]'), /2/);
  assert.equal(await page.locator('.barra').count(), 30);
  const larg = await page.$$eval('.barra .cheio', els => els.map(e => e.style.width));
  assert.equal(parseFloat(larg[29]), 100); assert.equal(parseFloat(larg[19]), 40); assert.equal(parseFloat(larg[0]), 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('painel: banco sem a migração 0008 mostra aviso claro, sem quebrar', async () => {
  const { page, ctx, problemas } = await abrirPainel('admin', { semMigracao: true });
  await page.waitForSelector('#navAdmin');
  await irAoPainel(page);
  await page.waitForSelector('.aviso.err');
  assert.match(await page.textContent('.aviso.err'), /migração 0008/);
  assert.deepEqual(problemas, []);
  await ctx.close();
});
