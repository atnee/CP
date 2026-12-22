// Testes E2E das figuras no Storage (Sprint 6): o app assina em lote as figuras já
// enviadas, usa imagens.dados como reserva (sem a migração, sem caminho, falha ao
// assinar, URL vencida ou de outra origem) e o painel envia as pendentes.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { env, abrir, esperar, irPara, SB, ROOT } from './_infra.mjs';

const PNG_B64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
const PNG = 'data:image/png;base64,' + PNG_B64;
const sha = t => createHash('sha256').update(t).digest('hex');
const nomeDe = (id, dados) => `${id}-${sha(dados).slice(0, 16)}.png`;
const ASSINAR = '/storage/v1/object/sign/figuras';

/* st.imagens: id -> { dados, caminho }; st.objetos: caminho -> { tipo, bytes } */
const novo = (imagens, extra = {}) => ({ imagens, objetos: new Map(), validas: new Set(), n: 0, registros: [], uploads: [], ...extra });
function figurasServidor(st) {
  return async ({ route, req, url, p, m, body, json: responder }) => {
    const json = async (...a) => { await responder(...a); return true; };
    if (p === '/rest/v1/perfis' && m === 'GET') return json(route, 200, [{ papel: st.papel || 'estudante', versao_termos: '2026-12-18-rascunho', aceitou_termos_em: '2026-12-01T00:00:00Z' }]);
    if (p === '/rest/v1/imagens') {
      const sel = url.searchParams.get('select'), ids = [...(url.searchParams.get('id') || '').matchAll(/"([^"]*)"/g)].map(x => decodeURIComponent(x[1]));
      if (sel.includes('caminho') && st.semMigracao) return json(route, 400, { code: '42703', message: 'column imagens.caminho does not exist' });
      if (sel.includes('dados') && st.semDados) return json(route, 500, { message: 'indisponível' });
      return json(route, 200, ids.filter(id => st.imagens[id]).map(id => sel.includes('caminho') ? { id, caminho: st.imagens[id].caminho || null } : { id, dados: st.imagens[id].dados }));
    }
    if (p === ASSINAR && m === 'POST') {
      if (st.falhaAssinar) return json(route, 500, { message: 'storage fora do ar' });
      return json(route, 200, body.paths.map(path => {
        if (st.erroItem === path) return { path, signedURL: null, error: 'Either the object does not exist or you do not have access to it' };
        const t = 't' + (++st.n); st.validas.add(t);
        const rel = `/object/sign/figuras/${path}?token=${t}`;
        return { path, error: null, signedURL: st.origem ? st.origem + '/storage/v1' + rel : rel };
      }));
    }
    if (p.startsWith(ASSINAR + '/') && m === 'GET') {
      if (!st.validas.has(url.searchParams.get('token')) || st.arquivoQuebrado) return json(route, 400, { statusCode: '400', error: 'InvalidJWT', message: 'jwt expired' });
      await route.fulfill({ status: 200, contentType: 'image/png', body: Buffer.from(PNG_B64, 'base64') }); return true;
    }
    if (p.startsWith('/storage/v1/object/figuras/') && m === 'POST') {
      const nome = decodeURIComponent(p.slice('/storage/v1/object/figuras/'.length));
      st.uploads.push({ nome, tipo: req.headers()['content-type'], upsert: req.headers()['x-upsert'] });
      if (st.atraso) await new Promise(r => setTimeout(r, st.atraso));
      if (st.falhaUpload && nome.startsWith(st.falhaUpload + '-')) return json(route, 400, { statusCode: '403', error: 'Unauthorized', message: 'new row violates row-level security policy' });
      st.objetos.set(nome, true);
      return json(route, 200, { Key: 'figuras/' + nome });
    }
    const rpc = p.startsWith('/rest/v1/rpc/') ? p.slice(13) : '';
    if (rpc === 'opcoes_filtros') return json(route, 200, [{ src: 'oficial', area: 'Direito', banca: 'FGV', prova: 'P', materia: 'Ética', ano: 2025, tipo: 'ME', total: 2, respondidas: 0, acertadas: 0 }]);
    if (rpc === 'contar_questoes') return json(route, 200, Object.keys(st.imagens).length);
    if (rpc === 'buscar_questoes') return json(route, 200, Object.keys(st.imagens).map((id, i) => ({ id: 'q-' + id, src: 'oficial', area: 'Direito', banca: 'FGV', orgao: 'OAB', ano: 2025, cargo: 'X', prova: 'P', num: String(i + 1), materia: 'Ética', tipo: 'ME', ctx: '', enun: 'Enunciado', alts: { A: 'a', B: 'b' }, gab: null, img: [id], fonte: '', ordem: i })));
    if (rpc.startsWith('admin_') && rpc.includes('imag')) {
      if (st.semMigracao) return json(route, 404, { code: 'PGRST202', message: 'Could not find the function public.' + rpc });
      const pend = Object.keys(st.imagens).filter(id => !st.imagens[id].caminho).sort();
      if (rpc === 'admin_imagens_situacao') return json(route, 200, { total: Object.keys(st.imagens).length, migradas: Object.keys(st.imagens).length - pend.length, pendentes: pend });
      st.registros.push(body);
      const im = st.imagens[body.p_id];
      if (body.p_sha256 !== sha(im.dados) || body.p_caminho !== nomeDe(body.p_id, im.dados) || !st.objetos.has(body.p_caminho)
          || body.p_bytes !== Buffer.from(im.dados.split(',')[1], 'base64').length) return json(route, 400, { code: '22023', message: 'registro recusado' });
      im.caminho = body.p_caminho;
      return json(route, 200, { id: body.p_id, caminho: body.p_caminho });
    }
    return undefined;
  };
}
const migrada = id => ({ dados: PNG, caminho: nomeDe(id, PNG) });
const pedidos = (fake, trecho) => fake.db.chamadas.filter(c => c.p === '/rest/v1/imagens' && c.q.includes('select=' + trecho));
const assinaturas = fake => fake.db.chamadas.filter(c => c.p === ASSINAR);
/* o script do app é uma função fechada: aqui a página é servida com um gancho só do teste */
async function comGancho(page) {
  const html = await readFile(join(ROOT, 'index.html'), 'utf8'), marca = '/* ==== fim: Storage (Sprint 6) ==== */';
  assert.ok(html.includes(marca));
  await page.route(env.base, r => r.fulfill({ contentType: 'text/html; charset=utf-8',
    body: html.replace(marca, () => marca + '\nwindow.__fig = { get QB() { return QB; }, FIG, qbsImagens, figUrl, qCard, renderView: () => renderView(), get SIM() { return SIM; }, simViewProva, simViewResultado, normalize, blank };\n') }));
  await page.reload();
}
async function questoes(st) {
  const r = await abrir({ extras: [figurasServidor(st)] });
  await comGancho(r.page); r.fake.db.chamadas.length = 0;
  await irPara(r.page, 'questoes');
  await r.page.waitForFunction(n => document.querySelectorAll('.qcard[id^="q-"]').length === n, Object.keys(st.imagens).length);
  return r;
}
const src = (page, id) => page.getAttribute(`img[data-fig="${id}"]`, 'src');
const abriu = (page, id, prefixo) => page.waitForFunction(([i, pre]) => { const im = document.querySelector(`img[data-fig="${i}"]`); if (!im) return false; im.scrollIntoView(); return im.src.startsWith(pre) && im.complete && im.naturalWidth > 0; }, [id, prefixo]);
const PRE = SB + ASSINAR + '/';

