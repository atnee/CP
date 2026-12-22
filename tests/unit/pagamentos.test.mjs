// Testes das Edge Functions do Asaas com fetch falso (nenhuma rede é usada).
// Os arquivos são carregados como JavaScript puro: isso também garante que não
// têm sintaxe só de TypeScript nem importações externas.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';

const PASTA = join(import.meta.dirname, '../../supabase/functions');
const carregar = async nome => {
  const src = await readFile(join(PASTA, nome, 'index.ts'), 'utf8');
  assert.doesNotMatch(src, /^\s*import\s/m, 'sem importações');
  return import('data:text/javascript;charset=utf-8,' + encodeURIComponent(src));
};
const checkout = await carregar('asaas-checkout'), webhook = await carregar('asaas-webhook');

const UID = '11111111-1111-4111-8111-111111111111', PED = '22222222-2222-4222-8222-222222222222';
const CPF = '529.982.247-25', TOKEN = 'token-do-webhook-com-mais-de-32-caracteres';
const ORIGEM = 'https://atnee.github.io';
const logs = [], real = console.error;
before(() => { console.error = (...a) => logs.push(a.join(' ')); });
after(() => { console.error = real; });

const J = (status, corpo) => new Response(corpo === undefined ? '' : JSON.stringify(corpo), { status });
const ENV = { SUPABASE_URL: 'https://banco.test', SUPABASE_SERVICE_ROLE_KEY: 'jwt-servico', ASAAS_API_KEY: 'chave-asaas' };
const CRIAR = { acao: 'criar', pedido_id: PED, ambiente: 'sandbox', email: 'a@x', cliente_ref: null, plano_nome: 'Premium', ciclo: 'mensal', valor_centavos: 2990, primeira_cobranca: '2026-12-22' };
const LINK = 'https://sandbox.asaas.com/i/abc';

/* rotas: { 'METODO caminho': resposta | função(corpo, url) | lista (uma por chamada) } */
function mundo(rotas = {}, env = {}) {
  const chamadas = [];
  const padrao = {
    'GET /auth/v1/user': () => J(200, { id: UID, email: 'a@x' }),
    'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, CRIAR),
    'POST /rest/v1/rpc/pagamento_registrar': () => J(200, { ok: true, cancelar: false }),
    'POST /rest/v1/rpc/pagamento_liberar': () => J(204),
    'POST /rest/v1/rpc/pagamento_cancelada': () => J(200, 'cancelada'),
    'GET /v3/subscriptions': () => J(200, { data: [] }),
    'GET /v3/customers': () => J(200, { data: [] }),
    'POST /v3/customers': () => J(200, { id: 'cus_1' }),
    'POST /v3/subscriptions': () => J(200, { id: 'sub_1' }),
    'GET /v3/subscriptions/sub_1/payments': () => J(200, { data: [{ id: 'pay_1', status: 'PENDING', dueDate: '2026-12-22', invoiceUrl: LINK }] }),
    ...rotas
  };
  const buscar = async (url, o = {}) => {
    const u = new URL(url), k = (o.method || 'GET') + ' ' + u.pathname;
    const corpo = o.body ? JSON.parse(o.body) : undefined;
    chamadas.push({ k, url, corpo, h: o.headers || {} });
    let r = padrao[k];
    if (Array.isArray(r)) r = r.length > 1 ? r.shift() : r[0];
    if (!r) throw new Error('rota não prevista: ' + k);
    return r(corpo, u);
  };
  const handler = checkout.criarHandler({ env: { ...ENV, ...env }, fetch: buscar, esperar: async () => {} });
  const pedir = async (corpo, h = {}) => {
    const r = await handler(new Request('https://f.test/', { method: 'POST', headers: { origin: ORIGEM, authorization: 'Bearer tok', ...h }, body: typeof corpo === 'string' ? corpo : JSON.stringify(corpo) }));
    return { status: r.status, h: r.headers, j: await r.json() };
  };
  return { chamadas, handler, pedir, fez: k => chamadas.filter(c => c.k === k) };
}
const ASSINAR = { acao: 'assinar', plano: 'premium', ciclo: 'mensal', nome: 'Pessoa de Teste', cpf: CPF };
const SEMRESPOSTA = () => { throw new TypeError('fetch failed'); };

test('CPF e CNPJ: dígitos conferidos', () => {
  const v = checkout.documentoValido;
  assert.equal(v(CPF), '52998224725');
  assert.equal(v('11.222.333/0001-81'), '11222333000181');
  assert.equal(v('12.ABC.345/01DE-35'), '12ABC34501DE35', 'CNPJ alfanumérico (exemplo da Receita)');
  for (const x of ['529.982.247-24', '111.111.111-11', '11.222.333/0001-80', '00000000000000', '123', '', null, {}]) assert.equal(v(x), '', String(x));
});

