// Edge Function asaas-checkout — cria e cancela assinaturas no Asaas.
// Arquivo único, sem dependências: pode ser colado no painel do Supabase.
// No painel, deixe "Verify JWT" DESLIGADO: o login é conferido aqui dentro.
//
// Segredos (Edge Functions > Secrets):
//   ASAAS_API_KEY             chave da API do Asaas (do ambiente em uso)
//   ASAAS_PERMITIR_PRODUCAO   só "sim" libera cobrança real; sem ela, só sandbox
//   SITE_ORIGEM               opcional; padrão https://atnee.github.io
//   (SUPABASE_URL e a chave de serviço já vêm prontas no Supabase)
//
// O CPF/CNPJ recebido vai direto para o Asaas: não é gravado nem escrito em log.
// Regras de quem pode assinar, preço e ambiente ficam no banco (migração 0016).

const BASES = { sandbox: 'https://api-sandbox.asaas.com/v3', producao: 'https://api.asaas.com/v3' };
const LIMITE_CORPO = 10000;
const PRAZO_MS = 8000;   // por requisição; a reserva do pedido no banco dura 2 min
const ESPERE = 'O serviço de pagamento não respondeu. Aguarde dois minutos e tente de novo.';

class Falha extends Error {
  constructor(status, msg) { super(msg); this.status = status; }
}

/* ---------- validação ---------- */
export function documentoValido(txt) {
  const d = String(txt || '').toUpperCase().replace(/[.\-/\s]/g, '');
  if (/^\d{11}$/.test(d)) {
    if (/^(\d)\1+$/.test(d)) return '';
    for (const n of [9, 10]) {
      let s = 0;
      for (let i = 0; i < n; i++) s += +d[i] * (n + 1 - i);
      if ((s * 10) % 11 % 10 !== +d[n]) return '';
    }
    return d;
  }
  if (/^[0-9A-Z]{12}\d{2}$/.test(d)) {   // CNPJ (também o alfanumérico: valor = código ASCII - 48)
    if (/^(\d)\1+$/.test(d)) return '';
    for (const n of [12, 13]) {
      let s = 0;
      for (let i = 0; i < n; i++) s += (d.charCodeAt(i) - 48) * ((n - 1 - i) % 8 + 2);
      const r = s % 11;
      if ((r < 2 ? 0 : 11 - r) !== +d[n]) return '';
    }
    return d;
  }
  return '';
}
export function linkSeguro(u) {
  try {
    const x = new URL(String(u));
    return x.protocol === 'https:' && !x.username && !x.port && (x.hostname === 'asaas.com' || x.hostname.endsWith('.asaas.com')) ? x.href : null;
  } catch (e) { return null; }
}

/* ---------- ambiente e banco ---------- */
function chaveServico(ler) {
  const direta = ler('SUPABASE_SERVICE_ROLE_KEY');
  if (direta) return direta;
  try {
    const j = JSON.parse(ler('SUPABASE_SECRET_KEYS') || '{}');
    return j.default || Object.values(j).find(v => typeof v === 'string') || '';
  } catch (e) { return ''; }
}
// chaves novas (sb_secret_...) não são JWT: vão só em "apikey"
const cabecalhos = chave => ({ apikey: chave, 'Content-Type': 'application/json', ...(chave.startsWith('sb_') ? {} : { Authorization: 'Bearer ' + chave }) });

