# 06 — Design System

> **Vigente desde 22/12/2026: sistema Gabariva.** Marca em `assets/marca.js`; cores, tipografia, espaçamento, raios e estados em `assets/gabariva.css`. Use só as variáveis semânticas (`--acao`, `--texto`, `--superficie`, `--sucesso`…); os nomes antigos (`--accent`, `--glass`…) são apelidos de transição. Navegação em `TABS` (index.html). O teste `tests/e2e/gabariva_visual.test.mjs` reprova contraste abaixo de 4,5:1, botão menor que 44 px e rolagem lateral. As seções abaixo registram a avaliação e a proposta anteriores.

## 1. Avaliação crítica do front-end atual

**Pontos fortes (preservar):**
- Tokens CSS (`:root` e `:root[data-mode=light]`) para cores, superfícies, estados e gráficos — base real de um design system.
- Alvos de toque de 44 px (`.btn`, `.nav-btn`), foco visível (`--focus`), diálogos com `role="alertdialog"`, retorno de foco, `prefers-reduced-motion`.
- Linguagem em português claro, mensagens de erro específicas (ex.: login), estados vazios presentes.
- Identidade própria (Jardim/pomar isométrico) que não imita concorrentes.

**Problemas:**

| ID | Problema | Evidência | Correção |
|---|---|---|---|
| UX-01 | Contraste insuficiente de `--faint` no modo claro | `#7880a6` sobre `#f7f7ff` = **3,62:1** e sobre `#dde5fb` = **3,07:1** (WCAG AA exige 4,5:1 para texto normal). No escuro, `#7e88b5` sobre `#121a45` = 4,82:1 (passa) | Escurecer para ~`#5f6890` no claro |
| UX-02 | Visual “vidro sobre degradê” pesado para longas sessões de leitura | `backdrop-filter`, glows, gradiente | Superfícies sólidas na tela de resolução; vidro só em áreas de navegação |
| UX-03 | Questões com imagem substituem o texto (225/611) | `imgOnly` em `qCard` | Texto transcrito + figura só quando necessária; zoom na imagem |
| UX-04 | Lista de 10 cartões por página com re-render total | `QPER = 10`, `renderView()` | Modo “uma questão por vez” com navegação e pré-carregamento |
| UX-05 | Sem atalhos, cronômetro, favoritos, notas, fonte ajustável | `qCard` | Itens B-040 a B-044 |
| UX-06 | Sem skeleton loading; só texto “Carregando…” | `viewQuestoes` | Skeletons por componente |
| UX-07 | Navegação mistura estudo do edital e banco de questões sem hierarquia clara para um produto SaaS | `renderSide` | Nova IA de navegação (abaixo) |
| UX-08 | Sem onboarding: usuário novo cai em “importe um edital” | `viewWelcome` | Onboarding de 3 passos: objetivo → área/banca → primeira questão em < 60 s |
| UX-09 | Fonte Inter de terceiro e Tailwind não usado | `index.html:12-13` | Fonte local; remover Tailwind |

## 2. Princípios

1. **Leitura em primeiro lugar**: a tela de resolução é o produto; tipografia e espaçamento priorizam textos longos (jurídicos).
2. **Calma e foco**: microinterações discretas (≤ 200 ms), sem confetes nem pressão.
3. **Consistência por tokens**: nenhuma cor/espaço “solto” no CSS.
4. **Acessível por padrão**: WCAG 2.2 AA (contraste, foco, alvos ≥ 24 px — usamos 44 px —, sem dependência só de cor para certo/errado).
5. **Identidade própria**: manter o roxo como acento e o Jardim como metáfora de revisão; evitar layouts de concorrentes.

## 3. Tokens (proposta, evolução dos atuais)

| Categoria | Tokens |
|---|---|
| Cor — superfícies | `--surface-0` (fundo), `--surface-1` (cartão), `--surface-2` (elevado), `--border`, `--border-strong` |
| Cor — texto | `--text`, `--text-muted` (≥ 4,5:1), `--text-subtle` (≥ 4,5:1; substitui `--faint`) |
| Cor — marca | `--accent` `#7c3aed`, `--accent-hover`, `--accent-soft`, `--on-accent` (5,7:1 com branco) |
| Cor — semânticas | `--success`, `--danger`, `--warning`, `--info` + pares `*-bg` / `*-text` com contraste verificado |
| Cor — dados | `--c1…--c8` (já existentes) validados para daltonismo |
| Tipografia | Família: Inter auto-hospedada (fallback system-ui). Escala: 12 / 14 / 15 (base) / 17 / 20 / 26 / 32. Leitura de questão: 17 px, `line-height` 1,65, largura máx. 72ch |
| Espaçamento | Base 4 px: 4, 8, 12, 16, 20, 24, 32, 40, 56 |
| Raio | 8 (inputs), 12 (botões), 16 (cartões), 999 (chips) |
| Elevação | `--shadow-1`, `--shadow-2` (sem glow em superfícies de leitura) |
| Movimento | `--dur-fast` 120 ms, `--dur` 200 ms, `--ease` padrão; zerar com `prefers-reduced-motion` |

## 4. Componentes (inventário alvo)

| Componente | Existe hoje? | Ação |
|---|---|---|
| Botão (primário, secundário, fantasma, perigo; sm/md/lg) | Sim (`.btn*`) | Documentar estados (hover, foco, desabilitado, carregando) |
| Campo, select, textarea, checkbox, radio, switch | Parcial (`.input`) | Padronizar com rótulo, ajuda e erro |
| Cartão | Sim (`.card`) | Variante sólida para leitura |
| Chip/Tag | Sim | Variantes de filtro removível |
| Diálogo/Modal e Drawer | Sim | Já acessíveis; extrair componente |
| Toast | Sim | Adicionar `aria-live` consistente |
| Tabela | Não | Criar (admin) com ordenação, paginação, estado vazio |
| Gráficos (anel, barras, mapa de calor) | Sim (SVG próprio) | Padronizar legendas, rótulos acessíveis e tabela alternativa |
| Skeleton | Não | Criar |
| Estado vazio | Parcial | Componente com ilustração leve e ação |
| Paginação / navegação de questões | Parcial | Componente “Questão N de M” + atalhos |
| Alternativa de questão (ME/CE/múltipla, riscar alternativa) | Parcial (`.qopt`) | Adicionar “riscar” (eliminação visual) e estado múltiplo |
| Barra de progresso | Sim | OK |

## 5. Navegação proposta (app do estudante)

Sidebar (desktop) / barra inferior (mobile):
1. **Início** (o que fazer hoje: revisões devidas, meta, continuar)
2. **Questões** (busca e filtros)
3. **Cadernos**
4. **Simulados**
5. **Revisão** (Jardim + caderno de erros)
6. **Meu edital** (disciplinas, plano)
7. **Desempenho**
Rodapé: Conta, Plano, Ajuda.

## 6. Entrega

O design system será implementado em `/packages/ui` (CSS de tokens + componentes) e documentado com uma página estática de referência (sem Storybook inicialmente, para evitar dependências).