test('link de pagamento: só https de asaas.com', () => {
  const l = checkout.linkSeguro;
  assert.equal(l(LINK), LINK);
  for (const x of ['http://www.asaas.com/i/1', 'https://asaas.com.mal.com/', 'https://malasaas.com/', 'javascript:alert(1)', 'https://a@www.asaas.com/', '', null]) assert.equal(l(x), null, String(x));
});

test('assinar: cria cliente e assinatura no sandbox, registra e devolve o link', async () => {
  const m = mundo();
  const r = await m.pedir(ASSINAR);
  assert.equal(r.status, 200); assert.deepEqual(r.j, { link: LINK, ambiente: 'sandbox' });
  assert.equal(r.h.get('access-control-allow-origin'), ORIGEM);
  assert.deepEqual(m.fez('POST /rest/v1/rpc/pagamento_iniciar')[0].corpo, { p_user: UID, p_plano: 'premium', p_ciclo: 'mensal' });
  const sub = m.fez('POST /v3/subscriptions')[0];
  assert.ok(sub.url.startsWith('https://api-sandbox.asaas.com/v3/'));
  assert.equal(sub.h.access_token, 'chave-asaas'); assert.equal(sub.h['User-Agent'], 'plataforma-estudos');
  assert.deepEqual(sub.corpo, { customer: 'cus_1', billingType: 'UNDEFINED', value: 29.9, nextDueDate: '2026-12-22', cycle: 'MONTHLY', description: 'Assinatura Premium (mensal)', externalReference: PED });
  assert.deepEqual(m.fez('POST /v3/customers')[0].corpo, { name: 'Pessoa de Teste', cpfCnpj: '52998224725', email: 'a@x', externalReference: UID });
  assert.deepEqual(m.fez('POST /rest/v1/rpc/pagamento_registrar')[0].corpo, { p_pedido: PED, p_cliente_ref: 'cus_1', p_assinatura_ref: 'sub_1', p_link: LINK });
  // CPF só vai para o Asaas
  for (const c of m.chamadas) if (!c.url.includes('asaas.com')) assert.doesNotMatch(JSON.stringify(c), /52998224725|529\.982/);
});

test('assinar: acha a assinatura de uma tentativa interrompida e não cria outra', async () => {
  const m = mundo({ 'GET /v3/subscriptions': (_, u) => { assert.equal(u.searchParams.get('externalReference'), PED); return J(200, { data: [{ id: 'sub_outra', externalReference: 'x' }, { id: 'sub_1', externalReference: PED }] }); } });
  assert.equal((await m.pedir(ASSINAR)).status, 200);
  assert.equal(m.fez('POST /v3/subscriptions').length, 0);
  assert.equal(m.fez('POST /rest/v1/rpc/pagamento_registrar')[0].corpo.p_assinatura_ref, 'sub_1');
});

test('assinar: sem resposta do Asaas mantém a reserva; recusa clara libera', async () => {
  for (const r of [SEMRESPOSTA, () => J(500, {}), () => J(200, {})]) {
    const m = mundo({ 'POST /v3/subscriptions': r }), x = await m.pedir(ASSINAR);
    assert.equal(x.status, 502); assert.match(x.j.erro, /dois minutos/);
    assert.equal(m.fez('POST /rest/v1/rpc/pagamento_liberar').length, 0, 'pode ter sido criada');
  }
  const b = mundo({ 'GET /v3/subscriptions': SEMRESPOSTA });
  assert.equal((await b.pedir(ASSINAR)).status, 502);
  assert.equal(b.fez('POST /v3/subscriptions').length, 0); assert.equal(b.fez('POST /rest/v1/rpc/pagamento_liberar').length, 0);
  const m = mundo({ 'POST /v3/subscriptions': () => J(400, { errors: [{ code: 'invalid_value', description: 'segredo do asaas 52998224725' }] }) });
  const x = await m.pedir(ASSINAR);
  assert.equal(x.status, 502); assert.doesNotMatch(JSON.stringify(x.j), /segredo|invalid_value/);
  assert.equal(m.fez('POST /rest/v1/rpc/pagamento_liberar').length, 1);
});

