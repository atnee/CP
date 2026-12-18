# 07 — Modelo comercial

> Valores de mercado e preços sugeridos são hipóteses a validar com clientes. Não há dados de usuários reais.

## 1. Posicionamento

- **Problema:** concurseiros de áreas técnicas e OAB gastam tempo em bancos enormes com comentários fracos para suas matérias e sem método de revisão integrado ao edital.
- **Proposta de valor:** “Do edital à aprovação com método: questões oficiais e autorais com proveniência clara, revisão espaçada por questão e por assunto, e IA que explica com fonte.”
- **Nicho inicial:** Engenharia Elétrica (concursos de nível superior) e 1ª fase da OAB, onde já há conteúdo e onde a profundidade vence o volume.
- **Não competir em volume** com bancos de centenas de milhares de questões no lançamento.

## 2. Planos (configuráveis pelo admin — tabela `planos.limites`)

| Recurso | Gratuito | Premium | Premium IA |
|---|---|---|---|
| Questões resolvidas | 20/dia (configurável) | Sem limite comercial (limite técnico anti-abuso) | Idem |
| Filtros | Área, disciplina, banca, ano | Todos | Todos |
| Estatísticas | Resumo (taxa geral, últimos 7 dias) | Completas | Completas |
| Cadernos | 1 | Ilimitados | Ilimitados |
| Simulados | 1 por mês | Ilimitados | Ilimitados |
| Caderno de erros + revisão espaçada | Visualização | Completo | Completo |
| Plano de estudos | — | Sim | Sim + replanejamento por IA |
| Tutor / explicações IA | 3 por mês (degustação) | — ou pacote avulso | Franquia mensal (ex.: 300 interações) |
| Análise de editais com IA | — | — | Sim (ex.: 5/mês) |
| Geração de questões | — | — | Sim (cota) |

**Preços de partida (hipótese):** Premium R$ 29,90/mês ou R$ 239/ano; Premium IA R$ 49,90/mês ou R$ 399/ano. Teste de 7 dias do Premium IA sem cartão (limitado por cota de IA). Validar com pesquisa e testes A/B de preço.

## 3. Mecânicas comerciais

| Item | Recomendação |
|---|---|
| Mensal × anual | Ambos; anual com ~33% de desconto melhora caixa e retenção |
| Teste grátis | 7 dias, sem cartão, com cota de IA reduzida (controla custo) |
| Cupons | Percentual ou valor, validade, limite de usos, por plano |
| Indicação | Crédito de 1 mês para quem indica quando o indicado paga a 1ª fatura; antifraude básico (mesmo cartão/IP) |
| Planos institucionais | Fase 5: licenças por assento para cursinhos (painel de turma) |
| Upgrade | Imediato com cobrança pró-rata |
| Downgrade | No fim do período |
| Cancelamento | Em 2 cliques, acesso até o fim do período pago |
| Reembolso | 7 dias para compras online (direito de arrependimento, CDC art. 49); depois, conforme termos |

## 4. Comparação de provedores de pagamento (taxas públicas consultadas em 18/12/2026)

| Critério | Stripe | Asaas | Mercado Pago |
|---|---|---|---|
| Cartão nacional | 3,99% + R$ 0,39 | 2,99% + R$ 0,49 à vista (1,99% promocional nos 3 primeiros meses) | Não foi possível confirmar (página oficial indisponível nesta consulta); historicamente varia conforme prazo de recebimento |
| Pix | 1,19% | R$ 1,59 por Pix (R$ 0,79 promocional) | A confirmar |
| Boleto | R$ 3,45 | R$ 1,59 | A confirmar |
| Mensalidade | Não | Não | Não |
| Assinatura recorrente | Stripe Billing (cobrança adicional a confirmar) | Nativa (cartão, boleto, Pix; Pix Automático) | Nativa (“assinaturas”) |
| Pix recorrente | Suporte a Pix em assinaturas documentado | Pix Automático | A confirmar |
| Webhooks e idempotência | Excelentes (chaves de idempotência, assinatura HMAC, CLI de teste) | Bons (token no cabeçalho, reenvio) | Bons (assinatura `x-signature`) |
| Documentação e sandbox | Excelente | Boa, em português | Boa |
| Nota fiscal de serviço | Não | Emissão integrada | Não nativa |
| Mercado brasileiro | Bom | Focado no Brasil | Muito conhecido pelo público |

**Recomendação: Asaas** como provedor único no lançamento: menor custo em ticket baixo (exemplo R$ 29,90 no cartão: Asaas ≈ R$ 1,38; Stripe ≈ R$ 1,58; Pix: Asaas R$ 1,59 fixo × Stripe ≈ R$ 0,36), assinatura recorrente com Pix e boleto nativos e emissão de NFS-e, que reduz trabalho operacional. Se a prioridade for melhor experiência de desenvolvedor e futura internacionalização, Stripe é a alternativa. **Não integrar dois provedores no MVP.** A camada de billing será abstraída (`provedor` em `assinaturas`) para permitir troca futura.

Fontes: [Stripe — preços Brasil](https://stripe.com/br/payments/pricing), [Asaas — preços e taxas](https://www.asaas.com/precos-e-taxas), [Mercado Pago — tabela de taxas](https://www.mercadopago.com.br/knowledge-hub/tabela-taxas-tarifas_45243) (não carregou na consulta).

## 5. Requisitos técnicos de cobrança

- Estado da assinatura **só** muda por webhook verificado ou por ação de admin auditada.
- `eventos_pagamento.evento_id UNIQUE` + processamento transacional = idempotência.
- Acesso pago verificado no servidor (`plano_atual()` nas RPCs), nunca só no front.
- Falha de pagamento: 3 tentativas em 7 dias, e-mail a cada falha, carência de 3 dias, depois rebaixa para gratuito sem apagar dados.
- Reconciliação diária com a API do provedor (job `pg_cron` → Edge Function).

## 6. Indicadores SaaS (definições para o dashboard administrativo)

| Indicador | Definição / cálculo |
|---|---|
| MRR | Soma das receitas mensais normalizadas das assinaturas ativas (anual ÷ 12), sem impostos e sem cupons expirados |
| ARR | MRR × 12 |
| Churn de clientes (mensal) | Assinantes que cancelaram ou expiraram no mês ÷ assinantes no início do mês |
| Churn de receita (líquido) | (MRR perdido − expansão) ÷ MRR no início do mês |
| ARPU | MRR ÷ assinantes pagantes ativos |
| LTV | ARPU × margem de contribuição % ÷ churn mensal |
| CAC | Gasto de aquisição no período ÷ novos pagantes no período |
| LTV/CAC | Meta > 3 |
| Conversão free→pago | Novos pagantes no período ÷ novos cadastros do mesmo coorte |
| Receita líquida | Receita bruta − taxas de pagamento − impostos − reembolsos |
| Margem de contribuição | (Receita líquida − custos variáveis: IA, pagamentos, infra variável) ÷ receita líquida |
| DAU / MAU | Usuários distintos com ≥ 1 tentativa no dia / nos últimos 30 dias; stickiness = DAU/MAU |
| Retenção por coorte | % de cada coorte mensal de cadastro (ou de 1ª assinatura) ativa em M1, M2, … |
| Inadimplência | Faturas vencidas não pagas ÷ faturas emitidas no período |
| Funil | Visita → cadastro → 1ª questão → 10 questões → assinatura |

## 7. Projeções e custos

Ver `10_CUSTOS_OPERACIONAIS.md`.
