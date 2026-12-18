# 00 — Diagnóstico atual (Fase 0)

Data da auditoria: 18/12/2026 · Commit auditado: `1d2d9f1` (branch `main`)

## 1. Escopo e limitações da análise

| Item | Analisado? | Observação |
|---|---|---|
| Repositório `atnee/cp` (todos os arquivos) | Sim | 1 HTML (3.200 linhas), 6 SQL, 1 JSON de questões |
| Esquema Supabase | Parcial | Lido a partir de `supabase/01_estrutura.sql`. **Não houve acesso ao projeto real** (`wdrmgxennmrtgjbldznz.supabase.co` é bloqueado pela rede deste ambiente, HTTP 403). Não foi possível confirmar se o banco em produção é idêntico ao arquivo, nem ver configurações de Auth, plano, backups, logs ou Storage. |
| Site publicado (GitHub Pages) | Não | `atnee.github.io` também bloqueado. Nenhum teste em navegador contra o backend real. |
| Scripts de extração (Python) | Parcial | Existem só na pasta do projeto (`site-estudos/fontes/`), fora do repositório. |
| Dependências | Sim | Não há `package.json`; dependências são scripts de CDN. |
| Testes de carga / desempenho medidos | Não | Todas as estimativas de capacidade neste diretório são **teóricas** e precisam de teste de carga. |

## 2. Resumo executivo

A base atual é um **aplicativo pessoal de estudos bem acabado para um único usuário**, não uma plataforma SaaS. Os pontos fortes são reais: interface em português cuidadosa, escape de HTML consistente (sem XSS evidente), RLS ativo em todas as tabelas, extrator de editais em PDF funcional e um módulo de revisão (Jardim) original.

Porém, **seis problemas P0 impedem a comercialização hoje**:

1. **Todo o banco de questões, com gabaritos, está público** no repositório GitHub público (`dados/questoes.json`, `supabase/02–06`). Qualquer pessoa baixa o produto inteiro sem cadastro.
2. **Qualquer conta gratuita lê todas as questões e gabaritos direto pela API REST** (política `ler questoes`). Não há como limitar plano gratuito no servidor.
3. **Não existe modelo de papéis, planos, assinaturas ou pagamentos.** O “administrador” é implicitamente a primeira conta criada no `auth.users`.
4. **Origem e licença das questões não são registradas**, e a ajuda do importador orienta o usuário a colar texto do QConcursos.
5. **Não há termos de uso, política de privacidade, exclusão de conta nem processo LGPD.**
6. **Não há testes, CI, ambientes separados nem migrações versionadas** (SQL colado à mão no painel).

Maturidade média ponderada da plataforma frente ao objetivo SaaS: **~14%** (ver seção 6).

## 3. Arquitetura existente (resumo — detalhes em 01_ARQUITETURA.md)

- **Frontend:** `index.html` único, ~200 KB, JavaScript puro (sem framework, sem build), CSS próprio com variáveis. Renderização por template strings + `innerHTML`, delegação de eventos por `data-act`.
- **Backend:** Supabase acessado com `fetch` direto (sem `supabase-js`): Auth (e-mail/senha), PostgREST, uma função `security definer`. Sem Edge Functions, sem Storage.
- **Dados:** 4 tabelas (`questoes`, `imagens`, `respostas`, `estado_usuario`) + 1 view. Editais, disciplinas, histórico de estudos e perfil ficam num único `jsonb` por usuário.
- **Hospedagem:** GitHub Pages (repositório público).
- **CDNs externas:** `cdn.tailwindcss.com` (Play CDN, praticamente não usado), Google Fonts, `cdnjs` (pdf.js 3.11).

## 4. Inventário de funcionalidades

### 4.1 Efetivamente implementadas (verificado no código e com integração ao backend)

