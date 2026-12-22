// Edge Function asaas-reconciliar — confere os pedidos com o Asaas e corrige o
// que um aviso (webhook) perdido deixou diferente. Só LÊ o Asaas (GET): nunca
// cria, altera ou apaga nada lá. Quem corrige é o banco (migração 0021).
// Arquivo único, sem dependências: pode ser colado no painel do Supabase.
// No painel, deixe "Verify JWT" DESLIGADO: quem chama é conferido aqui dentro.
//
// Quem pode chamar (POST, sem corpo):
//   * o agendamento, com o cabeçalho x-reconciliar-token;
//   * um administrador logado no site (Authorization: Bearer do login).
//
// Segredos (Edge Functions > Secrets):
//   ASAAS_API_KEY             a mesma do asaas-checkout
//   ASAAS_PERMITIR_PRODUCAO   só "sim" = produção; sem ela, só sandbox
//   RECONCILIAR_TOKEN         32+ caracteres; só para o agendamento (ver README.md)
//   (SUPABASE_URL e a chave de serviço já vêm prontas no Supabase)
//
// Falha de rede, 5xx, lista incompleta ou resposta estranha nunca viram "cancelado"
// nem "sem pagamento": o pedido é pulado e conta como erro.

const BASES = { sandbox: 'https://api-sandbox.asaas.com/v3', producao: 'https://api.asaas.com/v3' };
const PRAZO_MS = 8000;        // por requisição
const TEMPO_MS = 80000;       // não começa outro pedido depois disto (o plano Free encerra a função em 150 s)
const TEMPO_FINAL_MS = 110000; // nem outra consulta depois disto
const LOTE = 200;             // pedidos por execução
const JUNTOS = 5;             // consultas ao mesmo tempo (o Asaas aceita 50)
const PAGINA = 100, MAX_PAGINAS = 10, MAX_AVULSAS = 20, MAX_FALHAS = 5;

class Falha extends Error {
  constructor(status, msg) { super(msg); this.status = status; }
}
// problema num pedido só: pula e conta erro
class Pular extends Error {
  constructor(codigo) { super(codigo); this.codigo = codigo; }
}
// problema geral: encerra a execução
class Parar extends Error {
  constructor(motivo) { super(motivo); this.motivo = motivo; }
}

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

// tempo constante: compara os resumos SHA-256, sempre com 32 bytes
async function iguais(a, b) {
  const h = async t => new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(t)));
  const [x, y] = await Promise.all([h(a), h(b)]);
  let d = 0;
  for (let i = 0; i < x.length; i++) d |= x[i] ^ y[i];
  return d === 0;
}
// só o necessário segue para o banco: nada de cliente, descrição ou cartão
const escolher = (o, campos) => Object.fromEntries(campos.filter(c => ['string', 'number', 'boolean'].includes(typeof o[c])).map(c => [c, o[c]]));
const objeto = o => !!o && typeof o === 'object' && !Array.isArray(o);
const resumirCobranca = p => escolher(p, ['id', 'status', 'deleted', 'value', 'dueDate', 'paymentDate', 'clientPaymentDate', 'invoiceUrl']);