test('assinar: CPF recusado pelo Asaas vira mensagem amigável; cadastro conhecido é atualizado', async () => {
  const m = mundo({ 'POST /v3/customers': () => J(400, { errors: [{ code: 'invalid_cpfCnpj', description: 'x' }] }) }), x = await m.pedir(ASSINAR);
  assert.equal(x.status, 400); assert.match(x.j.erro, /CPF ou CNPJ/);
  assert.equal(m.fez('POST /rest/v1/rpc/pagamento_liberar').length, 1);
  const iniciar = { 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, { ...CRIAR, cliente_ref: 'cus_9' }) };
  const n = mundo({ ...iniciar, 'PUT /v3/customers/cus_9': () => J(200, { id: 'cus_9' }) });
  assert.equal((await n.pedir(ASSINAR)).status, 200);
  assert.equal(n.fez('POST /v3/customers').length, 0); assert.equal(n.fez('POST /v3/subscriptions')[0].corpo.customer, 'cus_9');
  const o = mundo({ ...iniciar, 'PUT /v3/customers/cus_9': () => J(404, {}) });
  assert.equal((await o.pedir(ASSINAR)).status, 200);
  assert.equal(o.fez('POST /v3/subscriptions')[0].corpo.customer, 'cus_1');
});

test('assinar: reaproveita, busca link e troca a cobrança pendente', async () => {
  const a = mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, { acao: 'reaproveitar', pedido_id: PED, ambiente: 'sandbox', link: LINK }) });
  assert.equal((await a.pedir(ASSINAR)).j.link, LINK);
  assert.equal(a.chamadas.filter(c => c.url.includes('asaas.com')).length, 0);
  const b = mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, { acao: 'buscar_link', pedido_id: PED, assinatura_ref: 'sub_1', ambiente: 'sandbox' }) });
  assert.equal((await b.pedir(ASSINAR)).j.link, LINK);
  const limpar = { acao: 'limpar', pedido_id: 'velho', assinatura_ref: 'sub_v', ambiente: 'sandbox' };
  const troca = { 'POST /rest/v1/rpc/pagamento_iniciar': [() => J(200, limpar), () => J(200, CRIAR)], 'GET /v3/subscriptions/sub_v/payments': () => J(200, { data: [{ status: 'PENDING' }] }) };
  const c = mundo({ ...troca, 'DELETE /v3/subscriptions/sub_v': () => J(200, { deleted: true }) });
  assert.equal((await c.pedir(ASSINAR)).status, 200);
  const ordem = c.chamadas.map(x => x.k);
  assert.ok(ordem.indexOf('DELETE /v3/subscriptions/sub_v') < ordem.indexOf('POST /rest/v1/rpc/pagamento_cancelada'));
  assert.ok(ordem.indexOf('POST /rest/v1/rpc/pagamento_cancelada') < ordem.indexOf('POST /v3/subscriptions'));
  // não apagou: não cria outra
  const d = mundo({ ...troca, 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, limpar), 'DELETE /v3/subscriptions/sub_v': () => J(500, {}), 'GET /v3/subscriptions/sub_v': () => J(200, { id: 'sub_v', deleted: false }) });
  assert.equal((await d.pedir(ASSINAR)).status, 502);
  assert.equal(d.fez('POST /v3/subscriptions').length + d.fez('POST /rest/v1/rpc/pagamento_cancelada').length, 0);
  // a pendente acabou de ser paga
  const e = mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, limpar), 'GET /v3/subscriptions/sub_v/payments': () => J(200, { data: [{ status: 'RECEIVED' }] }) });
  assert.equal((await e.pedir(ASSINAR)).status, 409);
  // não deu para saber se foi paga: não apaga nem cria
  const f = mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, limpar), 'GET /v3/subscriptions/sub_v/payments': () => J(500, {}) });
  assert.equal((await f.pedir(ASSINAR)).status, 502);
  assert.equal(f.fez('DELETE /v3/subscriptions/sub_v').length + f.fez('POST /v3/subscriptions').length + f.fez('POST /rest/v1/rpc/pagamento_cancelada').length, 0);
  // já não existe no Asaas: segue e cria outra
  const g = mundo({ ...troca, 'GET /v3/subscriptions/sub_v/payments': () => J(404, {}), 'DELETE /v3/subscriptions/sub_v': () => J(404, {}) });
  assert.equal((await g.pedir(ASSINAR)).status, 200);
});

test('assinar: se o pedido mudou no caminho, a assinatura recém-criada é apagada', async () => {
  const m = mundo({ 'POST /rest/v1/rpc/pagamento_registrar': () => J(200, { ok: false, cancelar: true }), 'DELETE /v3/subscriptions/sub_1': () => J(200, {}) });
  assert.equal((await m.pedir(ASSINAR)).status, 409);
  assert.equal(m.fez('DELETE /v3/subscriptions/sub_1').length, 1);
});

