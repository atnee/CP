# 11 — Checklist mínimo para lançamento comercial

Marcar apenas com evidência (link de PR, teste, print ou documento). Estado em 18/12/2026: **0 de 34 itens.**

## Conteúdo e jurídico
- [ ] Todas as questões publicadas têm `origem` e `licenca` registradas e validadas
- [ ] Parecer jurídico sobre uso comercial de questões de provas públicas (bancas, OAB) e sobre o nome/marca do produto
- [ ] Nenhuma menção ou fluxo de importação de conteúdo de concorrentes
- [ ] Termos de uso, política de privacidade e de cookies publicados e com aceite versionado
- [ ] Encarregado (DPO) ou canal de privacidade definido; processo de atendimento a titulares
- [ ] CNPJ, emissão de nota fiscal e regime tributário definidos

## Segurança
- [ ] Repositório privado; nenhum dado pago acessível sem autorização
- [ ] Gabaritos não legíveis por `select` direto (teste T1 negativo)
- [ ] Correção no servidor (teste T2 negativo); IDs protegidos (T4 negativo); limites (T5 negativo)
- [ ] Testes pgTAP de RLS cobrindo todas as tabelas de usuário, verdes no CI
- [ ] MFA obrigatório para administradores; papéis funcionando
- [ ] CAPTCHA no cadastro e na recuperação de senha
- [ ] CSP e cabeçalhos de segurança ativos; nenhum script de terceiro sem necessidade
- [ ] `service_role` e chaves de pagamento/IA apenas em segredos de servidor (verificado por busca no build)

## Produto
- [ ] Onboarding leva o usuário à 1ª questão em < 60 s
- [ ] Busca paginada no servidor com filtros combinados
- [ ] Resolução com favoritos, notas, tempo, atalhos e denúncia de erro
- [ ] Caderno de erros e revisão espaçada por questão
- [ ] Dashboard com 1ª tentativa × repetidas
- [ ] Planos e cotas aplicados no servidor e configuráveis no admin
- [ ] Painel admin: questões (revisão/publicação), usuários, assinaturas, auditoria

## Pagamentos
- [ ] Checkout, renovação, falha, cancelamento, upgrade/downgrade e reembolso testados em sandbox
- [ ] Webhook autenticado e idempotente com testes automatizados
- [ ] Reconciliação diária com o provedor

## Operação
- [ ] Ambientes de homologação e produção separados
- [ ] CI/CD com testes e rollback documentado
- [ ] Plano Supabase com backup; restauração testada e cronometrada
- [ ] Sentry (ou equivalente) e alertas de falha de pagamento e de custo de IA
- [ ] E-mail transacional com domínio próprio (SPF/DKIM/DMARC)
- [ ] Teste de carga básico executado com resultados registrados
- [ ] Exclusão e exportação de conta funcionando

## Aquisição
- [ ] Landing com preços reais, FAQ, sem depoimentos ou números inventados
- [ ] SEO básico (metadados, sitemap, robots, dados estruturados de produto/FAQ)
- [ ] Canal de suporte (e-mail/WhatsApp Business) com tempo de resposta definido
