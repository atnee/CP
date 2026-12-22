// Testes E2E do redesign Gabariva: navegação, Meus editais, importação, troca de edital,
// Início, Questões e sincronização. Só dados de teste (Supabase simulado em _infra.mjs).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, esperar, irPara, env } from './_infra.mjs';

const TEXTO = 'Língua Portuguesa\n1. Interpretação de textos\n2. Pontuação\nÉtica\n1. Princípios\n2. Deveres\n3. Sanções';
const foco = page => page.evaluate(() => { const e = document.activeElement; return e.dataset.act || e.id || e.tagName; });
const estado = page => page.evaluate(() => JSON.parse(localStorage.getItem('estudosConcurso.v1')) || { editais: [] });
async function conferirTexto(page, texto) {
  await irPara(page, 'editais');
  await page.click('[data-act="imp-toggle"]');
  await page.click('#impModoTexto');
  await page.fill('#impText', texto);
  await page.click('#impConferir');
}
async function importar(page, texto, nome) {
  await conferirTexto(page, texto);
  await page.fill('#impName', nome);
  await page.click('#impSave');
  await page.waitForFunction(() => document.querySelector('#proxAcao'));
}

test('menu: grupos, rota ativa e áreas sem edital abrem com explicação', async () => {
  const { page, ctx, problemas } = await abrir();
  assert.equal(await page.locator('#side button:disabled').count(), 0, 'nada esmaecido');
  for (const g of ['Estudar', 'Planejar', 'Acompanhar']) assert.equal(await page.locator('.side-title', { hasText: g }).count(), 1);
  for (const t of ['disciplinas', 'registrar', 'tracker', 'jardim']) {
    await irPara(page, t);
    assert.equal(await page.locator('#side [aria-current="page"]').getAttribute('data-tab'), t);
    assert.match(await page.locator('#view').innerText(), /Falta importar um edital/);
    assert.equal(await page.locator('#view [data-act="go-import"]').count(), 1);
  }
  await page.click('#view [data-act="go-import"]');
  assert.ok(await page.locator('#impPanel').isVisible());
  assert.equal(await page.locator('#navAdmin').count(), 0, 'painel só para a equipe');
  assert.deepEqual(problemas, []); await ctx.close();
});

test('painel administrativo aparece só para papéis autorizados', async () => {
  for (const [papel, n] of [['admin', 1], ['estudante', 0]]) {
    const { page, ctx, fake } = await abrir({ extras: [({ p, m, json, route }) => p === '/rest/v1/perfis' && m === 'GET' ? json(route, 200, [{ papel, versao_termos: '2026-12-18-rascunho', aceitou_termos_em: '2026-12-01T00:00:00Z' }]).then(() => true) : undefined] });
    assert.ok(await esperar(() => fake.db.chamadas.some(c => c.p === '/rest/v1/perfis')));
    await page.waitForTimeout(400);
    assert.equal(await page.locator('#navAdmin').count(), n, papel);
    await ctx.close();
  }
});

test('celular: navegação inferior, painel Mais, Esc e fim da página livre', async () => {
  const { page, ctx, problemas } = await abrir({ contexto: { viewport: { width: 360, height: 740 } } });
  assert.deepEqual(await page.locator('#navInf button').allInnerTexts().then(l => l.map(s => s.trim()).filter(Boolean)).then(l => l.length), 4);
  await page.click('#navInf [data-act="menu-abrir"]');
  await page.locator('#side [data-tab="editais"]').waitFor({ state: 'visible' });
  await page.keyboard.press('Escape');
  await page.locator('#side [data-tab="editais"]').waitFor({ state: 'hidden' });
  assert.equal(await foco(page), 'menu-abrir', 'foco volta para Mais');
  for (const t of ['editais', 'config', 'questoes']) {
    await irPara(page, t); if (t === 'questoes') await page.waitForSelector('.qcard');
    await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
    const [fim, barra] = await page.evaluate(() => [Math.max(...[...document.querySelectorAll('#view button, #view a')].filter(e => e.checkVisibility()).map(e => e.getBoundingClientRect().bottom)), document.getElementById('navInf').getBoundingClientRect().top]);
    assert.ok(fim <= barra, `${t}: último controle acima da barra (${fim} <= ${barra})`);
  }
  assert.deepEqual(problemas, []); await ctx.close();
});

