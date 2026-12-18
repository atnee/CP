# 08 — Estratégia de IA

Estado atual: **nenhuma funcionalidade de IA implementada.** Esta é a arquitetura proposta para a Fase 4 (com um piloto interno de comentários na Fase 2/3 para acelerar produção de conteúdo).

## 1. Arquitetura

```
Cliente ──► RPC/Edge Function "ia-gateway" ──► Adaptador do provedor (Anthropic, OpenAI, Google, modelo aberto…)
              │  1. autentica (JWT) e lê plano
              │  2. checa cota e orçamento (cotas_uso, orçamento global)
              │  3. rate limit (janela deslizante por usuário)
              │  4. cache (hash de prompt + contexto; comentários de questão são reutilizáveis entre usuários)
              │  5. roteia modelo por tarefa/complexidade
              │  6. chama provedor com timeout e fallback
              │  7. valida saída (JSON Schema), registra uso_ia (tokens, custo, latência, cache_hit)
              └─ nunca expõe chaves; segredos só no ambiente da Edge Function
```

- **Independência de fornecedor:** interface `gerar({tarefa, mensagens, esquema, limite})`; cada provedor implementa um adaptador. Prompts versionados por tarefa em tabela (`ia_prompts`), não no código do cliente.
- **Roteamento por complexidade (exemplo com preços públicos da Anthropic, por milhão de tokens entrada/saída, consultados em 18/12/2026):** classificação e extração simples → Claude Haiku 5.5 (US$ 0,10 / 0,50); tutor e comentários → Claude Sonnet 5.5 (US$ 2 / 10); validação de questões geradas e casos difíceis → Claude Opus 5.5 (US$ 4 / 20). Lotes não interativos (comentários em massa) usam a API de batches (50% de desconto) e cache de prompt.
- **Fallback:** provedor secundário configurado; se ambos falharem, mensagem clara e sem cobrança de cota.

## 2. Funcionalidades

| Módulo | Desenho | Salvaguardas |
|---|---|---|
| Tutor (11.1) | Conversa ancorada na questão (enunciado, alternativas, gabarito só após resposta, comentário revisado se houver) e no histórico do aluno (nível) | Não revela gabarito antes da resposta; limite de turnos; recusa temas fora do estudo |
| Comentários automáticos (11.2) | Saída estruturada: fundamentação, passo a passo, justificativa do gabarito, análise das incorretas, referências, dicas | Marcados “Gerado por IA”; status `rascunho` → revisão humana (professor/editor) → `publicado`; referências legais verificadas contra base de leis (Planalto) antes de publicar |
| Geração de questões (11.3) | Parâmetros (disciplina, assunto, dificuldade, perfil de banca, tipo, nº de alternativas) | Detecção de duplicidade (pgvector + similaridade textual), segundo modelo como “revisor adversarial” verificando gabarito único e ambiguidades, fila de validação humana; nunca publica automaticamente; `origem='ia_revisada'` |
| Recomendação (11.4) | **Heurística primeiro**: prioridade = devido no FSRS + peso do assunto no edital × (1 − domínio) + exploração de assuntos pouco vistos − penalidade por repetição recente | Explicável (“por que esta questão”); ML só com volume |
| Análise de editais (11.5) | Extrator atual (regras) + LLM para estruturar disciplinas, pesos, critérios e datas, **com trecho e página de origem** para cada item | Usuário valida antes de gerar plano; documento tratado como dado (prompt injection) |

## 3. Controle de custos (11.6)

- Cotas por plano em `planos.limites.ia` (interações/mês, tokens/mês) e por recurso.
- `uso_ia` registra cada chamada com custo calculado por tabela de preços versionada.
- Orçamento global mensal com alerta a 50/80/100% e corte automático de recursos não essenciais.
- Cache: comentários e explicações “padrão” de uma questão são gerados uma vez e reutilizados (custo marginal ~0 por usuário).
- Rate limit: ex. 10 requisições/min e 100/dia por usuário no tutor.
- Proteção contra abuso: limite de tamanho de entrada, detecção de uso fora de escopo, bloqueio por padrão anômalo.

## 4. Revisão espaçada: escolha do algoritmo

| Algoritmo | Prós | Contras |
|---|---|---|
| Intervalos fixos (atual: 1/3/5/10/15 dias) | Simples | Não se adapta ao aluno nem ao item |
| SM-2 | Simples, conhecido | Fator de facilidade instável (“ease hell”), pior precisão |
| **FSRS (v5/v6)** | Modelo de memória (estabilidade, dificuldade, recuperabilidade) com melhor precisão de previsão em benchmarks públicos; parâmetros padrão funcionam sem dados; otimizável por usuário quando houver ~1.000 revisões; implementações abertas (MIT) | Um pouco mais complexo |

**Escolha: FSRS** com parâmetros padrão, retenção desejada configurável (padrão 0,9). Para questões objetivas, a nota é derivada do resultado e do tempo (errou → *Again*; acertou devagar → *Hard*; acertou → *Good*; acertou rápido em repetição → *Easy*), com opção de o aluno ajustar. O Jardim existente vira a visualização da fila FSRS por assunto.

## 5. Inteligência educacional avançada (Fase 5)

| Técnica | Quando adotar | Pré-requisito de dados |
|---|---|---|
| Dificuldade empírica (% de acerto na 1ª tentativa) | Fase 3 | ≥ 30 respostas/questão |
| Índice de discriminação e análise de distratores | Fase 3–5 | ≥ 100–200 respostas/questão |
| Rasch / TRI (1PL→2PL) | Fase 5 | ≥ 200–500 respostas/item e sobreposição entre itens |
| Bayesian Knowledge Tracing | Fase 5 | Mapeamento questão→habilidade confiável |
| Testes adaptativos | Após TRI calibrada | Itens calibrados |

Qualquer estimativa de desempenho exibirá intervalo de incerteza e a frase “não é previsão de aprovação”.

## 6. Transparência

Todo conteúdo de IA é rotulado, com data, modelo e status de revisão; política de uso de IA na privacidade (dados enviados a provedores, sem uso para treino quando o contrato permitir, retenção).
