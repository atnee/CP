// Edge Function asaas-webhook — recebe os avisos (webhooks) do Asaas.
// Arquivo único, sem dependências: pode ser colado no painel do Supabase.
// No painel, deixe "Verify JWT" DESLIGADO: o Asaas não manda login do Supabase;
// quem protege é o token abaixo.
//
// Segredos (Edge Functions > Secrets):
//   ASAAS_WEBHOOK_TOKEN       token de 32 a 255 caracteres, igual ao cadastrado no Asaas
//   ASAAS_PERMITIR_PRODUCAO   "sim" = esta função atende a produção; senão, sandbox
//   (SUPABASE_URL e a chave de serviço já vêm prontas no Supabase)
//
// Só ids, tipo, valor, datas e link da cobrança seguem para o banco; o resto do
// aviso é descartado aqui. Quem decide o que muda é pagamento_webhook (migração 0016).

const LIMITE_CORPO = 262144;
const PRAZO_MS = 8000;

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
// lê o corpo parando no limite; null = grande demais
async function lerCorpo(req) {
  if (+(req.headers.get('content-length') || 0) > LIMITE_CORPO) return null;
  if (!req.body) return '';
  const leitor = req.body.getReader(), dec = new TextDecoder();
  let n = 0, t = '';
  for (;;) {
    const { done, value } = await leitor.read();
    if (done) return t + dec.decode();
    n += value.byteLength;
    if (n > LIMITE_CORPO) { leitor.cancel().catch(() => {}); return null; }
    t += dec.decode(value, { stream: true });
  }
}
const escolher = (o, campos) => (o && typeof o === 'object' && !Array.isArray(o)
  ? Object.fromEntries(campos.filter(c => ['string', 'number'].includes(typeof o[c])).map(c => [c, o[c]])) : undefined);
export function resumir(e) {
  return {
    id: e.id, event: e.event,
    payment: escolher(e.payment, ['id', 'subscription', 'externalReference', 'status', 'value', 'dueDate', 'paymentDate', 'invoiceUrl']),
    subscription: escolher(e.subscription, ['id', 'externalReference', 'status', 'value', 'nextDueDate'])
  };
}

export function criarHandler({ env, fetch: buscar = fetch }) {
  const ler = k => (typeof env.get === 'function' ? env.get(k) : env[k]) || '';
  const resp = (status, corpo) => new Response(JSON.stringify(corpo), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  return async function handler(req) {
    try {
      if (req.method !== 'POST') return resp(405, { erro: 'metodo' });
      const token = ler('ASAAS_WEBHOOK_TOKEN'), chave = chaveServico(ler);
      if (token.length < 32 || !ler('SUPABASE_URL') || !chave) { console.error('webhook sem configuração'); return resp(503, { erro: 'nao_configurado' }); }
      if (!await iguais(req.headers.get('asaas-access-token') || '', token)) return resp(401, { erro: 'token' });
      const texto = await lerCorpo(req);
      if (texto === null) return resp(413, { erro: 'tamanho' });
      let ev = null;
      try { ev = JSON.parse(texto); } catch (e) { return resp(400, { erro: 'json' }); }
      // sem id ou tipo não há o que processar; 200 para não travar a fila do Asaas
      if (!ev || typeof ev !== 'object' || typeof ev.id !== 'string' || typeof ev.event !== 'string') { console.error('aviso sem id ou tipo'); return resp(200, { received: true }); }
      const r = await buscar(ler('SUPABASE_URL') + '/rest/v1/rpc/pagamento_webhook', {
        method: 'POST', headers: cabecalhos(chave), signal: AbortSignal.timeout(PRAZO_MS),
        body: JSON.stringify({ p_evento: resumir(ev), p_ambiente: ler('ASAAS_PERMITIR_PRODUCAO') === 'sim' ? 'producao' : 'sandbox' })
      });
      if (!r.ok) { console.error('erro do banco', r.status); return resp(500, { erro: 'banco' }); }   // o Asaas reenvia
      return resp(200, { received: true });
    } catch (e) {
      console.error('erro inesperado', e && e.name);
      return resp(500, { erro: 'interno' });
    }
  };
}

if (typeof Deno !== 'undefined') Deno.serve(criarHandler({ env: Deno.env, fetch: (...a) => fetch(...a) }));