test('exemplo: demonstração com o importador real, sem gravar nada, com retorno do foco', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await irPara(page, 'editais');
  const antes = JSON.stringify((await estado(page)).editais), posts = () => fake.db.chamadas.filter(c => c.m === 'POST' && c.p === '/rest/v1/estado_usuario').length;
  await page.waitForTimeout(1500); const n = posts();
  await page.click('[data-act="ed-exemplo"]');
  const d = page.locator('.ex-dlg');
  assert.match(await d.innerText(), /Demonstração/); assert.match(await d.innerText(), /Nada é salvo/);
  assert.match(await d.innerText(), /Língua Portuguesa\s+2 assuntos/);
  assert.equal(await d.locator('.imp-lista details li').count(), 2);
  await page.keyboard.press('Escape');
  await d.waitFor({ state: 'detached' });
  assert.equal(await foco(page), 'ed-exemplo');
  assert.equal(JSON.stringify((await estado(page)).editais), antes); assert.equal(posts(), n);
  assert.deepEqual(problemas, []); await ctx.close();
});

test('importar por texto: não reconhecido, conferência, voltar, salvar uma vez e persistir', async () => {
  const { page, ctx, fake, problemas } = await abrir();
  await conferirTexto(page, 'um texto qualquer sem itens');
  assert.match(await page.locator('#impMsg').innerText(), /Não encontramos disciplinas/);
  assert.equal(await page.inputValue('#impText'), 'um texto qualquer sem itens');
  await page.fill('#impText', TEXTO);
  await page.click('#impConferir');
  assert.match(await page.locator('#impPreview').innerText(), /2 disciplinas e 5 assuntos/);
  await page.click('[data-act="imp-voltar"]');
  assert.equal(await page.inputValue('#impText'), TEXTO, 'voltar mantém o conteúdo');
  await page.click('#impConferir');
  await page.fill('#impName', 'Concurso A');
  await page.evaluate(() => { const b = document.querySelector('#impSave'); b.click(); b.click(); });
  await page.waitForSelector('#proxAcao');
  assert.match(await page.locator('.toast.ok').last().innerText(), /salvo: 2 disciplinas e 5 assuntos/);
  assert.equal(fake.db.estado.dados.editais.length, 1, 'um só edital, já na conta quando o sucesso aparece');
  await page.reload(); await page.waitForSelector('#topbar select');
  const s = await estado(page); assert.equal(s.editais.length, 1); assert.equal(s.activeId, s.editais[0].id);
  // o mesmo conteúdo de novo: pergunta antes
  await conferirTexto(page, TEXTO);
  await page.click('#impSave');
  assert.match(await page.locator('.dialog').innerText(), /já tem essas mesmas disciplinas/);
  await page.locator('.dialog button', { hasText: 'Cancelar' }).click();
  assert.ok(await page.locator('#impSave').isEnabled());
  assert.equal((await estado(page)).editais.length, 1);
  assert.deepEqual(problemas, []); await ctx.close();
});

test('importar arquivo: tipo inválido, vazio, PDF quebrado e PDF sem texto explicam o que fazer', async () => {
  const g = await env.browser.newPage(); await g.setContent('<div style="width:200px;height:200px;background:#333"></div>');
  const semTexto = await g.pdf(); await g.close();
  const { page, ctx } = await abrir();
  await irPara(page, 'editais'); await page.click('[data-act="imp-toggle"]');
  const casos = [['foto.png', 'image/png', Buffer.from('x'), /não é aceito/], ['vazio.txt', 'text/plain', Buffer.alloc(0), /está vazio/],
    ['quebrado.pdf', 'application/pdf', Buffer.from('isto não é um pdf'), /não é um PDF válido/], ['imagem.pdf', 'application/pdf', semTexto, /não tem texto selecionável/]];
  for (const [name, mimeType, buffer, rx] of casos) {
    await page.setInputFiles('#edFile', { name, mimeType, buffer });
    await page.locator('#impMsg', { hasText: rx }).waitFor({ timeout: 10000 });
    assert.equal(await foco(page), 'impMsg');
  }
  await page.locator('#impMsg [data-act="imp-modo"]').click();
  assert.equal(await foco(page), 'impText', 'caminho para colar o texto');
  await ctx.close();
});