test('figuras: assina em lote as enviadas e só busca dados das que faltam', async () => {
  const st = novo({ f1: migrada('f1'), f2: migrada('f2'), f3: { dados: PNG } });
  const { page, ctx, fake, problemas, externos } = await questoes(st);
  await abriu(page, 'f1', PRE); await abriu(page, 'f2', PRE); await abriu(page, 'f3', 'data:image/png');
  assert.equal(assinaturas(fake).length, 1);
  assert.deepEqual(assinaturas(fake)[0].body, { expiresIn: 3600, paths: [st.imagens.f1.caminho, st.imagens.f2.caminho] });
  assert.equal(pedidos(fake, 'id,dados').length, 1);
  assert.match(decodeURIComponent(pedidos(fake, 'id,dados')[0].q), /id=in\.\("f3"\)/);
  const im = page.locator('img[data-fig="f1"]');
  assert.equal(await im.getAttribute('loading'), 'lazy');
  assert.match(await im.getAttribute('alt'), /Trecho da prova original/);
  // enquanto a URL vale, pedir de novo não gera chamada
  const n = fake.db.chamadas.length;
  await page.evaluate(() => __fig.qbsImagens([{ img: ['f1', 'f2', 'f3'] }]));
  assert.equal(fake.db.chamadas.length, n);
  assert.deepEqual(problemas, []); assert.deepEqual(externos, []);
  await ctx.close();
});

