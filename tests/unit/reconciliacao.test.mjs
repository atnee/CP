// Testes da Edge Function asaas-reconciliar com fetch falso (nenhuma rede é usada).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';

const src = await readFile(join(import.meta.dirname, '../../supabase/functions/asaas-reconciliar/index.ts'), 'utf8');
assert.doesNotMatch(src, /^\s*import\s/m, 'sem importações');
const { criarHandler } = await import('data:text/javascript;charset=utf-8,' + encodeURIComponent(src));

const UID = '11111111-1111-4111-8111-111111111111', ORIGEM = 'https://atnee.github.io';
const TOKEN = 'token-do-agendamento-com-mais-de-32-letras';
const ENV = { SUPABASE_URL: 'https://banco.test', SUPABASE_SERVICE_ROLE_KEY: 'jwt-servico', ASAAS_API_KEY: 'chave-asaas', RECONCILIAR_TOKEN: TOKEN };
const logs = [], real = console.error;
before(() => { console.error = (...a) => logs.push(a.join(' ')); });
after(() => { console.error = real; });
const J = (status, corpo) => new Response(corpo === undefined ? '' : JSON.stringify(corpo), { status });
const lista = (data, mais = {}) => J(200, { object: 'list', hasMore: false, totalCount: data.length, limit: 100, offset: 0, data, ...mais });
const sub = (id, x = {}) => ({ id, status: 'ACTIVE', deleted: false, customer: 'cus_segredo', description: 'Fulano', ...x });
const pay = (id, s, x = {}) => ({ id, subscription: s, status: 'RECEIVED', deleted: false, value: 29.9, dueDate: '2026-12-22', paymentDate: '2026-12-22', customer: 'cus_segredo', description: 'Fulano', creditCard: { creditCardNumber: '8829' }, ...x });
const item = (n, x = {}) => ({ pedido_id: 'ped-' + n, assinatura_ref: 'sub_' + n, abertas: [], ...x });
const SEMRESPOSTA = () => { throw new TypeError('fetch failed'); };

function mundo({ itens = [item(1)], rotas = {}, env = {}, agora } = {}) {
  const chamadas = [];
  const padrao = {
    'GET /auth/v1/user': () => J(200, { id: UID }),
    'POST /rest/v1/rpc/reconciliacao_iniciar': () => J(200, { acao: 'rodar', execucao: 7, restantes: 0, itens }),
    'POST /rest/v1/rpc/reconciliacao_aplicar': () => J(200, { resultado: 'ok' }),
    'POST /rest/v1/rpc/reconciliacao_encerrar': c => J(200, { execucao: 7, status: c.p_status, motivo: c.p_motivo }),
    'GET /v3/payments': (_, u) => lista([pay('pay_' + u.searchParams.get('subscription'), u.searchParams.get('subscription'))]),
    ...rotas
  };
  const buscar = async (url, o = {}) => {
    const u = new URL(url), k = (o.method || 'GET') + ' ' + u.pathname, corpo = o.body ? JSON.parse(o.body) : undefined;
    chamadas.push({ k, u, corpo, h: o.headers || {} });
    const r = padrao[k] || (/^GET \/v3\/subscriptions\/sub_/.test(k) ? () => J(200, sub(k.split('/').pop())) : null);
    if (!r) throw new Error('rota não prevista: ' + k);
    return r(corpo, u);
  };
  const handler = criarHandler({ env: { ...ENV, ...env }, fetch: buscar, ...(agora ? { agora } : {}) });
  const pedir = async (h = { 'x-reconciliar-token': TOKEN }, metodo = 'POST') => {
    const r = await handler(new Request('https://f.test/', { method: metodo, headers: h }));
    return { status: r.status, h: r.headers, j: await r.json().catch(() => null) };
  };
  const fez = k => chamadas.filter(c => c.k === k);
  return { chamadas, handler, pedir, fez, aplicou: () => fez('POST /rest/v1/rpc/reconciliacao_aplicar').map(c => c.corpo), fechou: () => fez('POST /rest/v1/rpc/reconciliacao_encerrar').map(c => c.corpo), asaas: () => chamadas.filter(c => c.u.hostname.includes('asaas')) };
}

