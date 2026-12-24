# 12 — LGPD e licenciamento

> Este documento não substitui parecer jurídico. Pontos marcados com ⚖️ exigem validação de advogado.

## 1. Dados pessoais tratados hoje

| Dado | Onde | Finalidade | Base legal provável |
|---|---|---|---|
| E-mail, senha (hash) | `auth.users` (Supabase) | Conta | Execução de contrato (art. 7º, V) |
| Nome, foto (data URL) | `estado_usuario.dados.profile` | Personalização | Execução de contrato |
| Editais, anotações, histórico de estudo, respostas | `estado_usuario`, `respostas` | Funcionalidade | Execução de contrato |
| IP, user agent | Logs do Supabase / Google Fonts | Segurança / entrega de fonte | Legítimo interesse ⚖️ |
| Dados de pagamento (futuro) | Provedor de pagamento (não armazenar cartão) | Cobrança | Execução de contrato; obrigação legal (fiscal) |
| Conversas com IA (futuro) | `uso_ia` e provedor de IA | Tutor | Execução de contrato; transferência internacional ⚖️ |

Lacunas atuais: sem política de privacidade, sem termos, sem exclusão de conta pelo app (a exclusão em `auth.users` já apaga dados em cascata — bom desenho), sem exportação estruturada (há backup JSON, que pode servir de base), sem registro de consentimento, sem inventário de operadores (Supabase, GitHub, Google Fonts, cdnjs).

## 2. Plano de conformidade

1. **Inventário e mapa de dados** (este documento, mantido atualizado).
2. **Política de privacidade** com: controlador, encarregado, finalidades, bases legais, operadores e transferências internacionais (Supabase e provedores de IA fora do Brasil — art. 33) ⚖️, retenção, direitos e canal.
3. **Termos de uso** com regras de conteúdo do usuário, licença de uso das questões, IA, planos, reembolso (CDC art. 49), foro ⚖️.
4. **Cookies:** hoje só `localStorage` essencial; ao adicionar analytics (PostHog), banner com opt-in para não essenciais.
5. **Direitos dos titulares:** exportar (JSON) e excluir conta no app; canal por e-mail com prazo de resposta (15 dias como referência ⚖️).
6. **Retenção:** conta inativa por 24 meses → aviso → anonimização ⚖️; logs de segurança 6–12 meses; dados fiscais pelo prazo legal.
7. **Minimização:** foto opcional e no Storage com tamanho limitado; não coletar CPF salvo para nota fiscal.
8. **Transparência sobre IA:** rótulo de conteúdo gerado, finalidade, provedores, não uso para treino quando contratualmente garantido.
9. **Incidentes:** plano de resposta (detecção → contenção → avaliação → comunicação à ANPD e aos titulares em prazo razoável, referência de 3 dias úteis pela Resolução CD/ANPD nº 15/2024 ⚖️ → lições).
10. **Menores de idade:** concursos têm público adulto, mas haverá estudantes de 16–17 anos; definir idade mínima nos termos ⚖️.

## 3. Licenciamento de questões

**Não é seguro presumir que questões de concursos são de domínio público.** A Lei 9.610/98 (art. 8º) exclui da proteção textos oficiais (leis, atos), mas provas elaboradas por bancas privadas (FGV, Cebraspe, Cesgranrio, FCC) podem ser obras protegidas, com titularidade discutível entre banca e órgão contratante ⚖️. O mercado reproduz questões amplamente, mas isso não constitui autorização.

| Categoria | Definição | Uso comercial | Registro necessário |
|---|---|---|---|
| `autoral` | Criada pela equipe ou professores contratados | Sim, com contrato de cessão de direitos | Contrato de cessão |
| `licenciada` | Adquirida/licenciada de terceiro | Conforme contrato | Contrato e escopo |
| `autorizada` | Autorização expressa da banca/órgão | Conforme autorização | Documento de autorização |
| `oficial_publica` | Prova pública reproduzida com fonte | ⚖️ Requer parecer | URL da prova, data, banca |
| `ia_revisada` | Gerada por IA e revisada | Sim (verificar termos do provedor) | Modelo, revisor, data |
| `usuario` | Inserida pelo usuário para uso próprio | Não redistribuir | Termos de uso |

Ampliação de 23/12/2026 (18.440 questões, fora do repositório): Cebraspe, sem regra publicada no site que proíba ou autorize o reuso, e CNU 2024, com licença CC BY-ND 3.0 (citar a fonte, não alterar). Os termos de uso da FGV proíbem coleta automática e cópia comercial: nada novo foi coletado de lá, e as questões da FGV que já estão no banco devem entrar no parecer ⚖️.

Situação das 611 questões atuais: todas são `oficial_publica` (OAB/FGV, Cebraspe, FGV), com link da prova original no campo `fonte`. **Recomendação:** antes de vender, obter parecer ⚖️; preferir crescimento por conteúdo autoral e licenciado; manter a referência à fonte; não copiar comentários de terceiros.

**Concorrentes:** remover do importador a orientação de colar textos do QConcursos (`index.html:2492`). Uso pessoal pelo usuário é diferente de o produto incentivar cópia de base proprietária; os termos dos concorrentes proíbem reprodução ⚖️. Não fazer scraping de concorrentes nem contornar proteções.

**Marca:** verificar no INPI a disponibilidade do nome comercial antes do lançamento ⚖️.

## 4. Pontos que exigem advogado (resumo)

Uso comercial das questões de bancas · termos e privacidade · transferência internacional (Supabase/IA) · retenção · idade mínima · política de reembolso · cessão de direitos de professores · marca.