| Funcionalidade | Evidência |
|---|---|
| Cadastro, login, recuperação e troca de senha | `index.html:2720-2840` (`sbAuth`, `authSubmit`, `authFromHash`) |
| Renovação de sessão (refresh token) | `sbRefresh`, `sbToken` (`index.html:2733-2745`) |
| Leitura do banco oficial (611 questões, 96 figuras) | `loadBank` (`index.html:2327`) |
| Filtros por área, banca, prova, matéria, situação (não resolvida/errei/acertei) e busca textual | `qFiltered`, `qMatch` (`index.html:2397-2415`), em memória |
| Resolver ME e CE com correção imediata e “Refazer” | `qCard`, `qAnswer` (`index.html:2431, 2667`) |
| Contagem de acertos/erros por questão (última resposta + contadores) | tabela `respostas` |
| Questões próprias do usuário (colar texto ou JSON) com validação de gabarito | `parseQuestions` (`index.html:2494`) |
| Importação de edital (texto ou PDF via pdf.js), separação por cargo | `parseEdital`, `pdfToText` (`index.html:1280-1394`) |
| Checklist de assuntos com status, anotações, domínio | `viewDisciplinas` |
| Registro de estudos com nível e próxima revisão | `viewRegistrar`, `registerStudy` |
| Jardim de revisões (intervalos fixos 1/3/5/10/15 dias) | `LEVELS` (`index.html:611`), `gardenCandidates` |
| Tracker/calendário com mapa anual e sequência | `viewTracker`, `streakOf` |
| Sincronização entre dispositivos (merge por questão, “mais novo vence” no estado) | `syncPull`/`syncPush` (`index.html:2868-2947`) |
| Backup/restauração em JSON | `exportBackup`, `importBackupFile` |
| Modo claro/escuro | `applyTheme` |
| Carga das questões oficiais pelo site (só 1ª conta) | `seedBank` + `carregar_oficiais()` |

### 4.2 Parcialmente implementadas

| Funcionalidade | O que falta |
|---|---|
| Banco de questões | Só ME e CE; sem múltiplas respostas, discursivas, LaTeX, textos compartilhados normalizados, anuladas/desatualizadas, gabarito preliminar×definitivo, comentários, assunto/subassunto, escolaridade, dificuldade. Taxonomia em texto livre. |
| Questões com imagem | Funciona, mas a figura é um recorte da prova em base64 no Postgres e substitui o enunciado inteiro (sem texto pesquisável nem acessível em 225 das 611 questões). |
| Histórico de tentativas | Só a **última** resposta + contadores; sem tempo, sem cada tentativa. |
| Caderno de erros | Existe filtro “Errei”; sem priorização, motivo do erro ou repetição espaçada por questão. |
| Revisão espaçada | Existe por **assunto do edital**, com intervalos fixos e nível autoavaliado; não por questão, sem SM-2/FSRS. |
| Estatísticas | Painel de estudo por horas/assuntos; desempenho em questões não aparece no painel (a view `desempenho_por_materia` existe mas não é usada pelo site). |
| Acessibilidade | Boas bases (ARIA, foco em diálogos, alvos de 44 px, `prefers-reduced-motion`); sem auditoria WCAG nem testes. |
| Administração | Apenas a função `carregar_oficiais` restrita à 1ª conta. |

### 4.3 Ausentes

Cadernos personalizados · Simulados · Favoritos · Anotações por questão · Comentários (professor/comunidade) · Estatística da comunidade e distribuição de respostas · Denúncia de erro · Cronômetro por questão · Atalhos de teclado na resolução · Modo foco · Ajuste de fonte · Plano de estudos gerado · IA (tutor, comentários, geração, editais, recomendação) · Papéis e permissões · Painel administrativo · Planos, assinaturas, pagamentos, cupons · Landing page, SEO · Termos, privacidade, LGPD · Notificações · Gamificação social · Testes, CI/CD, ambientes · Monitoramento e logs · Pipeline de importação administrativo dentro do repositório.

## 5. Problemas encontrados (classificados)

Detalhes de segurança em `03_AUDITORIA_SEGURANCA.md`; esforço em pessoa-dia (PD) de um desenvolvedor sênior.