export function criarHandler({ env, fetch: buscar = fetch, agora = () => Date.now() }) {
  const ler = k => (typeof env.get === 'function' ? env.get(k) : env[k]) || '';
  const enc = encodeURIComponent;
  const chamar = (url, opcoes) => buscar(url, { ...opcoes, signal: AbortSignal.timeout(PRAZO_MS) });

  async function rpc(nome, args) {
    let r, j = null;
    try {
      r = await chamar(ler('SUPABASE_URL') + '/rest/v1/rpc/' + nome, { method: 'POST', headers: cabecalhos(chaveServico(ler)), body: JSON.stringify(args) });
      const t = await r.text();
      j = t ? JSON.parse(t) : null;
    } catch (e) { console.error('banco sem resposta', nome); throw new Falha(502, 'O banco não respondeu. Tente de novo em instantes.'); }
    if (r.ok) return j;
    const codigo = String((j && j.code) || '').replace(/\W/g, '').slice(0, 10);
    console.error('erro do banco', nome, r.status, codigo);
    if (r.status === 404 && codigo === 'PGRST202') throw new Falha(503, 'O banco ainda não tem a migração 0021 (reconciliação).');
    if (codigo === '42501' && !/permission denied/i.test(j.message || '')) throw new Falha(403, j.message);
    if (codigo === 'P0001') throw new Falha(409, j.message);
    throw new Falha(502, 'Não foi possível concluir agora. Tente de novo em instantes.');
  }
  async function usuario(req) {
    const m = /^Bearer\s+(\S+)$/i.exec(req.headers.get('authorization') || '');
    if (!m) throw new Falha(401, 'Entre como administrador para continuar.');
    let r, u;
    try {
      r = await chamar(ler('SUPABASE_URL') + '/auth/v1/user', { headers: { apikey: chaveServico(ler), Authorization: 'Bearer ' + m[1] } });
      u = r.ok ? await r.json() : null;
    } catch (e) { throw new Falha(502, 'Não foi possível conferir seu login. Tente de novo em instantes.'); }
    if (r.status >= 500) throw new Falha(502, 'Não foi possível conferir seu login. Tente de novo em instantes.');
    if (!u || !u.id) throw new Falha(401, 'Sua sessão expirou. Entre de novo.');
    return u.id;   // o papel de administrador é conferido no banco (reconciliacao_iniciar)
  }
  // { origem, uid }
  async function quemChama(req) {
    const enviado = req.headers.get('x-reconciliar-token');
    if (enviado === null) return { origem: 'admin', uid: await usuario(req) };
    const token = ler('RECONCILIAR_TOKEN');
    if (token.length < 32) { console.error('RECONCILIAR_TOKEN ausente ou curto'); throw new Falha(503, 'O agendamento ainda não está configurado.'); }
    if (!await iguais(enviado, token)) throw new Falha(401, 'Não autorizado.');
    return { origem: 'cron', uid: null };
  }

  async function reconciliar(amb, execucao, itens) {
    const inicio = agora();
    let falhas = 0;   // seguidas, sem resposta útil do Asaas

    // devolve o corpo de um 200, ou null num 404; o resto pula o pedido ou para tudo
    async function asaas(caminho) {
      if (agora() - inicio > TEMPO_FINAL_MS) throw new Parar('tempo');
      let r, dados = null;
      try {
        r = await chamar(BASES[amb] + caminho, { method: 'GET', headers: { access_token: ler('ASAAS_API_KEY'), 'User-Agent': 'plataforma-estudos' } });
        if (r.ok) dados = await r.json();
      } catch (e) {
        if (++falhas >= MAX_FALHAS) throw new Parar('asaas_fora_do_ar');
        throw new Pular(r ? 'resposta_estranha' : 'sem_resposta');
      }
      if (!r.ok && r.status !== 404) console.error('asaas recusou', caminho.split(/[/?]/)[1], r.status);
      if (r.status === 401 || r.status === 403) throw new Parar('chave_recusada');
      if (r.status === 429) throw new Parar('limite_do_asaas');
      if (r.status >= 500 || r.status === 408) {
        if (++falhas >= MAX_FALHAS) throw new Parar('asaas_fora_do_ar');
        throw new Pular('asaas_' + r.status);
      }
      falhas = 0;
      if (r.status === 404) return null;
      if (r.status !== 200) throw new Pular('asaas_' + r.status);
      if (!objeto(dados)) throw new Pular('resposta_estranha');
      return dados;
    }
    // lista inteira ou erro: lista pela metade não serve para decidir nada
    async function listar(caminho, confere) {
      const achados = new Map();
      for (let i = 0; i < MAX_PAGINAS; i++) {
        const d = await asaas(caminho + '&limit=' + PAGINA + '&offset=' + i * PAGINA);
        if (!d) throw new Pular('lista_nao_encontrada');
        if (!Array.isArray(d.data) || typeof d.hasMore !== 'boolean' || (d.hasMore && !d.data.length)) throw new Pular('resposta_estranha');
        for (const x of d.data) {
          if (!objeto(x) || typeof x.id !== 'string' || !x.id || !confere(x)) throw new Pular('resposta_estranha');
          achados.set(x.id, x);
        }
        if (!d.hasMore) {
          if (typeof d.totalCount === 'number' && achados.size < d.totalCount) throw new Pular('lista_incompleta');
          return [...achados.values()];
        }
      }
      throw new Pular('lista_incompleta');
    }
    const assinaturaOk = (s, ref) => s.id === ref && (s.deleted === true || ['ACTIVE', 'INACTIVE', 'EXPIRED'].includes(s.status));

    async function ler1(item) {   // { situacao, dados }
      let ref = item.assinatura_ref, s;
      if (ref) {
        s = await asaas('/subscriptions/' + enc(ref));
        if (!s) return { situacao: 'nao_encontrada', dados: {} };
      } else {   // a função de checkout parou antes de registrar
        const vivas = (await listar('/subscriptions?externalReference=' + enc(item.pedido_id), x => x.externalReference === item.pedido_id)).filter(x => x.deleted !== true);
        if (!vivas.length) return { situacao: 'sem_assinatura', dados: {} };
        if (vivas.length > 1) return { situacao: 'duplicada', dados: {} };
        s = vivas[0]; ref = s.id;
      }
      if (!assinaturaOk(s, ref)) throw new Pular('resposta_estranha');
      const daqui = p => p.subscription === ref;
      const lista = await listar('/payments?subscription=' + enc(ref), daqui);
      const cobrancas = lista.map(resumirCobranca), vistas = new Set(lista.map(p => p.id));
      // abertas aqui e fora da lista (removidas?): pergunta uma a uma
      const faltam = (item.abertas || []).filter(id => !vistas.has(id));
      if (faltam.length > MAX_AVULSAS) throw new Pular('cobrancas_demais');
      for (const id of faltam) {
        const p = await asaas('/payments/' + enc(id));
        if (p && (p.id !== id || !daqui(p))) throw new Pular('resposta_estranha');
        cobrancas.push(p ? resumirCobranca(p) : { id, ausente: true });
      }
      return { situacao: 'lida', dados: { assinatura: escolher(s, ['id', 'status', 'deleted']), cobrancas } };
    }

    let parar = null, prox = 0, bancoFalhas = 0;
    async function trabalhar() {
      while (!parar && prox < itens.length) {
        if (agora() - inicio > TEMPO_MS) { parar = parar || 'tempo'; return; }
        const item = itens[prox++];
        const gravar = x => rpc('reconciliacao_aplicar', { p_execucao: execucao, p_pedido: item.pedido_id, p_situacao: x.situacao, p_dados: x.dados });
        let lido;
        try { lido = await ler1(item); }
        catch (e) {
          if (e instanceof Parar) { parar = parar || e.motivo; return; }   // fica para a próxima, no começo da fila
          if (!(e instanceof Pular)) console.error('erro inesperado', e && e.name);
          lido = { situacao: 'erro', dados: { codigo: e instanceof Pular ? e.codigo : 'interno' } };
        }
        try { await gravar(lido); bancoFalhas = 0; }
        catch (e) {   // o banco desfaz o pedido inteiro; tenta deixar o erro anotado
          if (++bancoFalhas >= 3) { parar = parar || 'banco'; return; }
          try { await gravar({ situacao: 'erro', dados: { codigo: 'banco' } }); } catch (e2) { parar = parar || 'banco'; return; }
        }
      }
    }
    await Promise.all(Array.from({ length: JUNTOS }, trabalhar));
    return rpc('reconciliacao_encerrar', { p_execucao: execucao, p_status: !parar ? 'concluida' : parar === 'tempo' ? 'parcial' : 'falhou', p_motivo: parar });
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
      const quem = await quemChama(req);   // o corpo do pedido não é lido
      const amb = ler('ASAAS_PERMITIR_PRODUCAO') === 'sim' ? 'producao' : 'sandbox';
      const ex = await rpc('reconciliacao_iniciar', { p_ambiente: amb, p_origem: quem.origem, p_user: quem.uid, p_limite: LOTE });
      if (ex && ex.acao === 'em_andamento') return resp(409, { erro: 'Já há uma conferência em andamento. Aguarde alguns minutos.' });
      if (!ex || ex.acao !== 'rodar' || !Array.isArray(ex.itens)) throw new Falha(502, 'Resposta inesperada do banco.');
      return resp(200, await reconciliar(amb, ex.execucao, ex.itens));   // só contagens
    } catch (e) {
      if (e instanceof Falha) return resp(e.status, { erro: e.message });
      console.error('erro inesperado', e && e.name);
      return resp(500, { erro: 'Não foi possível concluir agora. Tente de novo em instantes.' });
    }
  };
}

if (typeof Deno !== 'undefined') Deno.serve(criarHandler({ env: Deno.env, fetch: (...a) => fetch(...a) }));
