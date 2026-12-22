// Redesign Gabariva: em 360, 768, 1366 e 1920 px (e 683 px, o mesmo que 1366 px com zoom de 200%),
// nos dois temas, nenhuma tela rola para os lados, todo texto tem contraste de 4,5:1 (3:1 se grande)
// e os botões principais têm pelo menos 44 px de altura.
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir } from './_infra.mjs';

const TEXTO = 'Língua Portuguesa\n1. Interpretação de textos\n2. Pontuação\nÉtica\n1. Princípios\n2. Deveres';
const NOME = 'Tribunal Regional do Trabalho da 2ª Região, Analista Judiciário, Área Judiciária, Oficial de Justiça Avaliador Federal';
const TELAS = ['dashboard', 'questoes', 'cadernos', 'simulados', 'editais', 'disciplinas', 'registrar', 'tracker', 'revisao', 'jardim', 'desempenho', 'config'];

const dias = n => new Date(Date.now() - n * 864e5).toLocaleDateString('en-CA');
const J = (p, v) => c => c.p === '/rest/v1/rpc/' + p ? c.json(c.route, 200, v).then(() => true) : undefined;
/* respostas de teste para as telas que só aparecem com as migrações do servidor */
const extras = [J('resumo_erros',[{materia:'Ética',total:6,recorrentes:2,dominadas:1,devidas:3},{materia:'Circuitos',total:4,recorrentes:0,dominadas:1,devidas:0}]),
 J('caderno_erros',{itens:[{questao_id:'fgv-t-1',materia:'Ética',banca:'FGV',orgao:'OAB',ano:2025,recorrente:true,lapsos:2,estado:'reaprendendo',proxima_revisao:new Date().toISOString(),enun:'Qual alternativa está correta?',gab:'B',tipo:'ME',motivo_erro:'pegadinha'}],total:1,contagens:{recorrentes:1,acertadas_depois:0}}),
 J('meus_simulados',[{id:'s1',titulo:'Simulado de quinta',status:'em_andamento',total_questoes:20,respondidas:7,iniciado_em:new Date().toISOString(),regra_nome:'Padrão'},{id:'s2',titulo:'Simulado TRF',status:'finalizado',total_questoes:20,iniciado_em:new Date().toISOString(),regra_nome:'Cebraspe',resumo:{nota_liquida:12,nota_maxima:20,percentual_liquido:.6}}]),
 J('meus_cadernos',[{id:'c1',nome:'Ética FGV',filtros:{banca:'FGV'},total:20,respondidas:8,acertos:5,ciclo:1},{id:'c2',nome:'Circuitos',filtros:{materia:'Circuitos'},total:12,respondidas:0,acertos:0,ciclo:1}]),
 J('meu_desempenho',{periodo:{de:dias(29),ate:dias(0),dias:30},amostra_minima:10,totais:{tentativas:42,questoes_unicas:30,taxa_acerto:.62,horas_estudo:2.4,tempo:{mediana_ms:62000,medio_ms:70000,n_com_tempo:40},primeira:{n:30,acertos:18,taxa:.6,ic95:[.42,.75]},repeticao:{n:12,acertos:8,taxa:.667}},sequencia:{atual:3,maior:9,dias_estudados_30:12},comparacao:{anterior:{taxa_primeira:.5},delta:{taxa_primeira_pp:10,tentativas:8}},estado_atual:{ultima_errada:9,questoes_respondidas:30},por_dia:[{dia:dias(3),tentativas:12,acertos:8,primeiras:8,acertos_primeira:5,taxa_primeira:.625},{dia:dias(1),tentativas:30,acertos:18,primeiras:22,acertos_primeira:13,taxa_primeira:.59}],por_materia:[{nome:'Ética',taxa_primeira:.5,ic95_primeira:[.3,.7],primeiras:18,taxa_geral:.55,n:25},{nome:'Circuitos',taxa_primeira:.75,ic95_primeira:[.4,.9],primeiras:8,taxa_geral:.8,n:17,amostra_pequena:true}],calendario:{de:dias(118),ate:dias(0),dias:[{dia:dias(1),n:30}]}})];