test('figuras: banco sem a migração usa dados e lembra disso na sessão', async () => {
  const { page, ctx, fake, problemas } = await questoes(novo({ f1: { dados: PNG } }, { semMigracao: true }));
  await abriu(page, 'f1', 'data:image/png');
  await page.evaluate(() => { delete __fig.QB.img.f1; return __fig.qbsImagens([{ img: ['f1'] }]); });
  assert.equal(pedidos(fake, 'id,caminho').length, 1, 'não pergunta de novo pela coluna ausente');
  assert.equal(pedidos(fake, 'id,dados').length, 2);
  assert.equal(assinaturas(fake).length, 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('figuras: falha ao assinar (tudo ou um item) cai para dados', async () => {
  let r = await questoes(novo({ f1: migrada('f1'), f2: migrada('f2') }, { falhaAssinar: true }));
  await abriu(r.page, 'f1', 'data:image/png'); await abriu(r.page, 'f2', 'data:image/png');
  assert.deepEqual(r.problemas, []);
  await r.ctx.close();
  const st = novo({ f1: migrada('f1'), f2: migrada('f2') }, { erroItem: nomeDe('f2', PNG) });
  r = await questoes(st);
  await abriu(r.page, 'f1', PRE); await abriu(r.page, 'f2', 'data:image/png');
  assert.match(decodeURIComponent(pedidos(r.fake, 'id,dados')[0].q), /id=in\.\("f2"\)/);
  await r.ctx.close();
});

test('figuras: URL vencida é renovada (ao pedir de novo e quando a imagem não abre)', async () => {
  const st = novo({ f1: migrada('f1') });
  const { page, ctx, fake, problemas } = await questoes(st);
  await abriu(page, 'f1', PRE);
  const u1 = await src(page, 'f1');
  await page.evaluate(() => { __fig.FIG.ate.f1 = Date.now() - 1; return __fig.qbsImagens([{ img: ['f1'] }]); });
  assert.equal(assinaturas(fake).length, 2);
  // a imagem na tela venceu: ao falhar, assina de novo e troca o endereço
  st.validas.clear();
  await page.evaluate(() => { __fig.FIG.ate.f1 = Date.now() - 1; __fig.renderView(); });
  await page.waitForFunction(u => { const im = document.querySelector('img[data-fig="f1"]'); return im.src !== u && im.src.includes('token=t3') && im.naturalWidth > 0; }, u1);
  assert.equal(assinaturas(fake).length, 3);
  assert.equal(pedidos(fake, 'id,dados').length, 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('figuras: arquivo que não abre mesmo com URL válida cai para dados uma vez, sem laço', async () => {
  let r = await questoes(novo({ f1: migrada('f1') }, { arquivoQuebrado: true }));
  await abriu(r.page, 'f1', 'data:image/png');
  assert.equal(assinaturas(r.fake).length, 1);
  assert.equal(pedidos(r.fake, 'id,dados').length, 1);
  await r.ctx.close();
  // sem reserva disponível: desiste depois de uma tentativa
  r = await questoes(novo({ f1: migrada('f1') }, { arquivoQuebrado: true, semDados: true }));
  await r.page.locator('img[data-fig="f1"]').scrollIntoViewIfNeeded();
  assert.ok(await esperar(() => pedidos(r.fake, 'id,dados').length === 1));
  await r.page.waitForTimeout(500);
  assert.equal(pedidos(r.fake, 'id,dados').length, 1);
  assert.equal(assinaturas(r.fake).length, 1);
  await r.ctx.close();
});

test('figuras: URL de outra origem é recusada em todas as telas', async () => {
  const { page, ctx, externos, problemas } = await questoes(novo({ f1: migrada('f1') }, { origem: 'https://malicioso.example' }));
  await abriu(page, 'f1', 'data:image/png');
  assert.deepEqual(externos, []);
  const r = await page.evaluate(sb => {
    const { QB, SIM, figUrl, qCard, simViewProva, simViewResultado, normalize, blank } = __fig;
    const ruins = ['https://malicioso.example/storage/v1/object/sign/figuras/a.png?token=x', sb + '.malicioso.example/storage/v1/object/sign/figuras/a.png',
      sb + '@malicioso.example/storage/v1/object/sign/figuras/a.png', sb + '/storage/v1/object/sign/outro/a.png', sb + '/storage/v1/object/sign/figuras/../outro/a.png',
      sb + '/storage/v1/object/public/figuras/a.png', 'javascript:alert(1)', 'data:text/html,x', '//malicioso.example/a.png', null, 5];
    const q = id => ({ id: 'z', questao_id: 'z', tipo: 'ME', enun: 'e', alts: { A: 'a' }, img: [id], materia: 'm', num: 1, prova: 'p', banca: 'b', ordem: 1, situacao: 'acerto' });
    const telas = id => {
      SIM.atual = { simulado: { titulo: 's' }, questoes: [q(id)] }; SIM.i = 0; const prova = simViewProva(); SIM.atual = null;
      SIM.res = { simulado: { titulo: 's' }, regra: {}, por_materia: [], questoes: [q(id)] }; const res = simViewResultado(); SIM.res = null;
      return [qCard(q(id)), prova, res].map(h => (h.match(/<img /g) || []).length);
    };
    const out = ruins.map(v => { QB.img.ruim = v; return [figUrl(v), ...telas('ruim')]; });
    const boa = sb + '/storage/v1/object/sign/figuras/a.png?token=x'; QB.img.boa = boa;
    QB.img.aspas = boa + '" onerror="alert(1)';
    return { out, boa: [figUrl(boa) === boa, ...telas('boa')], aspas: qCard(q('aspas')).includes(' onerror="'), foto: normalize({ ...blank(), profile: { photo: boa } }).profile.photo };
  }, SB);
  for (const l of r.out) assert.deepEqual(l, ['', 0, 0, 0]);
  assert.deepEqual(r.boa, [true, 1, 1, 1]);
  assert.equal(r.aspas, false);
  assert.equal(r.foto, '', 'foto de perfil continua só data:image/');
  assert.deepEqual(problemas, []);
  await ctx.close();
});

/* ---------------------------------------------------------------- painel */
async function painel(st) {
  st.papel ??= 'admin';
  const r = await abrir({ extras: [figurasServidor(st)] });
  await esperar(() => r.fake.db.chamadas.some(c => c.p === '/rest/v1/perfis'));
  await r.page.goto(env.base + 'admin.html#figuras');
  await r.page.waitForSelector('[role=tab]');
  return r;
}
test('painel: envia as pendentes, mostra erro por item, não duplica no clique duplo e retoma', async () => {
  const imagens = { a0: migrada('a0'), zsvg: { dados: 'data:image/svg+xml;base64,PHN2Zy8+' }, zfalso: { dados: 'data:image/png;base64,AAAA' },
    zgrande: { dados: 'data:image/png;base64,' + Buffer.concat([Buffer.from(PNG_B64, 'base64'), Buffer.alloc(2 * 1024 * 1024)]).toString('base64') } };
  for (let i = 1; i <= 10; i++) imagens['b' + String(i).padStart(2, '0')] = { dados: PNG };
  const st = novo(imagens, { falhaUpload: 'b02', atraso: 40 });
  const { page, ctx, fake, problemas } = await painel(st);
  await page.waitForSelector('#figEnviar');
  assert.match(await page.textContent('#figSituacao'), /Total: 14 · No Storage: 1 · Pendentes: 13/);
  assert.match(await page.textContent('#figBloco'), /originais continuam guardados no banco/);
  await page.evaluate(() => { const b = document.querySelector('#figEnviar'); b.click(); b.click(); enviarFiguras(); });
  await page.waitForSelector('#figBarra');
  assert.equal(await page.isDisabled('#figEnviar'), true);
  // trocar de aba durante o envio não interrompe
  await page.click('#aba-indicadores'); await page.click('#aba-figuras');
  await page.waitForSelector('#figFim');
  assert.match(await page.textContent('#figFim'), /9 figuras enviadas e 4 figuras com erro/);
  assert.match(await page.textContent('#figSituacao'), /No Storage: 10 · Pendentes: 4/);
  const erros = await page.$$eval('#figErros li', els => els.map(e => e.textContent));
  assert.equal(erros.length, 4);
  assert.match(erros.find(e => e.startsWith('b02')), /Sem permissão/);
  assert.match(erros.find(e => e.startsWith('zgrande')), /2 MB/);
  assert.match(erros.find(e => e.startsWith('zsvg')), /png, jpeg ou webp/);
  assert.match(erros.find(e => e.startsWith('zfalso')), /não corresponde/);
  assert.equal(st.uploads.length, 10, 'uma subida por figura válida, apesar do clique duplo');
  assert.deepEqual([...new Set(st.uploads.map(u => u.tipo + '|' + u.upsert))], ['image/png|true']);
  assert.equal(st.registros.length, 9);
  // retomar: só o que falta
  st.falhaUpload = ''; delete st.imagens.zsvg; delete st.imagens.zfalso; delete st.imagens.zgrande;
  await page.click('#figEnviar');
  await page.waitForSelector('#figTudo');
  assert.match(await page.textContent('#figFim'), /1 figura enviada\./);
  assert.deepEqual(st.uploads.slice(10).map(u => u.nome), [nomeDe('b02', PNG)]);
  assert.equal(await page.isDisabled('#figEnviar'), true);
  assert.equal(fake.db.chamadas.filter(c => c.m === 'DELETE').length, 0);
  assert.deepEqual(problemas, []);
  await ctx.close();
});

test('painel: banco sem a migração avisa; quem não é admin não vê a aba', async () => {
  let r = await painel(novo({ f1: { dados: PNG } }, { semMigracao: true }));
  await r.page.waitForSelector('#figSemMigracao');
  assert.match(await r.page.textContent('#figSemMigracao'), /0017/);
  assert.equal(await r.page.locator('#figEnviar').count(), 0);
  assert.deepEqual(r.problemas, []);
  await r.ctx.close();
  r = await painel(novo({}, { papel: 'editor' }));
  assert.equal(await r.page.locator('#aba-figuras').count(), 0);
  assert.equal(r.fake.db.chamadas.filter(c => c.p.includes('admin_imagens')).length, 0);
  await r.ctx.close();
});