test('agendamento: token certo confere, só lê o Asaas e manda só o necessário ao banco', async () => {
  const m = mundo(), r = await m.pedir();
  assert.equal(r.status, 200); assert.deepEqual(r.j, { execucao: 7, status: 'concluida', motivo: null });
  assert.deepEqual(m.fez('POST /rest/v1/rpc/reconciliacao_iniciar')[0].corpo, { p_ambiente: 'sandbox', p_origem: 'cron', p_user: null, p_limite: 200 });
  assert.deepEqual(m.aplicou(), [{ p_execucao: 7, p_pedido: 'ped-1', p_situacao: 'lida', p_dados: { assinatura: { id: 'sub_1', status: 'ACTIVE', deleted: false },
    cobrancas: [{ id: 'pay_sub_1', status: 'RECEIVED', deleted: false, value: 29.9, dueDate: '2026-12-22', paymentDate: '2026-12-22' }] } }]);
  assert.ok(m.asaas().every(c => c.k.startsWith('GET ') && c.u.origin === 'https://api-sandbox.asaas.com' && c.h.access_token === 'chave-asaas' && c.corpo === undefined));
  assert.equal(m.fez('GET /auth/v1/user').length, 0);
});

test('quem pode chamar: token errado, curto ou ausente; login; papel conferido no banco; origem', async () => {
  for (const [h, env, st] of [[{ 'x-reconciliar-token': 'errado' }, {}, 401], [{ 'x-reconciliar-token': '' }, {}, 401],
    [{ 'x-reconciliar-token': '' }, { RECONCILIAR_TOKEN: '' }, 503], [{ 'x-reconciliar-token': 'curto' }, { RECONCILIAR_TOKEN: 'curto' }, 503],
    [{}, {}, 401], [{ 'x-reconciliar-token': 'errado', authorization: 'Bearer tok' }, {}, 401], [{ 'x-reconciliar-token': TOKEN }, { ASAAS_API_KEY: '' }, 503],
    [{ origin: 'https://mal.com', 'x-reconciliar-token': TOKEN }, {}, 403]]) {
    const m = mundo({ env }), r = await m.pedir(h);
    assert.equal(r.status, st, JSON.stringify(h)); assert.equal(m.chamadas.length, 0, 'nem o banco é chamado');
  }
  const m = mundo(), r = await m.pedir({ origin: ORIGEM, authorization: 'Bearer tok' });
  assert.equal(r.status, 200); assert.equal(r.h.get('access-control-allow-origin'), ORIGEM);
  assert.deepEqual([m.fez('POST /rest/v1/rpc/reconciliacao_iniciar')[0].corpo].map(c => [c.p_origem, c.p_user]), [['admin', UID]]);
  assert.equal((await mundo({ rotas: { 'GET /auth/v1/user': () => J(401, {}) } }).pedir({ authorization: 'Bearer x' })).status, 401);
  const n = mundo({ rotas: { 'POST /rest/v1/rpc/reconciliacao_iniciar': () => J(403, { code: '42501', message: 'Só administradores.' }) } });
  assert.deepEqual([(await n.pedir({ authorization: 'Bearer tok' })).status, n.asaas().length], [403, 0]);
  const p = await mundo().handler(new Request('https://f.test/', { method: 'OPTIONS', headers: { origin: ORIGEM } }));
  assert.equal(p.status, 204); assert.equal((await mundo().pedir({}, 'GET')).status, 405);
});

test('banco: sem a 0021, em andamento e ambiente trocado não chegam ao Asaas; produção só com a chave própria', async () => {
  for (const [resp, st, re] of [[() => J(404, { code: 'PGRST202', message: 'x' }), 503, /0021/], [() => J(200, { acao: 'em_andamento' }), 409, /andamento/], [() => J(400, { code: 'P0001', message: 'O ambiente da função não é o mesmo.' }), 409, /ambiente/], [() => J(500, { code: 'XX000', message: 'interno' }), 502, /instantes/]]) {
    const m = mundo({ rotas: { 'POST /rest/v1/rpc/reconciliacao_iniciar': resp } }), r = await m.pedir();
    assert.equal(r.status, st); assert.match(r.j.erro, re); assert.equal(m.asaas().length, 0);
  }
  const p = mundo({ env: { ASAAS_PERMITIR_PRODUCAO: 'sim' } }); await p.pedir();
  assert.equal(p.fez('POST /rest/v1/rpc/reconciliacao_iniciar')[0].corpo.p_ambiente, 'producao');
  assert.ok(p.asaas().every(c => c.u.origin === 'https://api.asaas.com'));
});