| ID | Prior. | Problema | Evidência / local | Impacto | Solução | Esforço |
|---|---|---|---|---|---|---|
| D-01 | **P0** | Banco completo com gabaritos público no GitHub | `dados/questoes.json` (1,6 MB), `supabase/02..06_*.sql`; repo `atnee/cp` é `public` | Produto pode ser copiado sem custo; exposição jurídica de republicar provas | Tornar repo privado ou remover dados do repo; carga via pipeline administrativo; reescrever histórico git se necessário (com autorização) | 0,5–1 PD |
| D-02 | **P0** | Toda conta autenticada lê todas as questões e gabaritos | `01_estrutura.sql` política `ler questoes` `using (dono is null or …)`; `loadBank` baixa tudo com `gab` | Impossível plano gratuito limitado; raspagem trivial | Remover `select` direto em `questoes`; RPCs `buscar_questoes` paginada sem gabarito + `responder()` que devolve gabarito; cotas por plano | 4–6 PD |
| D-03 | **P0** | Sem papéis, planos, assinaturas, pagamentos | Ausência de tabelas; admin = 1ª conta em `carregar_oficiais` | Não há como cobrar nem administrar | Tabelas `perfis`, `papeis`, `planos`, `assinaturas`, `eventos_pagamento`; checagem no servidor | 8–12 PD |
| D-04 | **P0** | Origem/licença das questões não registradas; importador cita QConcursos | `questoes` sem coluna de licença; `QIMP_HELP` (`index.html:2492`) | Risco jurídico ao vender | Colunas `origem`, `licenca`, `autorizacao`; remover menção a concorrente; validação jurídica | 1 PD + jurídico |
| D-05 | **P0** | Sem termos, privacidade, exclusão/exportação de conta | Ausência | Exigência LGPD e de meios de pagamento | Páginas legais + RPC de exclusão + exportação | 3–4 PD + jurídico |
| D-06 | **P0** | Sem testes, CI, ambientes e migrações versionadas | Repo sem testes; SQL colado manualmente | Toda mudança arrisca produção | Supabase CLI (migrations), projeto de homologação, GitHub Actions, testes de RLS (pgTAP) e E2E (Playwright) | 4–6 PD |
| D-07 | P1 | Correção feita no cliente; `acertou/acertos/erros` gravados pelo navegador | `ansToRow`, `syncPush` → `respostas` com `for all` | Estatísticas e futuros rankings falsificáveis | Tabela `tentativas` só via RPC `responder()` que corrige no servidor | 2–3 PD |
| D-08 | P1 | Usuário pode “sequestrar” IDs de questões oficiais futuras | `criar minhas` aceita qualquer `id`; `carregar_oficiais` faz upsert sem corrigir `dono/src` | Questão oficial fica privada de um usuário e some para os demais | IDs gerados no servidor (uuid) para questões de usuário; upsert oficial recusa conflito com `dono` não nulo | 0,5 PD |
| D-09 | P1 | Banco inteiro + todas as imagens baixados a cada login; filtro no cliente | `loadBank` (`index.html:2327`) | ~1,6 MB hoje; inviável acima de ~5–10 mil questões | Busca paginada no servidor (keyset), filtros indexados, imagens por URL | 4–5 PD (com D-02) |
| D-10 | P1 | Imagens em base64 dentro do Postgres | tabela `imagens.dados text` (média ~10 KB) | Infla banco e egress; sem cache de CDN | Supabase Storage + URL assinada/pública com cache | 1–2 PD |
| D-11 | P1 | Sem histórico de tentativas nem tempo | PK `respostas(user_id, questao_id)` | Inviabiliza dashboard de 1ª tentativa, caderno de erros inteligente, FSRS, TRI | Tabela `tentativas` (append-only, particionável) + `respostas` como resumo | 2 PD |
| D-12 | P1 | Sem limites de tamanho/quantidade por usuário | `estado_usuario.dados jsonb` (inclui foto em data URL e editais); questões próprias ilimitadas | Abuso de armazenamento e custo | `check (pg_column_size(dados) < N)`, cotas por plano, foto no Storage | 1 PD |
| D-13 | P1 | Taxonomia em texto livre, sem assunto/subassunto | `questoes.area/materia/banca/orgao/cargo text` | Filtros inconsistentes, duplicidades, sem escala | Tabelas de referência + FKs + árvore de assuntos | 3–4 PD |
| D-14 | P1 | Tailwind Play CDN em produção (não usado) e pdf.js sem SRI; sem CSP | `index.html:13`, `PDFJS` (`:610`) | ~300 KB de JS inútil; risco de cadeia de suprimentos com tokens em `localStorage` | Remover Tailwind CDN; empacotar pdf.js; CSP restritiva | 0,5–1 PD |
| D-15 | P1 | Monólito de 3.200 linhas em um arquivo, sem build nem módulos | `index.html` | Evolução lenta, conflitos, sem testes unitários | Vite + módulos ES (+ TypeScript gradual), sem reescrever | 3–5 PD |
| D-16 | P1 | Auth fraca para venda: senha mínima 6, sem CAPTCHA, sem MFA para admin | `authSubmit`; configs do Auth não verificáveis | Contas falsas em massa, credential stuffing | Senha ≥ 10 + checagem de vazamento, Turnstile/hCaptcha, MFA obrigatório para staff | 1–2 PD |
| D-17 | P1 | Backups e plano Supabase desconhecidos | Sem acesso ao painel | Perda de dados irreversível no plano Free | Plano Pro (backup diário) e rotina de restauração testada | 0,5 PD + custo |
| D-18 | P2 | Conflito de sincronização decidido pelo relógio do cliente | `remote.at > localAt` com `Date.now()` | Relógio errado pode sobrescrever edital inteiro | Versão incremental no servidor ou merge por entidade | 2 PD |
| D-19 | P2 | Editais/histórico em um único `jsonb` | `estado_usuario` | Sem consultas, sem análise, conflito por documento inteiro | Normalizar gradualmente (editais, assuntos, sessões de estudo) | 4–6 PD |
| D-20 | P2 | 225 questões só como imagem (sem texto) | `img` + `imgOnly` em `qCard` | Sem busca, sem leitor de tela, sem IA sobre o texto | Transcrever texto (OCR + revisão), manter imagem só para figuras | variável |
| D-21 | P2 | Sem monitoramento de erros e de uso | Ausência | Falhas invisíveis | Sentry (frontend) + logs do Supabase | 1 PD |
| D-22 | P2 | Sem paginação acessível/teclado na resolução | `qCard` sem atalhos | UX inferior a concorrentes | Atalhos (A–E, C/E, Enter, ←/→) | 1 PD |
| D-23 | P3 | Fonte Inter via Google Fonts | `index.html:12` | Transferência de IP a terceiro (LGPD) e latência | Hospedar fonte localmente | 0,2 PD |