function auditar() {
  const cv = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true });
  const cor = c => { cv.clearRect(0, 0, 1, 1); cv.fillStyle = c; cv.fillRect(0, 0, 1, 1); const d = cv.getImageData(0, 0, 1, 1).data; return [d[0], d[1], d[2], d[3] / 255]; };
  const lum = c => c.slice(0, 3).map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4).reduce((s, v, i) => s + v * [.2126, .7152, .0722][i], 0);
  const sobre = (a, b) => [0, 1, 2].map(i => a[i] * a[3] + b[i] * (1 - a[3])).concat(1);
  const fundo = e => { const l = []; for (; e; e = e.parentElement) { const c = cor(getComputedStyle(e).backgroundColor); if (c[3]) { l.push(c); if (c[3] === 1) break; } } return l.reverse().reduce((b, c) => sobre(c, b), [255, 255, 255, 1]); };
  const ruins = [], baixos = [];
  const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (w.nextNode()) {
    const e = w.currentNode.parentElement;
    if (!w.currentNode.data.trim() || !e.checkVisibility({ visibilityProperty: true, opacityProperty: true }) || e.closest('svg,script,style,.sr-only,:disabled,option,.toast')) continue;
    const s = getComputedStyle(e), f = fundo(e), t = sobre(cor(s.color), f), [a, b] = [lum(t), lum(f)].sort((x, y) => y - x), r = (a + .05) / (b + .05);
    const px = parseFloat(s.fontSize), grande = px >= 24 || (px >= 18.66 && +s.fontWeight >= 700);
    if (r < (grande ? 3 : 4.5)) ruins.push(`${r.toFixed(2)} "${w.currentNode.data.trim().slice(0, 30)}" .${e.className}`);
  }
  for (const b of document.querySelectorAll('.btn,.nav-btn,.icon-btn,.nav-inf button')) if (b.offsetParent && b.getBoundingClientRect().height < 43.5) baixos.push(b.textContent.trim() || b.className);
  return { sobra: document.documentElement.scrollWidth - innerWidth, ruins: [...new Set(ruins)], baixos: [...new Set(baixos)] };
}

describe('visual', { concurrency: 4 }, () => { for (const comEdital of [false, true]) for (const tema of ['light', 'dark']) test(`${comEdital ? 'com' : 'sem'} edital, tema ${tema}, 5 larguras`, async () => {
  const { page, ctx, problemas } = await abrir({ extras, contexto: { reducedMotion: 'reduce' } });
  const ir = t => page.evaluate(t => document.querySelector(`#side [data-tab="${t}"]`).click(), t);   // o mesmo botão do menu, também quando ele está recolhido
  if (comEdital) {
    await page.click('#side [data-tab="editais"]'); await page.click('[data-act="imp-toggle"]'); await page.click('#impModoTexto');
    await page.fill('#impText', TEXTO); await page.click('#impConferir'); await page.fill('#impName', NOME); await page.click('#impSave'); await page.waitForSelector('#proxAcao');
    await page.click('#side [data-tab="questoes"]'); await page.click('[data-act="q-pick"][data-id="fgv-t-1"][data-l="A"]'); await page.click('[data-act="q-answer"][data-id="fgv-t-1"]');
  }
  const falhas = [];
  {
    if (await page.getAttribute('html', 'data-mode') !== tema) await page.click('#btnTema');
    assert.equal(await page.getAttribute('html', 'data-mode'), tema);
    for (const width of [360, 683, 768, 1366, 1920]) {
      await page.setViewportSize({ width, height: 800 });
      for (const t of TELAS) {
        await ir(t); await page.waitForFunction(t => document.querySelector(`#side [data-tab="${t}"]`).getAttribute('aria-current') === 'page', t, { timeout: 5000 }); await page.waitForTimeout(120);
        const r = await page.evaluate(auditar);
        if (r.sobra > 0 || r.ruins.length || r.baixos.length) falhas.push(`${t} ${width} ${tema}: ${JSON.stringify(r)}`);
      }
      if (!comEdital) {
        await ir('editais'); await page.click('[data-act="ed-exemplo"]');
        const r = await page.evaluate(auditar); if (r.sobra > 0 || r.ruins.length) falhas.push(`exemplo ${width} ${tema}: ${JSON.stringify(r)}`);
        await page.keyboard.press('Escape');
      }
    }
  }
  assert.deepEqual(falhas, []); assert.deepEqual(problemas, []);
  await ctx.close();
}); });
