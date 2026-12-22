# asaas-reconciliar: conferência diária com o Asaas

Lê no Asaas as assinaturas e cobranças dos pedidos e corrige o que um aviso perdido deixou diferente aqui. Só faz leitura no Asaas. Não liga cobrança nem checkout.

## Instalar

1. Aplique a migração `20261218000021_reconciliacao.sql` (depois da 0016).
2. Em Edge Functions, crie `asaas-reconciliar` colando o `index.ts`, com "Verify JWT" **desligado** (ela confere quem chama).
3. Ela usa os segredos do `asaas-checkout` (`ASAAS_API_KEY` e, só em produção, `ASAAS_PERMITIR_PRODUCAO`).
4. No painel do site, em "Planos e cobrança" > "Pagamentos (Asaas)", clique em **Conferir com o Asaas agora**. Resolva o que aparecer antes de agendar.

## Agendar todo dia (opcional, quando quiser)

1. Crie um texto aleatório de 32 a 200 caracteres, só para isto. Não o coloque no repositório nem em conversas.
2. Em Edge Functions > Secrets, crie `RECONCILIAR_TOKEN` com esse texto.
3. Em Database > Extensions, ligue `pg_cron` e `pg_net`.
4. Em Vault, crie dois segredos: `projeto_url` (`https://<projeto>.supabase.co`, sem barra no fim) e `reconciliar_token` (o mesmo texto do passo 2).
5. No SQL Editor, rode:

```sql
-- 06:10 UTC = 03:10 em Brasília. Rodar de novo com o mesmo nome só atualiza o agendamento.
select cron.schedule('asaas-reconciliar', '10 6 * * *', $$
  select net.http_post(
    url     := (select decrypted_secret from vault.decrypted_secrets where name = 'projeto_url') || '/functions/v1/asaas-reconciliar',
    headers := jsonb_build_object('Content-Type', 'application/json',
                 'x-reconciliar-token', (select decrypted_secret from vault.decrypted_secrets where name = 'reconciliar_token')),
    body    := '{}'::jsonb,
    timeout_milliseconds := 140000)
$$);
```

Conferir no dia seguinte: a "última conferência" no painel. Se não mudou:

```sql
select status_code, timed_out, error_msg, content, created from net._http_response order by id desc limit 5;  -- guardado por 6 horas
```

Desligar: `select cron.unschedule('asaas-reconciliar');`

O `pg_net` guarda o cabeçalho na fila até enviar. Por isso o token é próprio e só serve para disparar a conferência: não use a chave de serviço aqui. Para trocá-lo, mude nos dois lugares (Secrets e Vault).

## Como se comporta

- Até 200 pedidos por execução, começando pelos conferidos há mais tempo. Se o painel mostrar "ficaram para a próxima", agende mais vezes por dia (ex.: `10 6,18 * * *`).
- Uma execução por vez. Se a função morrer, a trava se solta em 5 minutos.
- Sem resposta, erro 5xx ou lista incompleta: pula o pedido e conta erro, sem mudar nada. Chave recusada (401/403) ou limite do Asaas (429): para a execução.
- Cancela aqui só se o Asaas disser que a assinatura foi removida, ou se ela não for encontrada (404) em duas execuções com pelo menos 20 horas entre elas.
- **Freio:** se nenhuma assinatura for achada, ou se mais de 1/4 der "não encontrada", nada é cancelado e o painel avisa. Quase sempre é chave de outra conta.
- Só avisa, sem agir: assinatura cancelada aqui e ativa no Asaas (cancele lá, a pessoa pode estar sendo cobrada), inativa ou expirada no Asaas, duas assinaturas para o mesmo pedido, valor menor que o do plano.

Fontes: [Supabase, agendar Edge Functions](https://supabase.com/docs/guides/functions/schedule-functions) · [pg_net](https://supabase.com/docs/guides/database/extensions/pg_net) · [limites das Edge Functions](https://supabase.com/docs/guides/functions/limits) · [Asaas, paginação](https://docs.asaas.com/reference/listing-and-pagination) · [cobranças](https://docs.asaas.com/reference/listar-cobrancas) · [assinaturas](https://docs.asaas.com/reference/listar-assinaturas) · [códigos de resposta](https://docs.asaas.com/reference/http-response-codes) · [limites da API](https://docs.asaas.com/reference/api-limits). Consultadas em 22/12/2026.
