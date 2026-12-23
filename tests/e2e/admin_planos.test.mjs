// Testes E2E da aba "Planos e cobrança" do painel (Sprint 4): só admin vê;
// edita preços (reais → centavos) e limites, valida antes de enviar, liga a
// cobrança só com confirmação forte, concede cortesia e avisa quando o banco
// não tem a migração 0009. O Supabase simulado repete as regras das RPCs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { env, abrir, esperar, UID } from './_infra.mjs';

const ALUNA = '22222222-2222-2222-2222-222222222222';
const SO_ADMIN = ['admin_planos', 'admin_salvar_plano', 'admin_conceder_plano', 'admin_definir_configuracao', 'admin_assinaturas_usuario', 'admin_usuarios'];
const LIM_NUM = ['questoes_por_dia', 'cadernos', 'simulados_por_mes', 'ia_mensagens_por_dia'];

function novoEstado(papel, extra = {}) {
  return {
    papel, cobranca: false,
    planos: [
      { id: 'gratis', nome: 'Grátis', descricao: 'Para conhecer a plataforma.', preco_mensal_centavos: null, preco_anual_centavos: null, ativo: true, ordem: 1,
        limites: { questoes_por_dia: 30, cadernos: 0, simulados_por_mes: 1, ia_mensagens_por_dia: 0, filtros_avancados: false, estatisticas_avancadas: false },
        recursos: ['30 questões por dia', '1 simulado por mês'], assinaturas_vigentes: 0 },
      { id: 'premium', nome: 'Premium', descricao: 'Questões ilimitadas.', preco_mensal_centavos: null, preco_anual_centavos: null, ativo: true, ordem: 2,
        limites: { questoes_por_dia: null, cadernos: null, simulados_por_mes: null, ia_mensagens_por_dia: 0, filtros_avancados: true, estatisticas_avancadas: true },
        recursos: ['Questões ilimitadas'], assinaturas_vigentes: 0 }
    ],
    usuarios: [
      { user_id: UID, email: 'teste@exemplo.com', papel, criado_em: '2026-11-01T10:00:00Z', tentativas: 1, questoes_respondidas: 1 },
      { user_id: ALUNA, email: 'aluna@exemplo.com', papel: 'estudante', criado_em: '2026-12-10T10:00:00Z', tentativas: 0, questoes_respondidas: 0 }
    ],
    assinaturas: [], salvos: [], configs: [], concessoes: [], restAssinaturas: 0,
    ...extra
  };
}
const erro = (json, route, code, message, status = 400) => json(route, status, { code, message });