test('importar arquivo: falha de rede no leitor de PDF e leitura atrasada descartada', async () => {
  const g = await env.browser.newPage(); await g.setContent('<pre>ÉTICA\n1 Princípios.\n2 Deveres.</pre>'); const buffer = await g.pdf(); await g.close();
  const { page, ctx } = await abrir();
  let modo = 'falha', soltar;
  await page.route('**/vendor/pdfjs*/**', async r => { if (modo === 'falha') return r.abort(); if (modo === 'lento') await new Promise(k => { soltar = k; }); return r.continue(); });
  await irPara(page, 'editais'); await page.click('[data-act="imp-toggle"]');
  await page.setInputFiles('#edFile', { name: 'a.pdf', mimeType: 'application/pdf', buffer });
  await page.locator('#impMsg', { hasText: /carregar o leitor de PDF/ }).waitFor();
  modo = 'lento';
  await page.setInputFiles('#edFile', { name: 'a.pdf', mimeType: 'application/pdf', buffer });
  assert.ok(await esperar(() => !!soltar));
  await page.click('#impModoTexto'); await page.fill('#impText', TEXTO);   // desistiu do PDF
  modo = 'ok'; soltar(); await page.waitForTimeout(1200);
  assert.equal(await page.inputValue('#impText'), TEXTO, 'a leitura atrasada não troca o conteúdo');
  await page.click('#impConferir');
  assert.match(await page.locator('#impPreview').innerText(), /2 disciplinas e 5 assuntos/);
  await ctx.close();
});

test('sem conexão: salva no navegador, diz a verdade e "Tentar novamente" envia', async () => {
  let fora = false;
  const { page, ctx, fake } = await abrir({ extras: [({ p, m, json, route }) => fora && p === '/rest/v1/estado_usuario' && m === 'POST' ? json(route, 500, { message: 'fora' }).then(() => true) : undefined] });
  await page.waitForTimeout(800); fora = true;
  await conferirTexto(page, TEXTO); await page.fill('#impName', 'Concurso B'); await page.click('#impSave');
  await page.locator('.toast.err', { hasText: /salvo neste navegador/ }).waitFor({ timeout: 25000 });
  assert.equal((await estado(page)).editais.length, 1);
  await page.locator('#syncAviso [data-act="sync-tentar"]').waitFor();
  fora = false; await page.click('#syncAviso [data-act="sync-tentar"]');
  assert.ok(await esperar(() => fake.db.estado && fake.db.estado.dados.editais && fake.db.estado.dados.editais.length === 1));
  await page.locator('#syncAviso button').waitFor({ state: 'detached' });
  await ctx.close();
});

test('vários editais: lista, tornar ativo, dados dependentes e recarga', async () => {
  const { page, ctx, problemas } = await abrir();
  await importar(page, TEXTO, 'Concurso A');
  await importar(page, 'Circuitos\n1. Lei de Ohm\n2. Kirchhoff', 'Concurso de nome muito longo '.repeat(4).trim());
  await irPara(page, 'editais');
  assert.equal(await page.locator('.ed-item').count(), 2);
  assert.equal(await page.locator('.ed-item.active').count(), 1);
  assert.match(await page.locator('.ed-item.active').innerText(), /1 disciplina e 2 assuntos/);
  assert.match(await page.locator('.ed-criterio').innerText(), /marcou como estudados/);
  await page.click('[data-act="ed-ativar"]');
  assert.match(await page.locator('.ed-item.active').innerText(), /Concurso A/);
  assert.equal(await foco(page), 'ed-continuar');
  await irPara(page, 'disciplinas');
  assert.match(await page.locator('#view').innerText(), /Língua Portuguesa/); assert.doesNotMatch(await page.locator('#view').innerText(), /Kirchhoff/);
  await page.locator('.checklist .chk').first().check();
  await irPara(page, 'editais');
  assert.match(await page.locator('.ed-item.active').innerText(), /20% \(1 de 5 assuntos\)/);
  assert.match(await page.locator('.ed-item:not(.active)').innerText(), /0% \(0 de 2 assuntos\)/, 'progresso isolado por edital');
  await page.waitForTimeout(1500); await page.reload(); await page.waitForSelector('#topbar select');
  assert.match(await page.locator('#topbar select option:checked').innerText(), /Concurso A/);
  assert.deepEqual(problemas, []); await ctx.close();
});

