# 02 — Banco de dados

## 1. Esquema atual (fonte: `supabase/01_estrutura.sql`; produção não verificada)

| Tabela | Colunas-chave | Índices | RLS |
|---|---|---|---|
| `questoes` | `id text PK`, `dono uuid → auth.users` (null = oficial), `src` ('oficial'/'minha'), `area, banca, orgao, ano, cargo, prova, num, materia` (texto livre), `tipo` ('ME','CE'), `ctx, enun, alts jsonb, gab, img text[], fonte, obs, ordem` | `dono`, `(area, materia)` | select: oficial ou própria; insert/update/delete: só própria com `src='minha'` |
| `imagens` | `id text PK`, `dados text` (data URL base64) | PK | select para `authenticated` |
| `respostas` | PK `(user_id, questao_id)`, `marcada, acertou, acertos, erros, respondida_em` | `questao_id` | `for all` com `user_id = auth.uid()` |
| `estado_usuario` | `user_id PK`, `dados jsonb` (perfil, tema, editais completos), `atualizado_em bigint` | PK | `for all` próprio |
| view `desempenho_por_materia` | agregação por área/matéria | — | `security_invoker = true` (correto) |
| função `carregar_oficiais(jsonb, jsonb)` | upsert de oficiais e imagens | — | `security definer`, `search_path=public`, só a 1ª conta |

Pontos positivos: RLS em todas as tabelas; `(select auth.uid())` (boa prática de desempenho); `security_invoker` na view; `search_path` fixo na função; `revoke` do `anon`.

## 2. Problemas do modelo

| ID | Problema | Consequência |
|---|---|---|
| DB-01 | Questões oficiais e gabaritos legíveis por qualquer `authenticated` | Sem controle de plano; raspagem (P0) |
| DB-02 | `respostas` guarda só a última tentativa; correção vem do cliente | Sem histórico, estatística falsificável |
| DB-03 | Taxonomia (banca, órgão, cargo, matéria) em texto livre; sem assunto/subassunto | Duplicidade (“Direito Constitucional” × “Dir. Constitucional”), filtros lentos |
| DB-04 | `id text` de questão escolhido pelo cliente | Sequestro de IDs oficiais (D-08) |
| DB-05 | Imagens base64 no banco | Banco e egress inflados |
| DB-06 | `estado_usuario.dados` sem limite de tamanho | Abuso de armazenamento |
| DB-07 | Sem chaves para tipos novos (múltiplas respostas, discursiva), anulada, desatualizada, gabarito preliminar/definitivo, licença | Escopo do briefing não suportado |
| DB-08 | Sem índices de busca textual | Busca só no cliente |
| DB-09 | Admin = 1ª linha de `auth.users` | Se a 1ª conta for apagada, a próxima vira admin |

## 3. Modelo alvo (conceitual, adaptado ao existente)

Princípio: **evoluir `questoes` em vez de criar outra tabela**, adicionando colunas e tabelas de referência, com migração que preserva os 611 registros e os IDs atuais.

### 3.1 Referências e taxonomia
- `bancas(id, nome, sigla)`, `orgaos(id, nome, sigla, uf, esfera)`, `cargos(id, nome, escolaridade, area_atuacao)`, `concursos(id, orgao_id, banca_id, ano, edital_url)`, `provas(id, concurso_id, cargo_id, nome, data, tipo_caderno)`
- `disciplinas(id, nome, slug)`, `assuntos(id, disciplina_id, pai_id null, nome, caminho ltree opcional)` — árvore disciplina → assunto → subassunto.
- `textos_base(id, conteudo, fonte)` — textos compartilhados entre questões.

### 3.2 Questões
- `questoes` ganha: `prova_id`, `disciplina_id`, `tipo` ampliado (`ME`, `CE`, `MULTIPLA`, `DISCURSIVA`), `texto_base_id`, `enunciado_md` (Markdown + LaTeX), `situacao` (`ativa`, `anulada`, `desatualizada`, `rascunho`, `em_revisao`), `dificuldade` (calculada), `origem` (`oficial_publica`, `licenciada`, `autoral`, `ia_revisada`, `usuario`), `licenca`, `autorizacao_ref`, `criada_por`, `revisada_por`, `versao`, `tsv tsvector generated`.
- `alternativas(id, questao_id, letra, texto_md, correta bool, explicacao_md)` — permite múltiplas corretas e explicação por alternativa (substitui `alts jsonb` gradualmente; manter `alts` como view de compatibilidade).
- `gabaritos(questao_id, tipo 'preliminar'|'definitivo', resposta, publicado_em, fonte_url)`.
- `questao_assuntos(questao_id, assunto_id)` — N:N.
- `questao_midias(questao_id, storage_path, tipo, alt_text, ordem)` — substitui `imagens`.
- `questao_referencias(questao_id, tipo 'lei'|'livro'|'norma'|'jurisprudencia', citacao, url)`.
- `questao_versoes` (histórico de alterações via trigger).