test('paginação: junta todas as páginas; incompleta ou estranha vira erro, nunca "sem pagamento"', async () => {
  const pag = f => ({ 'GET /v3/payments': (_, u) => f(+u.searchParams.get('offset')) });
  const m = mundo({ rotas: pag(o => o === 0 ? lista([pay('a', 'sub_1')], { hasMore: true, totalCount: 2 }) : lista([pay('b', 'sub_1')], { totalCount: 2 })) });
  await m.pedir();
  assert.deepEqual(m.aplicou()[0].p_dados.cobrancas.map(c => c.id), ['a', 'b']);
  assert.deepEqual(m.fez('GET /v3/payments').map(c => [c.u.searchParams.get('limit'), c.u.searchParams.get('offset')]), [['100', '0'], ['100', '100']]);
  const ruins = {
    'sempre tem mais': o => lista([pay('p' + o, 'sub_1')], { hasMore: true, totalCount: 9999 }), 'tem mais, mas vazia': () => lista([], { hasMore: true }),
    'segunda página falha': o => o === 0 ? lista([pay('a', 'sub_1')], { hasMore: true }) : J(500, {}), 'total maior': () => lista([pay('a', 'sub_1')], { totalCount: 3 }),
    'sem hasMore': () => J(200, { data: [] }), 'sem data': () => J(200, { hasMore: false }), 'não é JSON': () => new Response('<html>', { status: 200 }), 'corpo null': () => J(200, null),
    'cobrança de outra assinatura': () => lista([pay('a', 'sub_9')]), 'sem id': () => lista([{ subscription: 'sub_1' }]), 'lista 404': () => J(404, {}), 'erro 500': () => J(500, {}), 'sem resposta': SEMRESPOSTA, 'erro 400': () => J(400, {})
  };
  for (const [nome, f] of Object.entries(ruins)) {
    const x = mundo({ rotas: pag(f) }), r = await x.pedir();
    assert.equal(r.status, 200, nome); assert.deepEqual(x.aplicou().map(a => a.p_situacao), ['erro'], nome); assert.equal(x.fechou()[0].p_status, 'concluida', nome);
  }
});

test('assinatura: 404 é "não encontrada"; o resto estranho é erro; removida vai com deleted', async () => {
  const caso = async f => { const m = mundo({ rotas: { 'GET /v3/subscriptions/sub_1': f } }); await m.pedir(); return m.aplicou()[0]; };
  assert.equal((await caso(() => J(404, {}))).p_situacao, 'nao_encontrada');
  for (const f of [SEMRESPOSTA, () => J(503, {}), () => J(200, {}), () => J(200, sub('sub_2')), () => J(200, sub('sub_1', { status: 'NOVO' })), () => J(200, []), () => J(204)]) assert.equal((await caso(f)).p_situacao, 'erro');
  const d = await caso(() => J(200, sub('sub_1', { status: 'INACTIVE', deleted: true })));
  assert.deepEqual([d.p_situacao, d.p_dados.assinatura], ['lida', { id: 'sub_1', status: 'INACTIVE', deleted: true }]);
});

test('sem assinatura registrada: procura pela referência do pedido', async () => {
  const caso = async (data, mais) => { const m = mundo({ itens: [item(1, { assinatura_ref: null })], rotas: { 'GET /v3/subscriptions': (_, u) => { assert.equal(u.searchParams.get('externalReference'), 'ped-1'); return lista(data, mais); } } }); await m.pedir(); return m.aplicou()[0]; };
  const s = (id, x) => sub(id, { externalReference: 'ped-1', ...x });
  assert.equal((await caso([s('sub_5')])).p_dados.assinatura.id, 'sub_5');
  assert.equal((await caso([])).p_situacao, 'sem_assinatura');
  assert.equal((await caso([s('sub_5', { deleted: true })])).p_situacao, 'sem_assinatura');
  assert.equal((await caso([s('sub_5'), s('sub_6')])).p_situacao, 'duplicada');
  assert.equal((await caso([s('sub_5', { externalReference: 'outro' })])).p_situacao, 'erro', 'filtro ignorado pelo Asaas');
  assert.equal((await caso([], { hasMore: true })).p_situacao, 'erro');
});