test('questões: sem edital, filtros resumidos, seleção x correção, próxima e posição ao voltar', async () => {
  const { page, ctx, problemas } = await abrir({ contexto: { viewport: { width: 1280, height: 500 } } });
  await page.click('#proxAcao [data-tab="questoes"]');
  await page.selectOption('#qfBanca', 'FGV');
  assert.match(await page.locator('.qativos').innerText(), /Banca: FGV/);
  await page.click('[data-act="q-filt"]'); assert.equal(await page.locator('#qfBox').isVisible(), false);
  assert.ok(await page.locator('.qativos').isVisible(), 'resumo continua visível com o painel fechado');
  await page.click('[data-act="q-tirar"][data-k="banca"]');
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 2);
  const linha = page.locator('#q-fgv-t-1 .qopt[data-l="A"]'), cx = await linha.boundingBox();
  await page.locator('#q-fgv-t-1').scrollIntoViewIfNeeded();
  await linha.click({ position: { x: cx.width - 80, y: cx.height / 2 } });   // longe da letra: a linha inteira seleciona
  assert.equal(await linha.getAttribute('aria-pressed'), 'true');
  assert.equal(await page.locator('#q-fgv-t-1 .qopt-tag').count(), 0, 'selecionar não corrige');
  await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  assert.match(await page.locator('#q-fgv-t-1 .qres').innerText(), /Você errou\.\s*Gabarito: B/);
  assert.equal(await page.locator('#q-fgv-t-1 .bad .qopt-tag').innerText(), 'Sua resposta');
  assert.equal(await page.locator('#q-fgv-t-1 .ok .qopt-tag').innerText(), 'Gabarito');
  await page.click('#q-fgv-t-1 [data-act="q-next"]');
  assert.equal(await page.evaluate(() => document.activeElement.id), 'q-ceb-t-1');
  await page.waitForTimeout(700);
  const y = await page.evaluate(() => scrollY); assert.ok(y > 100);
  await irPara(page, 'editais'); await irPara(page, 'questoes');
  assert.ok(Math.abs(await page.evaluate(() => scrollY) - y) < 5, 'volta para a mesma posição');
  assert.deepEqual(problemas, []); await ctx.close();
});

test('disciplinas: "Praticar" só com matéria de mesmo nome no banco', async () => {
  const { page, ctx, problemas } = await abrir();
  await importar(page, TEXTO, 'Concurso A');
  await irPara(page, 'questoes'); await page.waitForSelector('.qcard');
  await irPara(page, 'disciplinas');
  assert.equal(await page.locator('[data-act="pratica"]').count(), 0, 'Língua Portuguesa não existe no banco de teste');
  await page.click('[data-act="disc"][data-d="1"]');
  await page.locator('[data-act="pratica"]', { hasText: 'Praticar 1 questão' }).click();
  assert.match(await page.locator('.qativos').innerText(), /Matéria: Ética/);
  await page.waitForFunction(() => document.querySelectorAll('.qcard').length === 1);
  assert.deepEqual(problemas, []); await ctx.close();
});

test('início: prioriza retomar simulado, depois revisões, e o perfil tem Sair', async () => {
  const R = (n, v) => ({ p, json, route }) => p === '/rest/v1/rpc/' + n ? json(route, 200, v).then(() => true) : undefined;
  const { page, ctx, problemas } = await abrir({ extras: [R('meus_simulados', [{ id: 's1', titulo: 'Simulado 1', status: 'em_andamento', total_questoes: 20, respondidas: 7 }]), R('resumo_erros', [{ materia: 'Ética', total: 3, recorrentes: 0, dominadas: 0, devidas: 2 }])] });
  await page.locator('#pxT', { hasText: 'Retome seu simulado' }).waitFor();
  assert.match(await page.locator('.prox-l li').first().innerText(), /Revise 2 questões hoje/);
  await page.click('[data-act="perfil"]');
  assert.ok(await page.locator('.menu-perfil-pop', { hasText: 'Sair' }).isVisible());
  await page.keyboard.press('Escape');
  assert.equal(await foco(page), 'perfil');
  assert.deepEqual(problemas, []); await ctx.close();
});
