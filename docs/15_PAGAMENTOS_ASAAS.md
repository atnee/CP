# 15 — Pagamentos com Asaas: como testar e ligar

Nada disto está ligado. `checkout_ativo = false`, ambiente `sandbox` (dinheiro fictício), preços vazios e `cobranca_ativa = false`. O código foi testado só com Postgres local e um Asaas simulado: **a primeira execução contra o sandbox real ainda precisa ser feita.**

## Testar no sandbox (só administradores conseguem assinar)

1. Aplicar a migração `20261218000016_pagamentos.sql`.
2. Criar conta em https://sandbox.asaas.com e gerar uma chave de API.
3. No Supabase, em Edge Functions, criar `asaas-checkout` e `asaas-webhook` colando os arquivos `supabase/functions/<nome>/index.ts`, as duas com "Verify JWT" **desligado** (cada função faz a própria conferência).
4. Em Edge Functions > Secrets: `ASAAS_API_KEY` (chave do sandbox) e `ASAAS_WEBHOOK_TOKEN` (texto aleatório de 32 a 255 caracteres). Nunca colocar esses valores no repositório nem em conversas.
5. No Asaas, cadastrar o webhook `https://<projeto>.supabase.co/functions/v1/asaas-webhook` com o mesmo token e os eventos de cobranças e assinaturas.
6. No painel do site, aba "Planos e cobrança": definir preços e ligar o checkout.
7. Assinar pela área da conta, pagar no sandbox e conferir em "Pagamentos (Asaas)" se os avisos chegaram.

Conferir na primeira execução (chamadas escritas sem acesso à documentação completa): busca de cliente e de assinatura por `externalReference`, atualização de cliente, e o código de erro de CPF recusado.

## Antes de cobrar de verdade

- Repositório privado, Supabase Pro, revisão jurídica e licenças das questões (P0 em 14).
- Citar o Asaas em `privacidade.html` e `termos.html` (nome, e-mail e CPF são enviados a ele) e subir a versão dos termos.
- Chave e token de webhook **novos**, de produção; segredo `ASAAS_PERMITIR_PRODUCAO=sim`; `pagamentos_ambiente = "producao"` por RPC de administrador ou SQL. As duas pontas precisam concordar, senão a função recusa.
- Só então ligar `cobranca_ativa`, que passa a aplicar os limites do plano grátis.

## Regras

- O acesso só muda por aviso do Asaas com token conferido ou por administrador.
- Período = maior vencimento pago + ciclo, recalculado (aviso repetido ou fora de ordem não soma). Carência de 3 dias enquanto a assinatura renova.
- Cancelar para a renovação e mantém o acesso até o fim do período pago. Estorno ou contestação encerra o acesso.
- CPF/CNPJ vai direto da função para o Asaas; não é gravado nem registrado em log.
- Quem tem assinatura que renova ou cobrança pendente precisa cancelar antes de excluir a conta.

## Conferência diária (reconciliação)

A função `asaas-reconciliar` lê assinaturas e cobranças no Asaas e corrige o que um aviso perdido deixou diferente, pelas mesmas regras dos avisos. Só lê no Asaas: nunca cria, cancela nem apaga lá. Ordem para ativar: migração 0021, instalar a função, testar com o botão "Conferir com o Asaas agora" (Planos e cobrança > Pagamentos) e só então agendar. Passo a passo em `supabase/functions/asaas-reconciliar/README.md`. Assinatura não encontrada só é cancelada aqui depois de duas conferências com 20 h entre elas, e há um freio se muitas sumirem de uma vez (chave ou conta trocada).

## Limitações

Sem e-mails próprios e sem troca de plano com pró-rata (é preciso cancelar e assinar de novo). Mensalidade paga depois de vencidos período e carência não libera acesso sozinha: aparece como "Atenção" no painel.
