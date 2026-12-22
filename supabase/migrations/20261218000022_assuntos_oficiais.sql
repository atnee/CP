-- =====================================================================
-- Migração 0022 — assuntos das questões oficiais (conteúdo da 0018)
-- ARQUIVO GERADO: edite dados/assuntos.json (dados) ou
-- supabase/scripts/assuntos_oficiais.modelo.sql (lógica) e rode
-- python3 supabase/scripts/gerar_assuntos.py
--
-- Cria os assuntos e classifica as questões oficiais que ainda não têm nenhum.
--   * A matéria é achada pelo nome, com os apelidos: vale também se já foi
--     renomeada ou mesclada. Assunto de mesmo nome no mesmo lugar é aproveitado.
--   * Questão que já tem assunto, que mudou de matéria ou que não está no banco
--     é pulada, sem erro.
--   * Só classifica uma vez: o marcador "assuntos_oficiais" em configuracoes (não
--     pública) impede que rodar de novo traga de volta o que a equipe retirou.
--     Ele guarda as questões que faltavam no banco; só essas entram depois.
--   * Banco sem as questões (ou nada para classificar): nada é feito nem marcado.
-- Depois de carregar mais questões:  select public.aplicar_assuntos_oficiais();
-- Para forçar (classifica de novo as que estão SEM nenhum assunto, inclusive as
-- que a equipe esvaziou):            select public.aplicar_assuntos_oficiais(true);
-- =====================================================================