### 3.3 Usuário e estudo
- `perfis(user_id PK, nome, foto_path, papel, criado_em, aceitou_termos_em, versao_termos)`; papel ∈ `admin, editor, professor, moderador, suporte, estudante`.
- `tentativas(id bigint identity, user_id, questao_id, resposta, correta, tempo_ms, origem 'livre'|'caderno'|'simulado'|'revisao', contexto_id, criada_em)` — **append-only, inserida só por RPC**; particionada por mês quando passar de ~50 M linhas.
- `respostas` vira **resumo** por (user, questão): última resposta, nº de tentativas, 1ª tentativa correta, último acerto, mantido por trigger.
- `favoritos(user_id, questao_id)`, `anotacoes(user_id, questao_id, texto)`.
- `cadernos(id, dono, nome, descricao, filtros jsonb, publico, auto_incluir)`, `caderno_questoes(caderno_id, questao_id, ordem)`, `caderno_execucoes(id, caderno_id, user_id, iniciada_em)`.
- `simulados(id, criador, regras jsonb (penalidade, pesos, tempo), publico)`, `simulado_questoes`, `simulado_tentativas(id, simulado_id, user_id, inicio, fim, nota, estado jsonb)`.
- `revisoes_fsrs(user_id, questao_id, estabilidade, dificuldade, devido_em, ultima_revisao, repeticoes, lapsos)`; o mesmo para assuntos do edital.
- `editais`, `edital_disciplinas`, `edital_assuntos`, `sessoes_estudo` — normalização gradual do `estado_usuario.dados`.
- `planos_estudo(id, user_id, concurso_id, data_prova, disponibilidade jsonb, gerado_em)`, `plano_itens`.

### 3.4 Comunidade
- `comentarios(id, questao_id, autor, pai_id, texto_md, tipo 'professor'|'comunidade'|'ia', status, criado_em)`, `comentario_votos`, `denuncias(id, alvo_tipo, alvo_id, autor, motivo, status)`, `bloqueios(user_id, bloqueado_id)`.

### 3.5 Comercial e operação
- `planos(id, nome, preco_centavos, periodicidade, limites jsonb, ativo)` — editável pelo admin.
- `assinaturas(id, user_id, plano_id, status, provedor, provedor_id, inicio, fim_periodo, cancela_no_fim)`.
- `eventos_pagamento(id, provedor, evento_id UNIQUE, tipo, payload jsonb, processado_em)` — idempotência de webhook.
- `cupons`, `indicacoes`.
- `uso_ia(id, user_id, recurso, modelo, tokens_in, tokens_out, custo_micro_usd, cache_hit, criado_em)`, `cotas_uso(user_id, recurso, periodo, usado)`.
- `notificacoes`, `logs_auditoria(id, ator, acao, alvo, antes jsonb, depois jsonb, ip, criado_em)`.
- `importacoes(id, arquivo_path, status, relatorio jsonb)`, `importacao_itens` (staging antes de publicar).

## 4. Índices e busca

| Consulta | Índice |
|---|---|
| Filtros combinados (disciplina, banca, ano, situação) | B-tree compostos parciais: `(disciplina_id, situacao, id)`, `(banca_id, ano)`; filtros por FK |
| Assunto | `questao_assuntos(assunto_id, questao_id)` |
| Busca textual | `tsv tsvector` gerado com dicionário `portuguese` + `unaccent` (via config própria) + índice **GIN** |
| Busca aproximada/erros de digitação | `pg_trgm` com GIN em `enunciado` (só se a FTS não bastar) |
| Respondidas/erradas pelo usuário | `respostas(user_id, questao_id)` (PK) e parcial `respostas(user_id) where ultima_correta = false` |
| Paginação | **keyset** (`where id > $cursor order by id limit 20`), nunca `offset` alto |
| Semelhantes / semântica | `pgvector` (HNSW) **só na Fase 4**, quando houver texto limpo e caso de uso (recomendação de semelhantes, deduplicação) |

“Não respondidas” com filtro: `not exists (select 1 from respostas r where r.user_id = auth.uid() and r.questao_id = q.id)` — eficiente com a PK.

## 5. Segurança no banco (resumo)

- Tabelas de conteúdo pago num schema não exposto (`app`) ou sem `grant select` para `authenticated`; acesso por RPCs `security definer` que aplicam plano e cota, com `search_path = ''` e nomes qualificados.
- `tentativas` sem política de `insert` para `authenticated`; só a RPC `responder()` insere.
- Papéis em `perfis.papel` (não no JWT editável pelo usuário); `app_metadata` só pode ser alterado pelo service role. Função `tem_papel(text)` estável usada nas políticas.
- Limites: `check (pg_column_size(dados) <= 512*1024)` em `estado_usuario`; cotas de questões próprias por plano.
- `logs_auditoria` via trigger em tabelas administrativas.

## 6. Migrações, backups e recuperação

- Migrar para **Supabase CLI**: `supabase/migrations/<timestamp>_nome.sql`; o `01_estrutura.sql` atual vira a migração base (`0001_base.sql`) após `supabase db pull` do banco real (que precisa ser feito pelo dono, pois este ambiente não acessa o Supabase).
- Toda migração: aditiva primeiro (expand), código passa a usar, limpeza depois (contract). Nenhuma remoção sem autorização.
- Backups: plano Pro inclui backup diário (7 dias). PITR custa US$ 100/mês por 7 dias de retenção: adotar quando houver receita. Adicionalmente `pg_dump` semanal criptografado para armazenamento externo e **teste de restauração mensal** em homologação.

## 7. Primeira migração proposta (Fase 1, não aplicada)

1. `perfis` + `papel`; substituir regra “1ª conta” por `tem_papel('admin')`.
2. Correção de D-08: `check (src = 'oficial' or id like 'u-%')` e upsert oficial que falha se `dono is not null`.
3. `tentativas` + RPC `responder(questao_id, resposta, tempo_ms)` que corrige no servidor e atualiza `respostas`.
4. RPC `buscar_questoes(filtros jsonb, cursor, limite)` sem gabarito; revogar `select` direto em `questoes` oficiais (após o app migrar).
5. Colunas `origem`, `licenca`, `situacao` em `questoes` com valores padrão para as 611 existentes (`oficial_publica`, `a_validar`, `ativa`).
6. Limite de tamanho em `estado_usuario.dados`.