test('cobrança aberta aqui e fora da lista é consultada uma a uma', async () => {
  const m = mundo({ itens: [item(1, { abertas: ['pay_sub_1', 'pay_x', 'pay_y'] })], rotas: { 'GET /v3/payments/pay_x': () => J(200, pay('pay_x', 'sub_1', { status: 'PENDING', deleted: true })), 'GET /v3/payments/pay_y': () => J(404, {}) } });
  await m.pedir();
  const c = m.aplicou()[0].p_dados.cobrancas;
  assert.equal(c.length, 3); assert.equal(c[1].deleted, true); assert.deepEqual(c[2], { id: 'pay_y', ausente: true });
  const n = mundo({ itens: [item(1, { abertas: ['pay_x'] })], rotas: { 'GET /v3/payments/pay_x': () => J(500, {}) } });
  await n.pedir(); assert.equal(n.aplicou()[0].p_situacao, 'erro');
});

test('chave recusada, limite e Asaas fora do ar param a execução sem gravar nada como cancelado', async () => {
  const itens = Array.from({ length: 30 }, (_, i) => item(i + 1));
  for (const [f, motivo] of [[() => J(401, {}), 'chave_recusada'], [() => J(403, {}), 'chave_recusada'], [() => J(429, {}), 'limite_do_asaas'], [SEMRESPOSTA, 'asaas_fora_do_ar'], [() => J(500, {}), 'asaas_fora_do_ar']]) {
    const m = mundo({ itens, rotas: Object.fromEntries(itens.map(i => ['GET /v3/subscriptions/' + i.assinatura_ref, f])) }), r = await m.pedir();
    assert.equal(r.j.status, 'falhou'); assert.equal(r.j.motivo, motivo);
    assert.ok(m.aplicou().every(a => a.p_situacao === 'erro')); assert.ok(m.asaas().length <= 10, 'não insiste: ' + m.asaas().length);
  }
});

test('lote: um erro não atrapalha os outros; cada pedido é gravado uma vez', async () => {
  const itens = Array.from({ length: 23 }, (_, i) => item(i + 1));
  const m = mundo({ itens, rotas: { 'GET /v3/subscriptions/sub_4': () => J(500, {}) } });
  await m.pedir();
  assert.equal(new Set(m.aplicou().map(a => a.p_pedido)).size, 23); assert.equal(m.aplicou().length, 23);
  assert.deepEqual(m.aplicou().filter(a => a.p_situacao === 'erro').map(a => a.p_pedido), ['ped-4']);
});

test('tempo máximo: fecha como parcial e deixa o resto para a próxima', async () => {
  let t = 0;
  const m = mundo({ itens: Array.from({ length: 50 }, (_, i) => item(i + 1)), agora: () => (t += 3000) }), r = await m.pedir();
  assert.equal(r.j.status, 'parcial'); assert.equal(r.j.motivo, 'tempo');
  assert.ok(m.aplicou().length < 50); assert.ok(m.aplicou().every(a => a.p_situacao === 'lida'));
});

test('banco recusa um pedido: anota o erro; se não responde mais, para', async () => {
  const m = mundo({ itens: [item(1), item(2)], rotas: { 'POST /rest/v1/rpc/reconciliacao_aplicar': c => c.p_pedido === 'ped-1' && c.p_situacao === 'lida' ? J(500, { code: 'XX000', message: 'x' }) : J(200, {}) } });
  assert.equal((await m.pedir()).j.status, 'concluida');
  assert.deepEqual(m.aplicou().filter(a => a.p_pedido === 'ped-1').map(a => [a.p_situacao, a.p_dados.codigo]), [['lida', undefined], ['erro', 'banco']]);
  const n = mundo({ itens: [item(1), item(2)], rotas: { 'POST /rest/v1/rpc/reconciliacao_aplicar': SEMRESPOSTA } });
  assert.deepEqual([(await n.pedir()).j.status, n.fechou()[0].p_motivo], ['falhou', 'banco']);
});

test('nenhum log nem chamada ao banco leva dado pessoal ou segredo', async () => {
  const m = mundo(); await m.pedir();
  assert.doesNotMatch(JSON.stringify(m.aplicou()), /cus_segredo|Fulano|8829/);
  assert.ok(logs.length > 0);
  assert.doesNotMatch(logs.join('\n'), /cus_segredo|Fulano|chave-asaas|jwt-servico|token-do-agendamento|ped-\d|sub_\d/);
});