-- caminho = "Pai > Filho"; ids separados por espaço. Interna.
create or replace function public.assuntos_oficiais_dados()
returns table (area text, materia text, caminho text, ids text)
language sql immutable set search_path = '' as $dados$ values
  ('Direito', 'Direito Administrativo', 'Princípios e fundamentos do Direito Administrativo',
   'ceb-justia-2024-dir-66 ceb-justia-2024-dir-67 ceb-justia-2024-dir-72 fgv-oab44-2025-dir-33'),
  ('Direito', 'Direito Administrativo', 'Organização administrativa',
   'ceb-justia-2024-dir-73 ceb-justia-2024-dir-74 fgv-oab46-2026-dir-32 fgv-oab44-2025-dir-30'),
  ('Direito', 'Direito Administrativo', 'Atos e poderes administrativos',
   'fgv-oab-2026-dir-30 ceb-justia-2024-dir-68 ceb-justia-2024-dir-70'),
  ('Direito', 'Direito Administrativo', 'Processo administrativo',
   'fgv-oab-2026-dir-31 ceb-justia-2024-dir-77 fgv-oab46-2026-dir-34'),
  ('Direito', 'Direito Administrativo', 'Agentes públicos',
   'ceb-justia-2024-dir-64 ceb-justia-2024-dir-65'),
  ('Direito', 'Direito Administrativo', 'Licitações e contratos > Licitação e contratação direta',
   'fgv-oab-2026-dir-33 fgv-tjmt-2024-dir-41 ceb-justia-2024-dir-75 fgv-oab46-2026-dir-30'),
  ('Direito', 'Direito Administrativo', 'Licitações e contratos > Contratos administrativos',
   'fgv-tjmt-2024-dir-46 fgv-oab44-2025-dir-32'),
  ('Direito', 'Direito Administrativo', 'Serviços públicos, concessões e PPP',
   'fgv-oab-2026-dir-34 fgv-tjmt-2024-dir-40 ceb-justia-2024-dir-69'),
  ('Direito', 'Direito Administrativo', 'Bens públicos e intervenção na propriedade',
   'fgv-oab-2026-dir-32 fgv-tjmt-2024-dir-42 fgv-oab46-2026-dir-31 fgv-oab44-2025-dir-30 fgv-oab44-2025-dir-31'),
  ('Direito', 'Direito Administrativo', 'Responsabilidade civil do Estado',
   'fgv-tjmt-2024-dir-45 ceb-justia-2024-dir-71'),
  ('Direito', 'Direito Administrativo', 'Improbidade administrativa e Lei Anticorrupção',
   'fgv-tjmt-2024-dir-43 fgv-tjmt-2024-dir-44 ceb-justia-2024-dir-76 fgv-oab46-2026-dir-33 fgv-oab44-2025-dir-34'),
  ('Direito', 'Direito Ambiental', 'Princípios do Direito Ambiental',
   'fgv-oab46-2026-dir-35'),
  ('Direito', 'Direito Ambiental', 'Unidades de conservação',
   'fgv-oab46-2026-dir-36'),
  ('Direito', 'Direito Ambiental', 'Licenciamento e estudos de impacto ambiental',
   'fgv-oab-2026-dir-35 fgv-oab44-2025-dir-35'),
  ('Direito', 'Direito Ambiental', 'Responsabilidade ambiental',
   'fgv-oab-2026-dir-36 fgv-oab44-2025-dir-36'),
  ('Direito', 'Direito Civil', 'Parte geral e LINDB',
   'ceb-justia-2024-dir-92'),
  ('Direito', 'Direito Civil', 'Parte geral e LINDB > Pessoas e direitos da personalidade',
   'fgv-oab-2026-dir-41 ceb-justia-2024-dir-93 ceb-justia-2024-dir-95 fgv-oab46-2026-dir-37'),
  ('Direito', 'Direito Civil', 'Parte geral e LINDB > Bens e bem de família',
   'fgv-tjmt-2024-dir-48 ceb-justia-2024-dir-94'),
  ('Direito', 'Direito Civil', 'Parte geral e LINDB > Fatos e negócios jurídicos',
   'fgv-tjmt-2024-dir-47 ceb-justia-2024-dir-96 ceb-justia-2024-dir-98 ceb-justia-2024-dir-99 fgv-oab46-2026-dir-40 fgv-oab44-2025-dir-39'),
  ('Direito', 'Direito Civil', 'Contratos',
   'fgv-tjmt-2024-dir-54 ceb-justia-2024-dir-91 fgv-oab46-2026-dir-40 fgv-oab46-2026-dir-41 fgv-oab46-2026-dir-42'),
  ('Direito', 'Direito Civil', 'Responsabilidade civil',
   'fgv-oab-2026-dir-38 ceb-justia-2024-dir-100'),
  ('Direito', 'Direito Civil', 'Direito das coisas',
   'fgv-oab-2026-dir-39 fgv-oab44-2025-dir-42'),
  ('Direito', 'Direito Civil', 'Direito de família',
   'fgv-oab-2026-dir-37 fgv-oab-2026-dir-42 fgv-oab46-2026-dir-38 fgv-oab44-2025-dir-37 fgv-oab44-2025-dir-41'),
  ('Direito', 'Direito Civil', 'Direito das sucessões',
   'fgv-tjmt-2024-dir-52 fgv-oab46-2026-dir-39 fgv-oab44-2025-dir-40'),
  ('Direito', 'Direito Civil', 'Proteção de dados pessoais (LGPD)',
   'fgv-oab-2026-dir-40 fgv-tjmt-2024-dir-50 fgv-oab44-2025-dir-38'),
  ('Direito', 'Direito Constitucional', 'Teoria da Constituição e hermenêutica',
   'fgv-oab-2026-dir-13 fgv-tjmt-2024-dir-36 fgv-oab44-2025-dir-15'),
  ('Direito', 'Direito Constitucional', 'Direitos e garantias fundamentais > Direitos individuais e remédios constitucionais',
   'fgv-oab-2026-dir-15 ceb-justia-2024-dir-51 ceb-justia-2024-dir-52 ceb-justia-2024-dir-55 fgv-oab46-2026-dir-11 fgv-oab44-2025-dir-16'),
  ('Direito', 'Direito Constitucional', 'Direitos e garantias fundamentais > Nacionalidade',
   'fgv-oab-2026-dir-16 fgv-tjmt-2024-dir-34'),
  ('Direito', 'Direito Constitucional', 'Direitos e garantias fundamentais > Direitos políticos e partidos políticos',
   'fgv-tjmt-2024-dir-35 ceb-justia-2024-dir-57'),
  ('Direito', 'Direito Constitucional', 'Direitos sociais e ordem social',
   'fgv-tjmt-2024-dir-37 ceb-justia-2024-dir-54 fgv-oab44-2025-dir-11'),
  ('Direito', 'Direito Constitucional', 'Organização do Estado',
   'fgv-oab-2026-dir-12 fgv-oab-2026-dir-15 fgv-tjmt-2024-dir-31 ceb-justia-2024-dir-58 fgv-oab46-2026-dir-12 fgv-oab46-2026-dir-14'),
  ('Direito', 'Direito Constitucional', 'Organização dos Poderes > Poder Legislativo e Tribunais de Contas',
   'fgv-tjmt-2024-dir-33 ceb-justia-2024-dir-56 fgv-oab46-2026-dir-15'),
  ('Direito', 'Direito Constitucional', 'Organização dos Poderes > Poder Judiciário',
   'fgv-oab-2026-dir-11 ceb-justia-2024-dir-62 ceb-justia-2024-dir-63 fgv-oab44-2025-dir-12'),
  ('Direito', 'Direito Constitucional', 'Processo legislativo',
   'fgv-oab-2026-dir-11 fgv-oab-2026-dir-14 fgv-tjmt-2024-dir-32 ceb-justia-2024-dir-61 fgv-oab46-2026-dir-16 fgv-oab44-2025-dir-14'),
  ('Direito', 'Direito Constitucional', 'Controle de constitucionalidade',
   'fgv-tjmt-2024-dir-38 fgv-oab46-2026-dir-13 fgv-oab44-2025-dir-13'),
  ('Direito', 'Direito Eleitoral', 'Elegibilidade, inelegibilidade e direitos políticos',
   'fgv-oab-2026-dir-19 ceb-justia-2024-dir-80 ceb-justia-2024-dir-83 ceb-justia-2024-dir-85 fgv-oab46-2026-dir-19'),
  ('Direito', 'Direito Eleitoral', 'Ações e recursos eleitorais',
   'fgv-oab-2026-dir-19 ceb-justia-2024-dir-78 ceb-justia-2024-dir-79 ceb-justia-2024-dir-81 fgv-oab44-2025-dir-19'),
  ('Direito', 'Direito Eleitoral', 'Ilícitos e crimes eleitorais',
   'fgv-oab-2026-dir-20 ceb-justia-2024-dir-82 fgv-oab46-2026-dir-20'),
  ('Direito', 'Direito Eleitoral', 'Partidos políticos e federações',
   'ceb-justia-2024-dir-88 ceb-justia-2024-dir-89'),
  ('Direito', 'Direito Eleitoral', 'Propaganda eleitoral e partidária',
   'ceb-justia-2024-dir-86 ceb-justia-2024-dir-87 ceb-justia-2024-dir-90 fgv-oab44-2025-dir-20'),
  ('Direito', 'Direito Empresarial', 'Empresário e registro empresarial',
   'fgv-oab46-2026-dir-50 fgv-oab44-2025-dir-49 fgv-oab44-2025-dir-50'),
  ('Direito', 'Direito Empresarial', 'Propriedade industrial',
   'fgv-oab46-2026-dir-49'),
  ('Direito', 'Direito Empresarial', 'Direito societário',
   'fgv-oab-2026-dir-48 fgv-oab-2026-dir-49 fgv-oab44-2025-dir-47'),
  ('Direito', 'Direito Empresarial', 'Títulos de crédito',
   'fgv-oab46-2026-dir-47'),
  ('Direito', 'Direito Empresarial', 'Falência e recuperação judicial',
   'fgv-oab-2026-dir-50 fgv-oab46-2026-dir-48 fgv-oab44-2025-dir-48'),
  ('Direito', 'Direito Financeiro', 'Orçamento público e leis orçamentárias',
   'fgv-oab-2026-dir-24 fgv-oab46-2026-dir-24 fgv-oab44-2025-dir-23'),
  ('Direito', 'Direito Financeiro', 'Lei de Responsabilidade Fiscal',
   'fgv-oab-2026-dir-23 fgv-oab46-2026-dir-23 fgv-oab44-2025-dir-24'),
  ('Direito', 'Direito Internacional', 'Tratados internacionais',
   'fgv-oab-2026-dir-21 fgv-oab44-2025-dir-22'),
  ('Direito', 'Direito Internacional', 'Direito Internacional Privado e LINDB',
   'fgv-oab-2026-dir-22 fgv-oab46-2026-dir-21 fgv-oab46-2026-dir-22 fgv-oab44-2025-dir-21'),
  ('Direito', 'Direito Penal', 'Parte geral > Princípios e aplicação da lei penal',
   'fgv-tjmt-2024-dir-69 ceb-justia-2024-dir-113 ceb-justia-2024-dir-114 fgv-oab44-2025-dir-61'),
  ('Direito', 'Direito Penal', 'Parte geral > Teoria do crime',
   'fgv-oab-2026-dir-58 fgv-tjmt-2024-dir-70 ceb-justia-2024-dir-115 fgv-oab46-2026-dir-57 fgv-oab46-2026-dir-58 fgv-oab46-2026-dir-60 fgv-oab44-2025-dir-59 fgv-oab44-2025-dir-60 fgv-oab44-2025-dir-62'),
  ('Direito', 'Direito Penal', 'Parte geral > Concurso de pessoas',
   'fgv-oab-2026-dir-59 fgv-tjmt-2024-dir-67 ceb-justia-2024-dir-111 fgv-oab46-2026-dir-59'),
  ('Direito', 'Direito Penal', 'Parte geral > Penas, medidas de segurança e execução penal',
   'fgv-oab-2026-dir-60 fgv-oab-2026-dir-61 fgv-tjmt-2024-dir-68 ceb-justia-2024-dir-112 fgv-oab46-2026-dir-61'),
  ('Direito', 'Direito Penal', 'Parte geral > Extinção da punibilidade',
   'ceb-justia-2024-dir-116 ceb-justia-2024-dir-117 ceb-justia-2024-dir-119 fgv-oab44-2025-dir-58'),
  ('Direito', 'Direito Penal', 'Parte especial > Crimes contra a pessoa',
   'fgv-oab-2026-dir-62 fgv-oab44-2025-dir-58 fgv-oab44-2025-dir-62'),
  ('Direito', 'Direito Penal', 'Parte especial > Crimes contra o patrimônio',
   'fgv-oab-2026-dir-57'),
  ('Direito', 'Direito Penal', 'Parte especial > Crimes contra a dignidade sexual',
   'fgv-oab46-2026-dir-57 fgv-oab44-2025-dir-57'),
  ('Direito', 'Direito Penal', 'Parte especial > Crimes contra a Administração Pública',
   'fgv-tjmt-2024-dir-65 fgv-tjmt-2024-dir-66 ceb-justia-2024-dir-120'),
  ('Direito', 'Direito Penal', 'Legislação penal especial',
   'ceb-justia-2024-dir-118 fgv-oab46-2026-dir-62 fgv-oab44-2025-dir-59'),
  ('Direito', 'Direito Previdenciário', 'Segurados e filiação ao RGPS',
   'fgv-oab-2026-dir-70 fgv-oab44-2025-dir-70'),
  ('Direito', 'Direito Previdenciário', 'Benefícios e serviços previdenciários',
   'fgv-oab-2026-dir-69 fgv-oab46-2026-dir-69 fgv-oab46-2026-dir-70 fgv-oab44-2025-dir-69'),
  ('Direito', 'Direito Processual Civil', 'Normas fundamentais e métodos consensuais',
   'ceb-justia-2024-dir-101 ceb-justia-2024-dir-102 ceb-justia-2024-dir-103'),
  ('Direito', 'Direito Processual Civil', 'Atos processuais, partes e procuradores',
   'fgv-tjmt-2024-dir-49 ceb-justia-2024-dir-105 fgv-oab44-2025-dir-52 fgv-oab44-2025-dir-54'),
  ('Direito', 'Direito Processual Civil', 'Tutela provisória',
   'ceb-justia-2024-dir-106 fgv-oab44-2025-dir-52'),
  ('Direito', 'Direito Processual Civil', 'Procedimento comum',
   'fgv-oab-2026-dir-55 fgv-tjmt-2024-dir-57 ceb-justia-2024-dir-108 ceb-justia-2024-dir-109 ceb-justia-2024-dir-110'),
  ('Direito', 'Direito Processual Civil', 'Procedimentos especiais',
   'fgv-oab-2026-dir-51 fgv-oab-2026-dir-53 fgv-tjmt-2024-dir-55 fgv-oab46-2026-dir-55 fgv-oab44-2025-dir-56'),
  ('Direito', 'Direito Processual Civil', 'Cumprimento de sentença e execução',
   'fgv-oab-2026-dir-52 fgv-oab-2026-dir-56 fgv-tjmt-2024-dir-53 ceb-justia-2024-dir-104 fgv-oab46-2026-dir-51 fgv-oab46-2026-dir-52 fgv-oab44-2025-dir-53 fgv-oab44-2025-dir-55'),
  ('Direito', 'Direito Processual Civil', 'Recursos e processos nos tribunais',
   'fgv-oab-2026-dir-54 fgv-oab-2026-dir-55 fgv-tjmt-2024-dir-56 fgv-tjmt-2024-dir-58 fgv-oab46-2026-dir-53 fgv-oab46-2026-dir-54 fgv-oab44-2025-dir-51'),
  ('Direito', 'Direito Processual Civil', 'Processo coletivo',
   'fgv-tjmt-2024-dir-51 ceb-justia-2024-dir-107 fgv-oab46-2026-dir-56'),
  ('Direito', 'Direito Processual Penal', 'Princípios e nulidades',
   'fgv-tjmt-2024-dir-59 fgv-oab44-2025-dir-67'),
  ('Direito', 'Direito Processual Penal', 'Inquérito policial e investigação',
   'fgv-tjmt-2024-dir-64 fgv-oab46-2026-dir-65'),
  ('Direito', 'Direito Processual Penal', 'Ação penal e acordo de não persecução penal',
   'fgv-oab-2026-dir-65 fgv-oab-2026-dir-67 fgv-oab46-2026-dir-63 fgv-oab46-2026-dir-66'),
  ('Direito', 'Direito Processual Penal', 'Competência',
   'fgv-oab-2026-dir-64 fgv-oab44-2025-dir-64'),
  ('Direito', 'Direito Processual Penal', 'Provas',
   'fgv-oab-2026-dir-68 fgv-tjmt-2024-dir-60 fgv-oab46-2026-dir-63 fgv-oab44-2025-dir-66 fgv-oab44-2025-dir-68'),
  ('Direito', 'Direito Processual Penal', 'Prisão, medidas cautelares e liberdade provisória',
   'fgv-oab-2026-dir-63 fgv-oab46-2026-dir-68 fgv-oab44-2025-dir-65'),
  ('Direito', 'Direito Processual Penal', 'Sujeitos, atos processuais e sentença',
   'fgv-tjmt-2024-dir-61 fgv-tjmt-2024-dir-62 fgv-tjmt-2024-dir-63 fgv-oab46-2026-dir-64'),
  ('Direito', 'Direito Processual Penal', 'Recursos',
   'fgv-oab-2026-dir-66 fgv-oab46-2026-dir-67 fgv-oab44-2025-dir-63'),
  ('Direito', 'Direito Processual do Trabalho', 'Competência da Justiça do Trabalho',
   'fgv-oab-2026-dir-77 fgv-oab44-2025-dir-77 fgv-oab44-2025-dir-79'),
  ('Direito', 'Direito Processual do Trabalho', 'Procedimentos especiais e dissídio coletivo',
   'fgv-oab-2026-dir-76 fgv-oab-2026-dir-80'),
  ('Direito', 'Direito Processual do Trabalho', 'Atos processuais, defesa e custas',
   'fgv-oab46-2026-dir-76 fgv-oab46-2026-dir-79 fgv-oab46-2026-dir-80'),
  ('Direito', 'Direito Processual do Trabalho', 'Provas',
   'fgv-oab46-2026-dir-77 fgv-oab44-2025-dir-76 fgv-oab44-2025-dir-79'),
  ('Direito', 'Direito Processual do Trabalho', 'Recursos',
   'fgv-oab-2026-dir-78 fgv-oab-2026-dir-79 fgv-oab46-2026-dir-78'),
  ('Direito', 'Direito Processual do Trabalho', 'Execução',
   'fgv-oab44-2025-dir-78 fgv-oab44-2025-dir-80'),
  ('Direito', 'Direito Tributário', 'Competência tributária',
   'fgv-oab-2026-dir-27 fgv-oab-2026-dir-28 fgv-oab44-2025-dir-29'),
  ('Direito', 'Direito Tributário', 'Limitações ao poder de tributar',
   'fgv-oab-2026-dir-27 fgv-oab46-2026-dir-25 fgv-oab46-2026-dir-28 fgv-oab46-2026-dir-29 fgv-oab44-2025-dir-26 fgv-oab44-2025-dir-29'),
  ('Direito', 'Direito Tributário', 'Impostos em espécie',
   'fgv-oab-2026-dir-25 fgv-oab-2026-dir-26 fgv-oab44-2025-dir-25 fgv-oab44-2025-dir-27'),
  ('Direito', 'Direito Tributário', 'Crédito tributário e administração tributária',
   'fgv-oab-2026-dir-29 fgv-oab46-2026-dir-26 fgv-oab46-2026-dir-27 fgv-oab44-2025-dir-28'),
  ('Direito', 'Direito do Consumidor', 'Relação de consumo e responsabilidade do fornecedor',
   'fgv-oab-2026-dir-46 fgv-oab44-2025-dir-46'),
  ('Direito', 'Direito do Consumidor', 'Proteção contratual',
   'fgv-oab-2026-dir-45 fgv-oab46-2026-dir-46'),
  ('Direito', 'Direito do Consumidor', 'Superendividamento',
   'fgv-oab46-2026-dir-45 fgv-oab44-2025-dir-45'),
  ('Direito', 'Direito do Trabalho', 'Contrato de trabalho: suspensão, extinção e prescrição',
   'fgv-oab-2026-dir-75 fgv-oab46-2026-dir-75 fgv-oab44-2025-dir-74'),
  ('Direito', 'Direito do Trabalho', 'Jornada, intervalos e férias',
   'fgv-oab-2026-dir-71 fgv-oab46-2026-dir-73 fgv-oab44-2025-dir-71 fgv-oab44-2025-dir-72'),
  ('Direito', 'Direito do Trabalho', 'Remuneração e equiparação salarial',
   'fgv-oab-2026-dir-72 fgv-oab-2026-dir-74 fgv-oab46-2026-dir-71 fgv-oab46-2026-dir-74'),
  ('Direito', 'Direito do Trabalho', 'Proteção ao trabalho da mulher e do menor',
   'fgv-oab-2026-dir-73 fgv-oab46-2026-dir-72 fgv-oab44-2025-dir-73 fgv-oab44-2025-dir-75'),
  ('Direito', 'Direitos Humanos', 'Tratados de direitos humanos no Direito brasileiro',
   'fgv-oab-2026-dir-17 fgv-oab46-2026-dir-18'),
  ('Direito', 'Direitos Humanos', 'Sistemas internacionais de proteção',
   'fgv-oab-2026-dir-18 fgv-oab44-2025-dir-17 fgv-oab44-2025-dir-18'),
  ('Direito', 'Direitos Humanos', 'Direitos de grupos vulneráveis',
   'fgv-tjmt-2024-dir-39 fgv-oab46-2026-dir-17 fgv-oab44-2025-dir-18'),
  ('Direito', 'ECA', 'Direitos fundamentais, convivência familiar e adoção',
   'fgv-oab-2026-dir-43 fgv-oab46-2026-dir-44 fgv-oab44-2025-dir-44'),
  ('Direito', 'ECA', 'Ato infracional e medidas socioeducativas',
   'fgv-oab-2026-dir-44 fgv-oab46-2026-dir-43 fgv-oab44-2025-dir-43'),
  ('Direito', 'Filosofia do Direito', 'Correntes e pensadores da Filosofia do Direito',
   'fgv-oab-2026-dir-9 fgv-oab-2026-dir-10 fgv-oab44-2025-dir-9'),
  ('Direito', 'Filosofia do Direito', 'Interpretação e integração do Direito',
   'fgv-oab46-2026-dir-9 fgv-oab46-2026-dir-10 fgv-oab44-2025-dir-10'),
  ('Direito', 'Ética Profissional', 'Atividade da advocacia, inscrição e mandato',
   'fgv-oab-2026-dir-2 fgv-oab-2026-dir-3 fgv-oab-2026-dir-8 fgv-oab46-2026-dir-3 fgv-oab46-2026-dir-7 fgv-oab44-2025-dir-6'),
  ('Direito', 'Ética Profissional', 'Direitos e prerrogativas do advogado',
   'fgv-oab-2026-dir-4 fgv-oab46-2026-dir-1 fgv-oab44-2025-dir-7'),
  ('Direito', 'Ética Profissional', 'Incompatibilidades e impedimentos',
   'fgv-oab-2026-dir-5 fgv-oab46-2026-dir-2 fgv-oab44-2025-dir-2'),
  ('Direito', 'Ética Profissional', 'Sociedade de advogados',
   'fgv-oab-2026-dir-1 fgv-oab46-2026-dir-4 fgv-oab44-2025-dir-3'),
  ('Direito', 'Ética Profissional', 'Honorários advocatícios',
   'fgv-oab46-2026-dir-6 fgv-oab44-2025-dir-5'),
  ('Direito', 'Ética Profissional', 'Infrações e sanções disciplinares',
   'fgv-oab-2026-dir-7 fgv-oab46-2026-dir-5 fgv-oab46-2026-dir-8 fgv-oab44-2025-dir-1'),
  ('Direito', 'Ética Profissional', 'Processo disciplinar',
   'fgv-oab-2026-dir-6 fgv-oab44-2025-dir-4 fgv-oab44-2025-dir-8'),
  ('Engenharia Elétrica', 'Administração e gestão de pessoas', 'Planejamento, processo decisório e departamentalização',
   'ceb-justia-2024-eng-109 ceb-justia-2024-eng-110 ceb-justia-2024-eng-111'),
  ('Engenharia Elétrica', 'Administração e gestão de pessoas', 'Comportamento organizacional',
   'ceb-justia-2024-eng-112 ceb-justia-2024-eng-113 ceb-justia-2024-eng-114'),
  ('Engenharia Elétrica', 'Administração e gestão de pessoas', 'Competência interpessoal e inteligência emocional',
   'ceb-justia-2024-eng-115 ceb-justia-2024-eng-116 ceb-justia-2024-eng-117'),
  ('Engenharia Elétrica', 'Administração e gestão de pessoas', 'Gestão de conflitos',
   'ceb-justia-2024-eng-118 ceb-justia-2024-eng-119 ceb-justia-2024-eng-120'),
  ('Engenharia Elétrica', 'Circuitos elétricos', 'Análise de circuitos e teoremas de rede',
   'ceb-cnj-2024-eng-51 ceb-cnj-2024-eng-53 ceb-justia-2024-eng-52 ceb-justia-2024-eng-53 ceb-justia-2024-eng-61 ceb-fubunb-2025-eng-51 ceb-fubunb-2025-eng-52 ceb-fubunb-2025-eng-53 ceb-fubunb-2025-eng-54'),
  ('Engenharia Elétrica', 'Circuitos elétricos', 'Corrente alternada, transitórios e filtros',
   'fgv-tjmt-2024-eng-63 ceb-cnj-2024-eng-52 ceb-justia-2024-eng-51 ceb-fubunb-2025-eng-55 ceb-fubunb-2025-eng-56 ceb-fubunb-2025-eng-57'),
  ('Engenharia Elétrica', 'Circuitos elétricos', 'Circuitos trifásicos',
   'fgv-tjmt-2024-eng-64 ceb-justia-2024-eng-78 ceb-justia-2024-eng-79'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Sistemas de controle > Modelagem, resposta transitória e erro',
   'fgv-amazul-2025-eng-34 fgv-amazul-2025-eng-36 fgv-amazul-2025-eng-40 fgv-amazul-2025-eng-43 fgv-amazul-2025-eng-47 fgv-amazul-2025-eng-57 ceb-justia-2024-eng-62 ceb-fubunb-2025-eng-63 ceb-fubunb-2025-eng-66'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Sistemas de controle > Estabilidade e resposta em frequência',
   'fgv-amazul-2025-eng-31 ceb-cnj-2024-eng-69 ceb-cnj-2024-eng-71 ceb-fubunb-2025-eng-64'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Sistemas de controle > Controladores PID',
   'fgv-amazul-2025-eng-55 ceb-cnj-2024-eng-70'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Sistemas de controle > Controle digital e processamento de sinais',
   'fgv-amazul-2025-eng-37 ceb-fubunb-2025-eng-65'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Instrumentação industrial',
   'fgv-amazul-2025-eng-33 fgv-amazul-2025-eng-34 fgv-amazul-2025-eng-35 fgv-amazul-2025-eng-42 fgv-amazul-2025-eng-44 fgv-amazul-2025-eng-52 fgv-amazul-2025-eng-59'),
  ('Engenharia Elétrica', 'Controle, automação e instrumentação', 'Automação, intertravamento e sistemas de segurança',
   'fgv-amazul-2025-eng-38 fgv-amazul-2025-eng-39 fgv-amazul-2025-eng-45 fgv-amazul-2025-eng-46 fgv-amazul-2025-eng-50'),
  ('Engenharia Elétrica', 'Eletromagnetismo e materiais', 'Eletrostática e capacitância',
   'ceb-cnj-2024-eng-55 ceb-justia-2024-eng-65 ceb-fubunb-2025-eng-58 ceb-fubunb-2025-eng-61 ceb-fubunb-2025-eng-86 ceb-fubunb-2025-eng-87 ceb-fubunb-2025-eng-88'),
  ('Engenharia Elétrica', 'Eletromagnetismo e materiais', 'Magnetostática e circuitos magnéticos',
   'ceb-cnj-2024-eng-54 ceb-justia-2024-eng-67 ceb-fubunb-2025-eng-59 ceb-fubunb-2025-eng-60'),
  ('Engenharia Elétrica', 'Eletromagnetismo e materiais', 'Ondas eletromagnéticas e modulação',
   'ceb-justia-2024-eng-64 ceb-fubunb-2025-eng-62'),
  ('Engenharia Elétrica', 'Eletromagnetismo e materiais', 'Materiais condutores e isolantes',
   'ceb-cnj-2024-eng-73 ceb-cnj-2024-eng-74 ceb-cnj-2024-eng-75 ceb-justia-2024-eng-66 ceb-fubunb-2025-eng-82 ceb-fubunb-2025-eng-83 ceb-fubunb-2025-eng-85'),
  ('Engenharia Elétrica', 'Eletromagnetismo e materiais', 'Materiais magnéticos',
   'ceb-cnj-2024-eng-72 ceb-fubunb-2025-eng-81 ceb-fubunb-2025-eng-84 ceb-fubunb-2025-eng-89 ceb-fubunb-2025-eng-90 ceb-fubunb-2025-eng-91'),
  ('Engenharia Elétrica', 'Eletrônica analógica e de potência', 'Transistores e amplificadores',
   'fgv-amazul-2025-eng-51 ceb-cnj-2024-eng-59 ceb-cnj-2024-eng-60 ceb-fubunb-2025-eng-67 ceb-fubunb-2025-eng-68 ceb-fubunb-2025-eng-69'),
  ('Engenharia Elétrica', 'Eletrônica analógica e de potência', 'Amplificadores operacionais e filtros ativos',
   'ceb-cnj-2024-eng-57 ceb-cnj-2024-eng-58 ceb-fubunb-2025-eng-70 ceb-fubunb-2025-eng-71 ceb-fubunb-2025-eng-72 ceb-fubunb-2025-eng-73'),
  ('Engenharia Elétrica', 'Eletrônica analógica e de potência', 'Fontes de alimentação, retificadores e no-breaks',
   'fgv-amazul-2025-eng-58 fgv-tjmt-2024-eng-59 ceb-cnj-2024-eng-64 ceb-justia-2024-eng-59 ceb-justia-2024-eng-60 ceb-fubunb-2025-eng-77 ceb-fubunb-2025-eng-78'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'Lógica combinacional e álgebra booleana',
   'ceb-cnj-2024-eng-56 ceb-justia-2024-eng-54 ceb-justia-2024-eng-56 ceb-fubunb-2025-eng-75'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'Circuitos sequenciais',
   'fgv-amazul-2025-eng-53 fgv-amazul-2025-eng-54 ceb-cnj-2024-eng-63 ceb-justia-2024-eng-57 ceb-fubunb-2025-eng-76'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'Famílias lógicas',
   'ceb-cnj-2024-eng-62 ceb-justia-2024-eng-55 ceb-fubunb-2025-eng-74'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'FPGA e lógica programável',
   'fgv-amazul-2025-eng-48 fgv-amazul-2025-eng-56'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'Conversão A/D, amostragem e modulação',
   'fgv-amazul-2025-eng-49 ceb-cnj-2024-eng-61 ceb-fubunb-2025-eng-80'),
  ('Engenharia Elétrica', 'Eletrônica digital e microprocessadores', 'Microcomputadores e memórias',
   'ceb-cnj-2024-eng-66 ceb-cnj-2024-eng-67 ceb-cnj-2024-eng-68 ceb-justia-2024-eng-58 ceb-fubunb-2025-eng-79'),
  ('Engenharia Elétrica', 'Energias renováveis e eficiência', 'Energia solar fotovoltaica',
   'fgv-tjmt-2024-eng-60 ceb-cnj-2024-eng-96 ceb-cnj-2024-eng-97'),
  ('Engenharia Elétrica', 'Energias renováveis e eficiência', 'Eficiência energética, iluminação e fator de potência',
   'fgv-tjmt-2024-eng-44 fgv-tjmt-2024-eng-61 fgv-tjmt-2024-eng-62'),
  ('Engenharia Elétrica', 'Gestão de obras, manutenção e orçamento', 'Orçamento e composição de custos',
   'ceb-cnj-2024-eng-108 ceb-cnj-2024-eng-109 ceb-justia-2024-eng-104 ceb-justia-2024-eng-105 ceb-justia-2024-eng-106 ceb-justia-2024-eng-107 ceb-justia-2024-eng-108 ceb-fubunb-2025-eng-113 ceb-fubunb-2025-eng-115'),
  ('Engenharia Elétrica', 'Gestão de obras, manutenção e orçamento', 'Planejamento e cronograma de obras',
   'fgv-tjmt-2024-eng-48 ceb-justia-2024-eng-97 ceb-justia-2024-eng-98 ceb-justia-2024-eng-99 ceb-justia-2024-eng-100 ceb-justia-2024-eng-101 ceb-justia-2024-eng-102 ceb-justia-2024-eng-103 ceb-fubunb-2025-eng-112 ceb-fubunb-2025-eng-114 ceb-fubunb-2025-eng-116 ceb-fubunb-2025-eng-117'),
  ('Engenharia Elétrica', 'Gestão de obras, manutenção e orçamento', 'Contratação, fiscalização e controle de obras',
   'fgv-tjmt-2024-eng-43 ceb-cnj-2024-eng-110 ceb-justia-2024-eng-88 ceb-justia-2024-eng-90 ceb-justia-2024-eng-94 ceb-justia-2024-eng-95 ceb-justia-2024-eng-96'),
  ('Engenharia Elétrica', 'Gestão de obras, manutenção e orçamento', 'Medições e pagamentos',
   'ceb-justia-2024-eng-86 ceb-justia-2024-eng-87 ceb-justia-2024-eng-89 ceb-justia-2024-eng-91 ceb-justia-2024-eng-92 ceb-justia-2024-eng-93'),
  ('Engenharia Elétrica', 'Gestão de obras, manutenção e orçamento', 'Gestão da manutenção',
   'fgv-tjmt-2024-eng-42 fgv-tjmt-2024-eng-58'),
  ('Engenharia Elétrica', 'Instalações elétricas e NR-10', 'Projeto, condutores e luminotécnica',
   'fgv-tjmt-2024-eng-41 fgv-tjmt-2024-eng-49 fgv-tjmt-2024-eng-50 ceb-cnj-2024-eng-91 ceb-fubunb-2025-eng-111'),
  ('Engenharia Elétrica', 'Instalações elétricas e NR-10', 'Proteção, comando e SPDA',
   'fgv-tjmt-2024-eng-47 fgv-tjmt-2024-eng-55 fgv-tjmt-2024-eng-67 ceb-cnj-2024-eng-93 ceb-fubunb-2025-eng-100 ceb-fubunb-2025-eng-110'),
  ('Engenharia Elétrica', 'Instalações elétricas e NR-10', 'Segurança em eletricidade (NR-10)',
   'fgv-tjmt-2024-eng-45 ceb-cnj-2024-eng-92'),
  ('Engenharia Elétrica', 'Instalações elétricas e NR-10', 'Atribuições profissionais (Confea/Crea)',
   'ceb-fubunb-2025-eng-118 ceb-fubunb-2025-eng-119 ceb-fubunb-2025-eng-120'),
  ('Engenharia Elétrica', 'Legislação e normas do setor', 'Normas nucleares (CNEN)',
   'fgv-amazul-2025-eng-41 fgv-amazul-2025-eng-60'),
  ('Engenharia Elétrica', 'Legislação e normas do setor', 'Obras do Poder Judiciário (Resolução CNJ 114/2010)',
   'ceb-cnj-2024-eng-111 ceb-cnj-2024-eng-112 ceb-cnj-2024-eng-113 ceb-cnj-2024-eng-114 ceb-cnj-2024-eng-115'),
  ('Engenharia Elétrica', 'Legislação e normas do setor', 'Acessibilidade e inclusão (Resolução CNJ 401/2021)',
   'ceb-cnj-2024-eng-116 ceb-cnj-2024-eng-117 ceb-cnj-2024-eng-118 ceb-cnj-2024-eng-119 ceb-cnj-2024-eng-120'),
  ('Engenharia Elétrica', 'Legislação e normas do setor', 'Fiscalização profissional (Confea/Crea)',
   'ceb-justia-2024-eng-83 ceb-justia-2024-eng-84'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Transformadores',
   'fgv-tjmt-2024-eng-51 fgv-tjmt-2024-eng-52 ceb-cnj-2024-eng-78 ceb-justia-2024-eng-68 ceb-justia-2024-eng-69 ceb-fubunb-2025-eng-92'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Motores de indução',
   'fgv-tjmt-2024-eng-54 ceb-cnj-2024-eng-76 ceb-cnj-2024-eng-94 ceb-cnj-2024-eng-95 ceb-fubunb-2025-eng-95'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Partida e acionamento de motores',
   'fgv-tjmt-2024-eng-57 ceb-cnj-2024-eng-79 ceb-justia-2024-eng-72 ceb-justia-2024-eng-73 ceb-fubunb-2025-eng-97'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Máquinas síncronas',
   'fgv-tjmt-2024-eng-53 ceb-cnj-2024-eng-77 ceb-fubunb-2025-eng-94'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Máquinas de corrente contínua',
   'fgv-tjmt-2024-eng-56 ceb-cnj-2024-eng-80 ceb-fubunb-2025-eng-96'),
  ('Engenharia Elétrica', 'Máquinas elétricas', 'Dispositivos de manobra e proteção',
   'ceb-fubunb-2025-eng-98 ceb-fubunb-2025-eng-99'),
  ('Engenharia Elétrica', 'Prevenção e combate a incêndio', 'Extintores e sistemas de supressão',
   'fgv-tjmt-2024-eng-46 ceb-cnj-2024-eng-98 ceb-cnj-2024-eng-99 ceb-cnj-2024-eng-100 ceb-cnj-2024-eng-105 ceb-cnj-2024-eng-107'),
  ('Engenharia Elétrica', 'Prevenção e combate a incêndio', 'Detecção e alarme de incêndio',
   'ceb-cnj-2024-eng-104 ceb-cnj-2024-eng-106 ceb-cnj-2024-eng-107'),
  ('Engenharia Elétrica', 'Prevenção e combate a incêndio', 'Física do fogo e proteção estrutural',
   'ceb-cnj-2024-eng-101 ceb-cnj-2024-eng-102 ceb-cnj-2024-eng-103'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Fluxo de potência, faltas e componentes simétricas',
   'fgv-tjmt-2024-eng-65 fgv-tjmt-2024-eng-70 ceb-cnj-2024-eng-89 ceb-fubunb-2025-eng-102 ceb-fubunb-2025-eng-103'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Sistema por unidade (pu)',
   'fgv-tjmt-2024-eng-69 ceb-cnj-2024-eng-86 ceb-cnj-2024-eng-90 ceb-fubunb-2025-eng-101 ceb-fubunb-2025-eng-105'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Circuitos trifásicos',
   'ceb-cnj-2024-eng-87 ceb-cnj-2024-eng-88 ceb-fubunb-2025-eng-104 ceb-fubunb-2025-eng-106'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Subestações e arranjos de barramento',
   'ceb-cnj-2024-eng-81 ceb-justia-2024-eng-70 ceb-justia-2024-eng-71 ceb-fubunb-2025-eng-109'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Equipamentos de manobra e proteção',
   'fgv-tjmt-2024-eng-66 ceb-cnj-2024-eng-82 ceb-cnj-2024-eng-83 ceb-justia-2024-eng-80 ceb-justia-2024-eng-81 ceb-justia-2024-eng-82'),
  ('Engenharia Elétrica', 'Sistemas de potência e proteção', 'Transformadores para instrumentos e relés',
   'fgv-tjmt-2024-eng-68 ceb-cnj-2024-eng-84 ceb-cnj-2024-eng-85 ceb-justia-2024-eng-74 ceb-justia-2024-eng-75 ceb-justia-2024-eng-76 ceb-justia-2024-eng-77 ceb-fubunb-2025-eng-107 ceb-fubunb-2025-eng-108'),
  ('Engenharia Elétrica', 'Telecomunicações', 'Modulação e transmissão de sinais',
   'ceb-cnj-2024-eng-65 ceb-justia-2024-eng-85')