## 6. Maturidade por módulo (0–100%)

Critério objetivo, 5 dimensões de 20 pontos cada: **(I)** interface existe e cobre o escopo pedido; **(B)** integração real com o backend; **(S)** regras de negócio e segurança aplicadas no servidor; **(T)** testes automatizados; **(O)** pronto para operação (limites, monitoramento, documentação). Pontuação é relativa ao escopo pedido no briefing, não ao que o app se propôs a fazer.

| Módulo | I | B | S | T | O | Total | Evidência principal |
|---|---|---|---|---|---|---|---|
| Autenticação | 16 | 18 | 8 | 0 | 4 | **46%** | Fluxos completos; sem MFA/CAPTCHA; sem testes |
| Banco de questões (conteúdo e modelo) | 8 | 12 | 2 | 0 | 2 | **24%** | 611 questões, 2 tipos, taxonomia livre, gabarito exposto |
| Resolução de questões | 8 | 8 | 0 | 0 | 2 | **18%** | Correção imediata; correção no cliente; sem tempo/favoritos/notas |
| Filtros e busca | 8 | 4 | 2 | 0 | 0 | **14%** | 4 filtros + texto, todos no cliente |
| Questões do usuário (importação) | 12 | 14 | 8 | 0 | 2 | **36%** | Parser testado manualmente; RLS ok; falha D-08 |
| Pipeline de importação administrativo | 2 | 6 | 4 | 0 | 0 | **12%** | Scripts fora do repo + RPC da 1ª conta |
| Editais (PDF) | 14 | 8 | 8 | 0 | 2 | **32%** | Extrator funcional; dados em jsonb; sem validação de trechos |
| Checklist / plano manual | 12 | 8 | 8 | 0 | 2 | **30%** | Sem geração automática de cronograma |
| Revisão espaçada | 8 | 6 | 6 | 0 | 0 | **20%** | Intervalos fixos por assunto |
| Caderno de erros | 2 | 2 | 0 | 0 | 0 | **4%** | Só filtro “Errei” |
| Dashboard de desempenho | 8 | 4 | 4 | 0 | 0 | **16%** | Painel de horas/assuntos; nada de questões |
| Sincronização | 14 | 14 | 8 | 0 | 4 | **40%** | Funciona; relógio do cliente |
| Cadernos | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Simulados | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Comunidade / comentários | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Gamificação | 6 | 2 | 0 | 0 | 0 | **8%** | Sequência e jardim individuais |
| IA | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Papéis e painel administrativo | 0 | 2 | 2 | 0 | 0 | **4%** | Só `carregar_oficiais` |
| Assinaturas e pagamentos | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Landing page e SEO | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| LGPD e licenciamento | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Design system | 10 | — | — | 0 | 4 | **35%**¹ | Tokens CSS consistentes, sem documentação/componentização |
| Responsividade e acessibilidade | 12 | — | — | 0 | 2 | **35%**¹ | 8 media queries, ARIA, 44 px; não testado em dispositivos |
| Testes e CI/CD | 0 | 0 | 0 | 0 | 0 | **0%** | — |
| Monitoramento | 0 | 0 | 0 | 0 | 0 | **0%** | — |