export function criarHandler({ env, fetch: buscar = fetch, esperar = ms => new Promise(r => setTimeout(r, ms)) }) {
  const ler = k => (typeof env.get === 'function' ? env.get(k) : env[k]) || '';

  async function chamar(url, opcoes) {
    return buscar(url, { ...opcoes, signal: AbortSignal.timeout(PRAZO_MS) });
  }
  async function rpc(nome, args) {
    let r, j = null;
    try {
      r = await chamar(ler('SUPABASE_URL') + '/rest/v1/rpc/' + nome, { method: 'POST', headers: cabecalhos(chaveServico(ler)), body: JSON.stringify(args) });
      const t = await r.text();
      j = t ? JSON.parse(t) : null;
    } catch (e) { console.error('banco sem resposta', nome); throw new Falha(502, 'Não foi possível concluir agora. Tente de novo em instantes.'); }
    if (r.ok) return j;
    // recusas escritas por nós no banco podem ser mostradas; o resto, não
    if (j && ['P0001', '22023', '42501'].includes(j.code) && r.status < 500 && !/permission denied/i.test(j.message || '')) throw new Falha(400, j.message);
    console.error('erro do banco', nome, r.status, j && j.code);
    throw new Falha(502, 'Não foi possível concluir agora. Tente de novo em instantes.');
  }
  async function usuario(req) {
    const m = /^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization') || '');
    if (!m) throw new Falha(401, 'Entre na sua conta para continuar.');
    let r, u;
    try {
      r = await chamar(ler('SUPABASE_URL') + '/auth/v1/user', { headers: { apikey: chaveServico(ler), Authorization: 'Bearer ' + m[1] } });
      u = r.ok ? await r.json() : null;
    } catch (e) { throw new Falha(502, 'Não foi possível conferir seu login. Tente de novo em instantes.'); }
    if (r.status >= 500) throw new Falha(502, 'Não foi possível conferir seu login. Tente de novo em instantes.');
    if (!u || !u.id) throw new Falha(401, 'Sua sessão expirou. Entre de novo.');
    return u.id;
  }

  /* ---------- Asaas ---------- */
  // devolve { ok, status, dados, codigo }; status 0 = sem resposta (não sabemos se foi feito)
  async function asaas(amb, metodo, caminho, corpo) {
    let r, dados = null;
    try {
      r = await chamar(BASES[amb] + caminho, {
        method: metodo,
        headers: { access_token: ler('ASAAS_API_KEY'), 'User-Agent': 'plataforma-estudos', 'Content-Type': 'application/json' },
        body: corpo === undefined ? undefined : JSON.stringify(corpo)
      });
    } catch (e) { console.error('asaas sem resposta', metodo, caminho.split(/[/?]/)[1]); return { ok: false, status: 0, dados: null, codigo: '' }; }
    try { dados = await r.json(); } catch (e) { /* sem corpo */ }
    const codigo = String((dados && Array.isArray(dados.errors) && dados.errors[0] && dados.errors[0].code) || '').replace(/[^\w.-]/g, '').slice(0, 60);
    // só o código do erro: a descrição pode repetir dados da pessoa
    if (!r.ok) console.error('asaas recusou', metodo, caminho.split(/[/?]/)[1], r.status, codigo);
    return { ok: r.ok, status: r.status, dados, codigo };
  }
  const incerto = r => r.status === 0 || r.status >= 500 || r.status === 408 || (r.ok && !(r.dados && r.dados.id));
  function conferirAmbiente(amb) {
    const daFuncao = ler('ASAAS_PERMITIR_PRODUCAO') === 'sim' ? 'producao' : 'sandbox';
    if (!BASES[amb] || amb !== daFuncao) {
      console.error('ambiente do banco e da função não batem', amb, daFuncao);
      throw new Falha(503, 'Os pagamentos ainda não estão configurados neste ambiente.');
    }
  }
  const enc = encodeURIComponent;

  // assinaturas vivas criadas para um pedido (a função pode ter parado antes de registrar)
  async function procurar(amb, pedido) {
    const r = await asaas(amb, 'GET', '/subscriptions?externalReference=' + enc(pedido));
    if (!r.ok || !r.dados || !Array.isArray(r.dados.data)) throw new Falha(502, ESPERE);
    return r.dados.data.filter(s => s && s.id && s.externalReference === pedido && s.deleted !== true);
  }
  async function cobrancas(amb, ref) {
    const r = await asaas(amb, 'GET', '/subscriptions/' + enc(ref) + '/payments');
    if (r.status === 404) return [];   // assinatura não existe mais no Asaas
    return r.ok && r.dados && Array.isArray(r.dados.data) ? r.dados.data : null;   // null = não deu para saber
  }
  async function buscarLink(amb, ref) {
    for (let i = 0; i < 3; i++) {   // a 1ª cobrança pode demorar um instante para aparecer
      if (i) await esperar(700);
      const abertas = (await cobrancas(amb, ref) || []).filter(p => p && ['PENDING', 'OVERDUE'].includes(p.status) && p.deleted !== true)
        .sort((a, b) => String(a.dueDate).localeCompare(String(b.dueDate)));
      for (const p of abertas) { const l = linkSeguro(p.invoiceUrl); if (l) return l; }
    }
    return null;
  }
  async function apagar(amb, ref) {
    const r = await asaas(amb, 'DELETE', '/subscriptions/' + enc(ref));
    if (r.ok || r.status === 404) return;
    const g = await asaas(amb, 'GET', '/subscriptions/' + enc(ref));   // já estava apagada?
    if (g.status === 404 || (g.ok && g.dados && g.dados.deleted === true)) return;
    throw new Falha(502, 'Não foi possível cancelar agora no serviço de pagamento. Nada mudou: tente de novo em instantes.');
  }
  async function encerrar(item) {
    conferirAmbiente(item.ambiente);
    const refs = item.assinatura_ref ? [item.assinatura_ref] : (await procurar(item.ambiente, item.pedido_id)).map(s => s.id);
    for (const ref of refs) await apagar(item.ambiente, ref);
    await rpc('pagamento_cancelada', { p_pedido: item.pedido_id });
  }

  async function cliente(info, pessoa) {
    const dados = { name: pessoa.nome, cpfCnpj: pessoa.documento, email: info.email, externalReference: pessoa.uid };
    let ref = info.cliente_ref;
    if (!ref) {   // evita cadastro repetido se uma tentativa anterior parou no meio
      const r = await asaas(info.ambiente, 'GET', '/customers?externalReference=' + enc(pessoa.uid));
      const c = r.ok && r.dados && Array.isArray(r.dados.data) && r.dados.data.find(x => x && x.externalReference === pessoa.uid && x.deleted !== true);
      if (c) ref = c.id;
    }
    let r = null;
    if (ref) {
      r = await asaas(info.ambiente, 'PUT', '/customers/' + enc(ref), dados);
      if (r.status === 404) r = null;   // cadastro removido no Asaas: cria outro
    }
    if (!r) r = await asaas(info.ambiente, 'POST', '/customers', dados);
    if (r.ok && r.dados && r.dados.id) return r.dados.id;
    if (/cpf|cnpj/i.test(r.codigo)) throw new Falha(400, 'O serviço de pagamento não aceitou este CPF ou CNPJ. Confira os números.');
    throw new Falha(502, 'Não foi possível fazer seu cadastro no serviço de pagamento. Tente de novo em instantes.');
  }

  async function criar(info, pessoa) {
    let ref = null, clienteRef = null;
    const existentes = await procurar(info.ambiente, info.pedido_id);   // se falhar, a reserva continua: não sabemos se existe
    if (existentes.length) ref = existentes[0].id;
    else {
      try { clienteRef = await cliente(info, pessoa); }
      catch (e) { await liberar(info.pedido_id); throw e; }   // nenhuma assinatura foi criada
      const r = await asaas(info.ambiente, 'POST', '/subscriptions', {
        customer: clienteRef, billingType: 'UNDEFINED', value: info.valor_centavos / 100, nextDueDate: info.primeira_cobranca,
        cycle: info.ciclo === 'anual' ? 'YEARLY' : 'MONTHLY', description: 'Assinatura ' + info.plano_nome + ' (' + info.ciclo + ')',
        externalReference: info.pedido_id
      });
      if (incerto(r)) throw new Falha(502, ESPERE);   // pode ter sido criada: a próxima tentativa procura antes
      if (!r.ok) { await liberar(info.pedido_id); throw new Falha(502, 'O serviço de pagamento recusou a assinatura. Tente de novo em instantes.'); }
      ref = r.dados.id;
    }
    const link = await buscarLink(info.ambiente, ref);
    const reg = await rpc('pagamento_registrar', { p_pedido: info.pedido_id, p_cliente_ref: clienteRef, p_assinatura_ref: ref, p_link: link });
    if (reg && reg.cancelar) {
      await apagar(info.ambiente, ref);
      throw new Falha(409, 'O pedido mudou enquanto a cobrança era gerada. Tente de novo.');
    }
    return link;
  }
  async function liberar(pedido) { try { await rpc('pagamento_liberar', { p_pedido: pedido }); } catch (e) { /* a reserva vence sozinha */ } }

  /* ---------- ações ---------- */
  async function assinar(uid, corpo) {
    const nome = String(corpo.nome || '').replace(/\s+/g, ' ').trim();
    if (nome.length < 3 || nome.length > 100 || /[\u0000-\u001f<>]/.test(nome)) throw new Falha(400, 'Informe seu nome completo.');
    const documento = documentoValido(corpo.cpf);
    if (!documento) throw new Falha(400, 'CPF ou CNPJ inválido. Confira os números.');
    if (typeof corpo.plano !== 'string' || !['mensal', 'anual'].includes(corpo.ciclo)) throw new Falha(400, 'Escolha o plano e o ciclo.');
    const pessoa = { uid, nome, documento };
    for (let i = 0; i < 3; i++) {
      const info = await rpc('pagamento_iniciar', { p_user: uid, p_plano: corpo.plano, p_ciclo: corpo.ciclo });
      if (info.acao === 'criar') {
        try { conferirAmbiente(info.ambiente); } catch (e) { await liberar(info.pedido_id); throw e; }
      } else conferirAmbiente(info.ambiente);
      let link = null;
      if (info.acao === 'limpar') {
        const pagas = info.assinatura_ref ? await cobrancas(info.ambiente, info.assinatura_ref) : [];
        if (!pagas) throw new Falha(502, 'Não foi possível conferir sua cobrança anterior. Nada mudou: tente de novo em instantes.');
        if (pagas.some(p => p && ['CONFIRMED', 'RECEIVED', 'RECEIVED_IN_CASH'].includes(p.status))) {
          throw new Falha(409, 'Já recebemos um pagamento da cobrança anterior. Aguarde a confirmação antes de gerar outra.');
        }
        await encerrar(info);
        continue;
      }
      if (info.acao === 'reaproveitar') link = linkSeguro(info.link);
      else if (info.acao === 'buscar_link') {
        link = await buscarLink(info.ambiente, info.assinatura_ref);
        if (link) await rpc('pagamento_registrar', { p_pedido: info.pedido_id, p_cliente_ref: null, p_assinatura_ref: info.assinatura_ref, p_link: link });
      } else if (info.acao === 'criar') link = await criar(info, pessoa);
      if (!link) throw new Falha(502, 'A cobrança foi criada, mas o link ainda não ficou pronto. Tente de novo em instantes.');
      return { link, ambiente: info.ambiente };
    }
    throw new Falha(409, 'Não foi possível trocar a cobrança anterior. Tente de novo em instantes.');
  }
  async function cancelar(uid) {
    const info = await rpc('pagamento_cancelar_info', { p_user: uid });
    const itens = (info && info.itens) || [];
    if (!itens.length) throw new Falha(400, 'Não há assinatura para cancelar.');
    for (const item of itens) await encerrar(item);
    return { cancelado: true };
  }

  return async function handler(req) {
    const site = (ler('SITE_ORIGEM') || 'https://atnee.github.io').replace(/\/+$/, '');
    const cors = {
      'Access-Control-Allow-Origin': site, Vary: 'Origin', 'Access-Control-Allow-Methods': 'POST, OPTIONS',
      'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info', 'Access-Control-Max-Age': '600'
    };
    const resp = (status, corpo) => new Response(JSON.stringify(corpo), { status, headers: { ...cors, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
    try {
      const origem = req.headers.get('origin');
      if (origem && origem !== site) return new Response(JSON.stringify({ erro: 'Origem não permitida.' }), { status: 403, headers: { 'Content-Type': 'application/json', Vary: 'Origin' } });
      if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
      if (req.method !== 'POST') return resp(405, { erro: 'Método não permitido.' });
      if (!ler('SUPABASE_URL') || !chaveServico(ler) || !ler('ASAAS_API_KEY')) return resp(503, { erro: 'Os pagamentos ainda não estão configurados.' });
      if (+(req.headers.get('content-length') || 0) > LIMITE_CORPO) return resp(413, { erro: 'Pedido grande demais.' });
      const uid = await usuario(req);
      const texto = await req.text();
      if (texto.length > LIMITE_CORPO) return resp(413, { erro: 'Pedido grande demais.' });
      let corpo = null;
      try { corpo = JSON.parse(texto); } catch (e) { /* tratado abaixo */ }
      if (!corpo || typeof corpo !== 'object' || Array.isArray(corpo)) return resp(400, { erro: 'Pedido inválido.' });
      if (corpo.acao === 'assinar') return resp(200, await assinar(uid, corpo));
      if (corpo.acao === 'cancelar') return resp(200, await cancelar(uid));
      return resp(400, { erro: 'Ação desconhecida.' });
    } catch (e) {
      if (e instanceof Falha) return resp(e.status, { erro: e.message });
      console.error('erro inesperado', e && e.name);   // sem a mensagem: pode conter dados do pedido
      return resp(500, { erro: 'Não foi possível concluir agora. Tente de novo em instantes.' });
    }
  };
}

if (typeof Deno !== 'undefined') Deno.serve(criarHandler({ env: Deno.env, fetch: (...a) => fetch(...a) }));