$dados$;
revoke all on function public.assuntos_oficiais_dados() from public, anon, authenticated;

-- Interna: só o dono do banco (SQL Editor) executa.
create or replace function public.aplicar_assuntos_oficiais(p_forcar boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_marca jsonb; v_livres text[]; v_ausentes text[]; v_r record; v_nome text; v_meus text[];
  v_disc int; v_pai int; v_id int; v_n int; v_criados int := 0; v_vinc int := 0; v_res jsonb;
begin
  perform public.taxo_travar();
  select c.valor into v_marca from public.configuracoes c where c.chave = 'assuntos_oficiais';

  -- as que faltam no banco
  select coalesce(array_agg(distinct i.id order by i.id), '{}') into v_ausentes
    from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
   where not exists (select 1 from public.questoes q where q.id = i.id and q.dono is null);
  -- as que podem receber assunto: lista fechada ANTES de gravar, senão o 1º assunto impediria o 2º
  select coalesce(array_agg(distinct q.id), '{}') into v_livres
    from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
    join public.questoes q on q.id = i.id and q.dono is null
   where q.disciplina_id = public.taxo_disciplina(d.area, d.materia)
     and not exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id)
     and (v_marca is null or coalesce(p_forcar, false) or coalesce(v_marca -> 'pendentes', '[]'::jsonb) ? q.id);

  for v_r in select d.* from public.assuntos_oficiais_dados() d loop
    select array_agg(i.id) into v_meus from pg_catalog.string_to_table(v_r.ids, ' ') i(id) where i.id = any (v_livres);
    continue when v_meus is null;   -- não cria assunto que ficaria sem questão
    v_disc := public.taxo_disciplina(v_r.area, v_r.materia);
    v_pai := null;
    foreach v_nome in array pg_catalog.string_to_array(v_r.caminho, ' > ') loop
      select a.id into v_id from public.assuntos a
       where a.disciplina_id = v_disc and a.pai_id is not distinct from v_pai and a.nome_norm = public.taxo_norm(v_nome);
      if not found then
        insert into public.assuntos (disciplina_id, pai_id, nome) values (v_disc, v_pai, v_nome) returning id into v_id;
        v_criados := v_criados + 1;
      end if;
      v_pai := v_id;
    end loop;
    insert into public.questao_assuntos (questao_id, assunto_id) select m.id, v_id from unnest(v_meus) m(id) on conflict do nothing;
    get diagnostics v_n = row_count;
    v_vinc := v_vinc + v_n;
  end loop;

  select jsonb_build_object(
    'classificadas_agora', cardinality(v_livres), 'assuntos_criados', v_criados, 'vinculos_criados', v_vinc,
    'fora_do_banco', cardinality(v_ausentes),
    'com_assunto', count(*) filter (where x.tem), 'sem_assunto', count(*) filter (where not x.tem),
    'situacao', case when count(*) = 0 then 'Nenhuma questão oficial no banco: carregue as questões e rode de novo.'
                     when cardinality(v_livres) > 0 then 'Aplicada.'
                     when v_marca is not null then 'Já tinha sido aplicada: nada mudou.'
                     else 'Nenhuma questão para classificar.' end)
    into v_res
    from (select distinct q.id, exists (select 1 from public.questao_assuntos qa where qa.questao_id = q.id) as tem
            from public.assuntos_oficiais_dados() d cross join lateral pg_catalog.string_to_table(d.ids, ' ') i(id)
            join public.questoes q on q.id = i.id and q.dono is null) x;

  -- sem marcador e sem nada classificado, não marca: dá para rodar de novo depois
  if v_marca is not null or cardinality(v_livres) > 0 then
    -- pendente que entrou no banco sai da lista; questão já tratada nunca volta para ela
    insert into public.configuracoes (chave, valor, publica, descricao)
    values ('assuntos_oficiais', jsonb_build_object('aplicada_em', now(), 'pendentes', to_jsonb(v_ausentes)), false,
            'Classificação das questões oficiais por assunto já aplicada (migração 0022). "pendentes" = questões que faltavam no banco.')
    on conflict (chave) do update set atualizado_em = now(),
      valor = configuracoes.valor || jsonb_build_object('pendentes', coalesce(
        (select jsonb_agg(p.id order by p.id) from pg_catalog.jsonb_array_elements_text(coalesce(configuracoes.valor -> 'pendentes', '[]'::jsonb)) p(id)
          where p.id = any (v_ausentes)), '[]'::jsonb));
  end if;
  if cardinality(v_livres) > 0 then
    perform public.registrar_auditoria('assuntos_oficiais_aplicados', 'migracao:0022', v_res || jsonb_build_object('forcado', coalesce(p_forcar, false)));
  end if;
  return v_res;
end $$;
revoke all on function public.aplicar_assuntos_oficiais(boolean) from public, anon, authenticated;

-- aplica e mostra o resumo ("com_assunto" = total classificado)
select r.* from public.aplicar_assuntos_oficiais() a(j)
  cross join lateral jsonb_to_record(a.j) as r(situacao text, com_assunto int, sem_assunto int, fora_do_banco int,
                                               classificadas_agora int, assuntos_criados int, vinculos_criados int);