¹ Módulos sem backend: nota = (I + T + O) normalizada para 100.

**Média simples: ~15%.** A nota baixa reflete a distância até o escopo SaaS pedido, não a qualidade do que existe.

## 7. Avaliação da preparação comercial

**Não está pronta.** Bloqueios: D-01 a D-06. Estimativa para um MVP comercial mínimo e seguro (Fases 1 e 2 do roadmap): **~55–75 pessoa-dia** de um desenvolvedor sênior, sem contar produção de conteúdo licenciado e validação jurídica. Ver `04_ROADMAP.md` e `11_CHECKLIST_LANCAMENTO.md`.

O maior risco do negócio **não é técnico, é de conteúdo**: 611 questões em 2 áreas não competem com bancos de centenas de milhares de questões. A estratégia comercial (ver `07_MODELO_COMERCIAL.md`) precisa nichar (ex.: Engenharia Elétrica para concursos) e apostar em diferenciais de método (revisão, plano, IA com fontes) em vez de volume.

## 8. Recomendações de diferenciação competitiva

1. **Nicho primeiro:** Engenharias e áreas técnicas são mal atendidas por comentários de qualidade nos grandes bancos. Começar por Engenharia Elétrica (já há 267 questões) e Direito para OAB.
2. **Edital como centro do produto:** o extrator de edital já existe e é raro. Ligar edital → assuntos → questões → plano → revisão é o diferencial mais defensável.
3. **Revisão espaçada por questão e por assunto (FSRS)**, com o Jardim como metáfora visual própria (identidade única, não copiada).
4. **IA com fundamentação verificável:** comentários com citação de lei/norma e marcação explícita “gerado por IA, revisado por humano”.
5. **Transparência estatística:** separar 1ª tentativa de repetições; nunca prometer aprovação.
6. **Conteúdo licenciado/autoral** com proveniência visível, o que vira argumento de confiança.