test('produção só com ASAAS_PERMITIR_PRODUCAO=sim, e o ambiente do banco precisa bater', async () => {
  const prod = { 'POST /rest/v1/rpc/pagamento_iniciar': () => J(200, { ...CRIAR, ambiente: 'producao' }) };
  const a = mundo(prod), ra = await a.pedir(ASSINAR);
  assert.equal(ra.status, 503); assert.equal(a.chamadas.filter(c => c.url.includes('asaas.com')).length, 0);
  assert.equal(a.fez('POST /rest/v1/rpc/pagamento_liberar').length, 1);
  const b = mundo(prod, { ASAAS_PERMITIR_PRODUCAO: 'sim' });
  assert.equal((await b.pedir(ASSINAR)).status, 200);
  assert.ok(b.fez('POST /v3/subscriptions')[0].url.startsWith('https://api.asaas.com/v3/'));
  assert.equal((await mundo({}, { ASAAS_PERMITIR_PRODUCAO: 'sim' }).pedir(ASSINAR)).status, 503, 'banco em sandbox, função em produção');
});

test('cancelar: apaga no Asaas e avisa o banco; já apagada conta como cancelada', async () => {
  const info = itens => ({ 'POST /rest/v1/rpc/pagamento_cancelar_info': () => J(200, { itens }) });
  const item = { pedido_id: PED, assinatura_ref: 'sub_1', ambiente: 'sandbox' };
  for (const st of [200, 404]) {
    const m = mundo({ ...info([item]), 'DELETE /v3/subscriptions/sub_1': () => J(st, {}) });
    assert.deepEqual((await m.pedir({ acao: 'cancelar' })).j, { cancelado: true });
    assert.deepEqual(m.fez('POST /rest/v1/rpc/pagamento_cancelada')[0].corpo, { p_pedido: PED });
  }
  const f = mundo({ ...info([item]), 'DELETE /v3/subscriptions/sub_1': () => J(401, {}), 'GET /v3/subscriptions/sub_1': () => J(401, {}) });
  assert.equal((await f.pedir({ acao: 'cancelar' })).status, 502);
  assert.equal(f.fez('POST /rest/v1/rpc/pagamento_cancelada').length, 0);
  const s = mundo({ ...info([{ ...item, assinatura_ref: null }]), 'GET /v3/subscriptions': () => J(200, { data: [{ id: 'sub_1', externalReference: PED }] }), 'DELETE /v3/subscriptions/sub_1': () => J(200, {}) });
  assert.equal((await s.pedir({ acao: 'cancelar' })).status, 200);
  assert.equal((await mundo(info([])).pedir({ acao: 'cancelar' })).status, 400);
});

test('checkout: login, origem, corpo, configuração e recusas do banco', async () => {
  assert.equal((await mundo().pedir(ASSINAR, { authorization: '' })).status, 401);
  assert.equal((await mundo({ 'GET /auth/v1/user': () => J(401, {}) }).pedir(ASSINAR)).status, 401);
  const o = await mundo().pedir(ASSINAR, { origin: 'https://mal.com' });
  assert.equal(o.status, 403); assert.equal(o.h.get('access-control-allow-origin'), null);
  const p = await mundo().handler(new Request('https://f.test/', { method: 'OPTIONS', headers: { origin: ORIGEM } }));
  assert.equal(p.status, 204); assert.equal(p.headers.get('access-control-allow-origin'), ORIGEM);
  assert.equal((await mundo({}, { SITE_ORIGEM: 'https://outro.test/' }).pedir(ASSINAR, { origin: 'https://outro.test' })).status, 200);
  assert.equal((await mundo({}, { ASAAS_API_KEY: '' }).pedir(ASSINAR)).status, 503);
  assert.equal((await mundo().pedir('x{')).status, 400);
  assert.equal((await mundo().pedir('"' + 'a'.repeat(20000) + '"')).status, 413);
  assert.equal((await mundo().pedir({ acao: 'outra' })).status, 400);
  for (const x of [{ cpf: '1' }, { nome: '' }, { ciclo: 'x' }, { plano: 5 }]) assert.equal((await mundo().pedir({ ...ASSINAR, ...x })).status, 400, JSON.stringify(x));
  const r = await mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(400, { code: 'P0001', message: 'Cancele a atual antes de trocar.' }) }).pedir(ASSINAR);
  assert.equal(r.status, 400); assert.equal(r.j.erro, 'Cancele a atual antes de trocar.');
  const s = await mundo({ 'POST /rest/v1/rpc/pagamento_iniciar': () => J(400, { code: '23505', message: 'duplicate key interno' }) }).pedir(ASSINAR);
  assert.equal(s.status, 502); assert.doesNotMatch(s.j.erro, /interno/);
});

