# 10 — Custos operacionais e projeções (preliminar)

> **Estimativas, não resultados.** Câmbio hipotético US$ 1 = R$ 5,50. Preços públicos consultados em 18/12/2026; mudam com frequência. Tributação precisa de contador.

## 1. Custos atuais

| Item | Custo |
|---|---|
| Supabase | Plano não informado (provável Free: US$ 0, **sem backup**, pausa após 1 semana de inatividade) |
| GitHub Pages | US$ 0 |
| Domínio | Não há |

## 2. Preços de referência

| Serviço | Referência |
|---|---|
| Supabase Pro | US$ 25/mês (inclui US$ 10 de compute = instância Micro); 100 mil MAU, depois US$ 0,00325/MAU; 8 GB de disco, depois US$ 0,125/GB; 250 GB de egress, depois US$ 0,09/GB; 100 GB de Storage; backup diário 7 dias; PITR US$ 100/mês por 7 dias. Compute: Micro US$ 10, Small 15, Medium 60, Large 110 |
| Hospedagem estática (Cloudflare Pages/Vercel/Netlify) | US$ 0–20/mês nessa escala |
| Sentry | Plano gratuito no início; Team ~US$ 26/mês |
| E-mail transacional | ~US$ 0–20/mês |
| IA (Anthropic, por milhão de tokens entrada/saída) | Haiku 5.5: 0,10/0,50 · Sonnet 5.5: 2/10 · Opus 5.5: 4/20; batch −50%; leitura de cache mais barata |
| Pagamentos (Asaas) | Cartão 2,99% + R$ 0,49; Pix/boleto R$ 1,59 (ver 07) |

Fontes: [Supabase pricing](https://supabase.com/pricing), [Stripe Brasil](https://stripe.com/br/payments/pricing), [Asaas](https://www.asaas.com/precos-e-taxas).

## 3. Custo de IA por usuário (modelo)

Interação de tutor típica: ~3.000 tokens de entrada (questão + contexto + histórico, parte em cache) e ~600 de saída em Sonnet 5.5 ≈ US$ 0,012. Franquia de 300 interações/mês = **teto de US$ 3,60/usuário Premium IA**; uso médio esperado 30% do teto ≈ **US$ 1,20**. Comentários de questão são gerados uma vez (batch) e reutilizados: 10 mil comentários × ~2.500 tokens de saída em Sonnet batch ≈ US$ 125 no total.

## 4. Cenários mensais (hipóteses explícitas)

Hipóteses: conversão de cadastrados em pagantes 3–5%; 30% dos pagantes no Premium IA; ARPU líquido de descontos anuais R$ 32; taxas de pagamento 4,5%; tributos 6% (ex.: Simples Nacional com fator R — **validar com contador**, pode chegar a ~15,5%); marketing 25% da receita; degustação de IA de US$ 0,01 por usuário gratuito; suporte terceirizado a partir de 10 mil usuários. **Não inclui salário do fundador/desenvolvimento.**

| Cenário | Cadastrados | Pagantes | Receita bruta | Pagamentos | Tributos | Supabase | Outras ferramentas | IA | Suporte | Marketing | Custo total | Resultado |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| A | 1.000 | 30 | R$ 960 | R$ 43 | R$ 58 | R$ 138 | R$ 192 | R$ 119 | R$ 0 | R$ 240 | R$ 789 | **R$ 171** |
| B | 10.000 | 400 | R$ 12.800 | R$ 576 | R$ 768 | R$ 165 | R$ 336 | R$ 1.397 | R$ 1.500 | R$ 3.200 | R$ 7.942 | **R$ 4.858** |
| C | 50.000 | 2.500 | R$ 80.000 | R$ 3.600 | R$ 4.800 | R$ 688 | R$ 336 | R$ 8.044 | R$ 4.000 | R$ 20.000 | R$ 41.467 | **R$ 38.533** |
| D | 100.000 | 5.000 | R$ 160.000 | R$ 7.200 | R$ 9.600 | R$ 962 | R$ 336 | R$ 16.088 | R$ 7.000 | R$ 40.000 | R$ 81.186 | **R$ 78.814** |

Leitura: a infraestrutura é barata; **os custos dominantes são marketing, IA e tributos**. O risco financeiro principal é IA sem cota (um único usuário abusivo pode custar mais que a assinatura) — por isso cotas e orçamento global são pré-requisito da Fase 4. Custos de conteúdo (licenciamento, professores revisores) não estão incluídos e podem ser relevantes: ex. revisão humana de comentários a R$ 3–8 por questão.

## 5. Sensibilidade

- Conversão 2% em vez de 4% no cenário B: receita R$ 6.400, resultado ~R$ 1.150.
- Uso de IA no teto (US$ 3,60) no cenário C: IA sobe para ~R$ 18 mil, resultado ~R$ 28,6 mil.
- Tributação de 15,5% no cenário C: −R$ 7.600.

## 6. Custo de desenvolvimento (Fases 1–2)

≈ 55–75 pessoa-dia (ver 04). A valor de mercado de um sênior PJ (hipótese R$ 600–1.000/dia), R$ 33–75 mil, ou o equivalente em tempo do próprio fundador.