function extras(st) {
  return async ({ route, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel, versao_termos: '2026-12-18-rascunho', aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    if (p === '/rest/v1/assinaturas' && m === 'GET') {   // leitura direta (fallback sem a 0010)
      st.restAssinaturas++;
      if (st.sem0009) return json(route, 404, { code: '42P01', message: 'relation "public.assinaturas" does not exist' });
      return json(route, 200, st.assinaturas.filter(a => a.user_id === ALUNA).map(({ user_id, ...a }) => a));
    }
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice('/rest/v1/rpc/'.length) : '';
    if (!rpc) return undefined;
    const falta = (st.sem0009 && ['admin_planos', 'admin_salvar_plano', 'admin_conceder_plano', 'admin_definir_configuracao', 'configuracoes_publicas', 'admin_assinaturas_usuario'].includes(rpc))
      || (st.sem0010 && rpc === 'admin_assinaturas_usuario');
    if (falta) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
    if (rpc === 'configuracoes_publicas') return json(route, 200, { cobranca_ativa: st.cobranca });
    if (!SO_ADMIN.includes(rpc)) return undefined;
    if (st.papel !== 'admin') return erro(json, route, '42501', 'Só administradores.', 403);
    if (rpc === 'admin_planos') return json(route, 200, st.planos);
    if (rpc === 'admin_usuarios') return json(route, 200, { itens: st.usuarios.filter(u => u.email.includes((body.p_busca || '').toLowerCase())), proximo: null });
    if (rpc === 'admin_salvar_plano') {
      st.salvos.push(body);
      if (st.erroSalvar) return erro(json, route, '22023', st.erroSalvar);
      const pl = st.planos.find(x => x.id === body.p_id);
      Object.assign(pl, { nome: body.p_nome, preco_mensal_centavos: body.p_preco_mensal_centavos, preco_anual_centavos: body.p_preco_anual_centavos,
        limites: { ...pl.limites, ...(body.p_limites || {}) }, recursos: body.p_recursos ?? pl.recursos, ativo: body.p_ativo ?? pl.ativo, ordem: body.p_ordem ?? pl.ordem });
      if (body.p_descricao) pl.descricao = body.p_descricao;
      const { assinaturas_vigentes, ...semContagem } = pl;
      return json(route, 200, semContagem);
    }
    if (rpc === 'admin_definir_configuracao') {
      st.configs.push(body);
      if (body.p_chave === 'cobranca_ativa' && typeof body.p_valor !== 'boolean') return erro(json, route, '22023', 'cobranca_ativa deve ser true ou false.');
      st.cobranca = body.p_valor;
      return json(route, 200, { chave: body.p_chave, valor: body.p_valor, publica: true });
    }
    if (rpc === 'admin_conceder_plano') {
      st.concessoes.push(body);
      if (body.p_fim && new Date(body.p_fim) <= new Date()) return erro(json, route, '22023', 'A data de fim precisa estar no futuro.');
      for (const a of st.assinaturas) if (a.user_id === body.p_user && a.status === 'ativa') a.status = 'cancelada', a.vigente = false;
      if (body.p_plano !== 'gratis') {
        st.assinaturas.unshift({ id: st.assinaturas.length + 1, user_id: body.p_user, plano_id: body.p_plano, status: 'ativa', origem: body.p_origem,
          inicio: new Date().toISOString(), fim: body.p_fim, observacao: body.p_observacao, criado_em: new Date().toISOString(), vigente: true });
        st.planos.find(x => x.id === body.p_plano).assinaturas_vigentes++;
      }
      return json(route, 200, { usuario: body.p_user, plano: body.p_plano, assinatura: st.assinaturas.length, fim: body.p_fim, anterior: null });
    }
    if (rpc === 'admin_assinaturas_usuario') {
      const lista = st.assinaturas.filter(a => a.user_id === body.p_user).map(({ user_id, ...a }) => ({ ...a, plano_nome: st.planos.find(x => x.id === a.plano_id).nome, concedido_por_email: 'teste@exemplo.com' }));
      const v = lista.find(a => a.vigente);
      return json(route, 200, { usuario: { id: body.p_user }, equipe_sem_limite: false, assinaturas: lista,
        vigente: v ? { plano: v.plano_id, nome: v.plano_nome, status: v.status, origem: v.origem, fim: v.fim } : { plano: 'gratis', nome: 'Grátis', limites: {}, status: null, origem: null, fim: null } });
    }
  };
}

async function abrirAba(papel, extra) {
  const st = novoEstado(papel, extra);
  const r = await abrir({ extras: [extras(st)] });
  await r.page.waitForSelector('#navAdmin');
  await r.page.goto(env.base + 'admin.html#planos');
  await r.page.waitForSelector('[role=tab]');
  return { ...r, st };
}
const rpcs = (fake, nome) => fake.db.chamadas.filter(c => c.p === '/rest/v1/rpc/' + nome);
const abas = page => page.$$eval('[role=tab]', els => els.map(e => e.textContent.trim()));

test('planos: admin edita preço e limites de um plano (reais → centavos, sem preço inventado)', async () => {
  const { page, ctx, st, problemas } = await abrirAba('admin');
  assert.deepEqual(await abas(page), ['Denúncias', 'Usuários e papéis', 'Auditoria', 'Indicadores', 'Planos e cobrança', 'Assinaturas', 'Figuras', 'Taxonomia', 'Questões', 'Erros']);
  await page.waitForSelector('#plano-premium');
  assert.equal(await page.getAttribute('#aba-planos', 'aria-selected'), 'true');
  // preço nulo aparece como "não definido" e o campo vem vazio
  assert.match(await page.textContent('#plano-premium [data-precos]'), /Mensal: não definido · Anual: não definido/);
  assert.equal(await page.inputValue('#pl-premium-mensal'), '');
  assert.equal(await page.inputValue('#pl-premium-anual'), '');
  assert.equal(await page.inputValue('#pl-premium-questoes_por_dia'), '');      // null = sem limite
  assert.equal(await page.inputValue('#pl-gratis-questoes_por_dia'), '30');
  assert.equal(await page.isChecked('#pl-premium-filtros_avancados'), true);
  assert.equal(await page.isDisabled('#pl-gratis-ativo'), true);

  await page.fill('#pl-premium-mensal', '29,90');
  await page.fill('#pl-premium-anual', '1.299,9');
  await page.fill('#pl-premium-ia_mensagens_por_dia', '10');
  await page.fill('#pl-premium-cadernos', '50');
  await page.uncheck('#pl-premium-estatisticas_avancadas');
  await page.fill('#pl-premium-recursos', 'Questões ilimitadas\n\n  10 mensagens de IA por dia  \n');
  // edição em andamento em outro plano não pode ser apagada ao salvar este
  await page.fill('#pl-gratis-nome', 'Grátis (rascunho)');
  await page.click('#plano-premium button[type=submit]');
  await esperar(() => st.salvos.length === 1);
  assert.deepEqual(st.salvos[0], {
    p_id: 'premium', p_nome: 'Premium', p_descricao: 'Questões ilimitadas.',
    p_preco_mensal_centavos: 2990, p_preco_anual_centavos: 129990,
    p_limites: { questoes_por_dia: null, cadernos: 50, simulados_por_mes: null, ia_mensagens_por_dia: 10, filtros_avancados: true, estatisticas_avancadas: false },
    p_ativo: true, p_recursos: ['Questões ilimitadas', '10 mensagens de IA por dia'], p_ordem: 2
  });
  await page.waitForFunction(() => /R\$\s*29,90/.test(document.querySelector('#plano-premium [data-precos]').textContent));
  assert.match(await page.textContent('#plano-premium [data-precos]'), /Anual: R\$\s*1\.299,90/);
  assert.equal(await page.inputValue('#pl-premium-mensal'), '29,90');
  assert.match(await page.textContent('#plano-premium [data-salvo]'), /Salvo/);
  await page.waitForSelector('.toast.ok');
  assert.equal(await page.inputValue('#pl-gratis-nome'), 'Grátis (rascunho)');
  // apagar o preço volta a "não definido" (null)
  await page.fill('#pl-premium-mensal', '');
  await page.click('#plano-premium button[type=submit]');
  await esperar(() => st.salvos.length === 2);
  assert.equal(st.salvos[1].p_preco_mensal_centavos, null);
  await page.waitForFunction(() => /Mensal: não definido/.test(document.querySelector('#plano-premium [data-precos]').textContent));
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: erros de validação aparecem no formulário e nada é enviado; erro do banco também aparece', async () => {
  const { page, ctx, st, problemas } = await abrirAba('admin');
  await page.waitForSelector('#plano-gratis');
  const erroTxt = () => page.textContent('#plano-gratis [data-erro]');

  await page.fill('#pl-gratis-mensal', '12,345');
  await page.click('#plano-gratis button[type=submit]');
  await page.waitForSelector('#plano-gratis [data-erro]:not([hidden])');
  assert.match(await erroTxt(), /Preço mensal inválido.*29,90/);
  assert.equal(await page.getAttribute('#pl-gratis-mensal', 'aria-invalid'), 'true');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'pl-gratis-mensal');
  assert.equal(await page.getAttribute('#plano-gratis [data-erro]', 'role'), 'alert');

  await page.fill('#pl-gratis-mensal', '9,90');
  await page.fill('#pl-gratis-questoes_por_dia', '2.5');
  await page.click('#plano-gratis button[type=submit]');
  await page.waitForFunction(() => /Questões por dia/.test(document.querySelector('#plano-gratis [data-erro]').textContent));
  assert.match(await erroTxt(), /inteiro de 0 a 1\.000\.000, ou vazio para sem limite/);
  assert.equal(await page.getAttribute('#pl-gratis-mensal', 'aria-invalid'), null);

  await page.fill('#pl-gratis-questoes_por_dia', '20');
  await page.fill('#pl-gratis-nome', '   ');
  await page.click('#plano-gratis button[type=submit]');
  await page.waitForFunction(() => /Nome do plano obrigatório/.test(document.querySelector('#plano-gratis [data-erro]').textContent));
  assert.equal(st.salvos.length, 0, 'formulário inválido chamou a RPC');

  // erro devolvido pelo banco (22023) aparece no mesmo lugar
  st.erroSalvar = 'Preço inválido (em centavos, 0 ou mais).';
  await page.fill('#pl-gratis-nome', 'Grátis');
  await page.click('#plano-gratis button[type=submit]');
  await esperar(() => st.salvos.length === 1);
  await page.waitForFunction(() => /Preço inválido \(em centavos/.test(document.querySelector('#plano-gratis [data-erro]').textContent));
  assert.equal(await page.isDisabled('#plano-gratis button[type=submit]'), false);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: ligar a cobrança exige confirmação forte e chama admin_definir_configuracao', async () => {
  const { page, ctx, fake, st, problemas } = await abrirAba('admin');
  await page.waitForSelector('#cobSwitch:not([disabled])');
  assert.match(await page.textContent('#cobEstado'), /Cobrança DESLIGADA/);
  assert.equal(await page.getAttribute('#cobSwitch', 'aria-checked'), 'false');

  // cancelar não muda nada
  await page.click('#cobSwitch');
  await page.waitForSelector('[role=dialog]');
  const texto = await page.textContent('[role=dialog]');
  assert.match(texto, /IMEDIATAMENTE para todas as contas que não são da equipe/);
  assert.match(texto, /30 questões por dia/);
  assert.equal(await page.isDisabled('[data-dlg=sim]'), true);
  await page.keyboard.press('Escape');
  await page.waitForSelector('[role=dialog]', { state: 'detached' });
  assert.equal(st.configs.length, 0);
  assert.equal(await page.evaluate(() => document.activeElement.id), 'cobSwitch');

  // palavra errada mantém o botão travado; a certa libera
  await page.click('#cobSwitch');
  await page.fill('#dlgDigitar', 'ativa');
  assert.equal(await page.isDisabled('[data-dlg=sim]'), true);
  await page.fill('#dlgDigitar', 'ATIVAR');
  assert.equal(await page.isDisabled('[data-dlg=sim]'), false);
  await page.click('[data-dlg=sim]');
  await esperar(() => st.configs.length === 1);
  assert.deepEqual(st.configs[0], { p_chave: 'cobranca_ativa', p_valor: true });
  await page.waitForFunction(() => /Cobrança LIGADA/.test(document.querySelector('#cobEstado').textContent));
  assert.equal(await page.getAttribute('#cobSwitch', 'aria-checked'), 'true');
  await page.waitForSelector('.toast.ok');

  // desligar também confirma (sem digitar)
  await page.click('#cobSwitch');
  await page.waitForSelector('[role=dialog]');
  assert.equal(await page.locator('#dlgDigitar').count(), 0);
  await page.click('[data-dlg=sim]');
  await esperar(() => st.configs.length === 2);
  assert.deepEqual(st.configs[1], { p_chave: 'cobranca_ativa', p_valor: false });
  await page.waitForFunction(() => /Cobrança DESLIGADA/.test(document.querySelector('#cobEstado').textContent));
  assert.ok(rpcs(fake, 'configuracoes_publicas').length >= 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: concede cortesia a uma conta e mostra a assinatura vigente', async () => {
  const { page, ctx, fake, st, problemas } = await abrirAba('admin');
  await page.waitForSelector('#plaBusca');
  await page.fill('#plaBusca', 'aluna');
  await page.click('form[data-form=pla-busca] button[type=submit]');
  await page.waitForSelector(`[data-act=pla-sel][data-uid="${ALUNA}"]`);
  assert.equal(rpcs(fake, 'admin_usuarios').at(-1).body.p_busca, 'aluna');
  await page.click(`[data-act=pla-sel][data-uid="${ALUNA}"]`);
  await page.waitForSelector('#plaAtual[data-vigente="gratis"]');
  assert.match(await page.textContent('#plaAtual'), /Plano vigente:\s*Grátis \(sem assinatura vigente\)/);
  assert.match(await page.textContent('#plaAtual'), /Beta/);
  assert.equal(await page.getAttribute(`[data-act=pla-sel][data-uid="${ALUNA}"]`, 'aria-pressed'), 'true');

  // validações locais
  await page.click('form[data-form=conceder] button[type=submit]');
  await page.waitForFunction(() => /Escolha o plano/.test(document.querySelector('#conErro').textContent));
  await page.selectOption('#conPlano', 'premium');
  await page.fill('#conFim', '2020-01-01');
  await page.click('form[data-form=conceder] button[type=submit]');
  await page.waitForFunction(() => /precisa estar no futuro/.test(document.querySelector('#conErro').textContent));
  assert.equal(st.concessoes.length, 0);

  await page.fill('#conFim', '2099-12-31');
  await page.selectOption('#conOrigem', 'cortesia');
  await page.fill('#conObs', 'Parceria com cursinho');
  await page.click('form[data-form=conceder] button[type=submit]');
  await page.waitForSelector('[role=dialog]');
  assert.match(await page.textContent('[role=dialog]'), /aluna@exemplo\.com recebe o plano Premium \(cortesia\), válido até 31\/12\/2099/);
  await page.click('[data-dlg=sim]');
  await esperar(() => st.concessoes.length === 1);
  const c = st.concessoes[0];
  assert.equal(c.p_user, ALUNA); assert.equal(c.p_plano, 'premium'); assert.equal(c.p_origem, 'cortesia'); assert.equal(c.p_observacao, 'Parceria com cursinho');
  assert.equal(new Date(c.p_fim).getFullYear(), 2099);
  await page.waitForSelector('#plaAtual[data-vigente="premium"]');
  assert.match(await page.textContent('#plaAtual'), /Plano vigente:\s*Premium · Cortesia · até 31\/12\/2099/);
  assert.match(await page.textContent('#plaAtual'), /Parceria com cursinho/);
  await page.waitForFunction(() => /^1 assinatura/.test(document.querySelector('[data-vigentes="premium"]').textContent));
  await page.waitForSelector('.toast.ok');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: sem a migração 0010, a assinatura da conta vem da tabela (RLS de admin)', async () => {
  const { page, ctx, st, problemas } = await abrirAba('admin', { sem0010: true });
  st.assinaturas.push({ id: 9, user_id: ALUNA, plano_id: 'premium', status: 'ativa', origem: 'manual', inicio: '2026-12-01T00:00:00Z', fim: null, observacao: null, criado_em: '2026-12-01T00:00:00Z' });
  await page.waitForSelector('#plaBusca');
  await page.fill('#plaBusca', 'aluna');
  await page.click('form[data-form=pla-busca] button[type=submit]');
  await page.click(`[data-act=pla-sel][data-uid="${ALUNA}"]`);
  await page.waitForSelector('#plaAtual[data-vigente="premium"]');
  assert.match(await page.textContent('#plaAtual'), /Premium · Manual · sem data de fim/);
  assert.equal(st.restAssinaturas, 1);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('planos: moderador, editor e suporte não veem a aba nem chamam as RPCs de planos', async () => {
  for (const papel of ['moderador', 'editor', 'suporte']) {
    const { page, ctx, fake, problemas } = await abrirAba(papel);
    const lista = await abas(page);
    assert.ok(!lista.includes('Planos e cobrança'), papel + ' vê a aba de planos');
    assert.equal(await page.locator('#aba-planos').count(), 0);
    await page.waitForTimeout(200);
    for (const n of ['admin_planos', 'admin_definir_configuracao', 'admin_salvar_plano', 'admin_conceder_plano']) assert.equal(rpcs(fake, n).length, 0, papel + ' chamou ' + n);
    assert.deepEqual(problemas, []);
    await ctx.close();
  }
});

test('planos: banco sem a migração 0009 mostra aviso claro e não quebra as outras abas', async () => {
  const { page, ctx, problemas } = await abrirAba('admin', { sem0009: true });
  await page.waitForSelector('#plaSemMigracao');
  assert.match(await page.textContent('#plaSemMigracao'), /migração 0009 \(planos e cobrança\)/);
  assert.equal(await page.locator('#cobSwitch').count(), 0);
  assert.equal(await page.locator('form[data-form=plano]').count(), 0);
  await page.click('[data-act=secao][data-secao=usuarios]');
  await page.waitForSelector('#usrBusca');
  assert.deepEqual(problemas, []);
  await ctx.close();
});