test('chave de serviço: SUPABASE_SECRET_KEYS (JSON) como alternativa, sem Bearer', async () => {
  const m = mundo({}, { SUPABASE_SERVICE_ROLE_KEY: '', SUPABASE_SECRET_KEYS: '{"default":"sb_secret_x"}' });
  assert.equal((await m.pedir(ASSINAR)).status, 200);
  const h = m.fez('POST /rest/v1/rpc/pagamento_iniciar')[0].h;
  assert.equal(h.apikey, 'sb_secret_x'); assert.equal(h.Authorization, undefined);
  const n = mundo(); await n.pedir(ASSINAR);
  assert.equal(n.fez('POST /rest/v1/rpc/pagamento_iniciar')[0].h.Authorization, 'Bearer jwt-servico');
});

/* ---------- webhook ---------- */
function gancho(resposta = () => J(200, { resultado: 'ativada' }), env = {}) {
  const chamadas = [];
  const h = webhook.criarHandler({ env: { ...ENV, ASAAS_WEBHOOK_TOKEN: TOKEN, ...env }, fetch: async (url, o) => { chamadas.push({ url, corpo: JSON.parse(o.body) }); return resposta(); } });
  const enviar = async (corpo, token = TOKEN, extra = {}) => {
    const r = await h(new Request('https://f.test/', { method: 'POST', headers: { 'asaas-access-token': token }, body: typeof corpo === 'string' ? corpo : JSON.stringify(corpo), ...extra }));
    return { status: r.status, j: await r.json() };
  };
  return { enviar, chamadas };
}
const EV = { id: 'evt_1', event: 'PAYMENT_RECEIVED', dateCreated: '2026-12-22 10:00:00', account: { id: 'z' },
  payment: { id: 'pay_1', customer: 'cus_1', subscription: 'sub_1', status: 'RECEIVED', value: 29.9, dueDate: '2026-12-22', paymentDate: '2026-12-22', invoiceUrl: LINK, externalReference: PED, description: 'Fulano', creditCard: { creditCardNumber: '8829' } } };

test('webhook: token certo grava só o necessário e responde 200', async () => {
  const g = gancho(), r = await g.enviar(EV);
  assert.equal(r.status, 200); assert.deepEqual(r.j, { received: true });
  assert.equal(g.chamadas[0].url, 'https://banco.test/rest/v1/rpc/pagamento_webhook');
  assert.deepEqual(g.chamadas[0].corpo, { p_ambiente: 'sandbox', p_evento: { id: 'evt_1', event: 'PAYMENT_RECEIVED',
    payment: { id: 'pay_1', subscription: 'sub_1', externalReference: PED, status: 'RECEIVED', value: 29.9, dueDate: '2026-12-22', paymentDate: '2026-12-22', invoiceUrl: LINK } } });
  const p = gancho(undefined, { ASAAS_PERMITIR_PRODUCAO: 'sim' }); await p.enviar(EV);
  assert.equal(p.chamadas[0].corpo.p_ambiente, 'producao');
});

test('webhook: token errado 401, sem token configurado 503, corpo grande 413, banco com erro 500', async () => {
  const g = gancho();
  assert.equal((await g.enviar(EV, 'errado')).status, 401);
  assert.equal((await g.enviar(EV, '')).status, 401);
  assert.equal((await g.enviar('x{')).status, 400);
  assert.equal((await g.enviar(' '.repeat(300000))).status, 413);
  assert.equal((await g.enviar({ event: 'X' })).status, 200);
  assert.equal(g.chamadas.length, 0, 'nada disso chega ao banco');
  assert.equal((await gancho(undefined, { ASAAS_WEBHOOK_TOKEN: '' }).enviar(EV, '')).status, 503);
  assert.equal((await gancho(undefined, { ASAAS_WEBHOOK_TOKEN: 'curto' }).enviar(EV, 'curto')).status, 503);
  assert.equal((await gancho(() => J(500, {})).enviar(EV)).status, 500);
  assert.equal((await gancho(SEMRESPOSTA).enviar(EV)).status, 500);
});

test('nenhum log contém CPF, nome, e-mail, chave ou descrição do Asaas', () => {
  assert.ok(logs.length > 0);
  assert.doesNotMatch(logs.join('\n'), /52998224725|529\.982|Pessoa de Teste|a@x|chave-asaas|jwt-servico|segredo/);
});
