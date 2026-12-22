// Menu no celular (390 px): com login, todas as abas precisam aparecer no painel "Mais"
// e abrir pelo toque, sem um botão cobrir o outro.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir, irPara } from './_infra.mjs';

test('no celular nenhum botão do menu cobre outro e toda aba abre pelo toque', async () => {
  const { page, ctx, problemas } = await abrir({
    contexto: { viewport: { width: 390, height: 844 } },
    extras: [async ({ route, p, json }) => {
      if (p === '/rest/v1/rpc/meus_simulados' || p === '/rest/v1/rpc/meus_cadernos') { await json(route, 200, []); return true; }
      return undefined;
    }]
  });
  await page.waitForSelector('#side [data-tab=simulados]', { state: 'attached' });
  await page.click('#navInf [data-act="menu-abrir"]');
  await page.locator('#side [data-tab=simulados]').waitFor({ state: 'visible' });
  const caixas = await page.$$eval('#side .nav-btn', bs => bs.filter(b => b.checkVisibility()).map(b => { const r = b.getBoundingClientRect(); return [r.top, r.bottom]; }).sort((a, b) => a[0] - b[0]));
  for (let i = 1; i < caixas.length; i++) assert.ok(caixas[i][0] >= caixas[i - 1][1] - 1, `botões ${i - 1} e ${i} sobrepostos`);
  const abas = await page.$$eval('#side [data-act=tab]', bs => bs.map(b => b.dataset.tab));
  assert.ok(abas.includes('simulados') && abas.includes('desempenho') && abas.includes('editais'));
  for (const t of abas) {
    await irPara(page, t);   // abre "Mais" e toca na aba
    await page.waitForSelector(`#side [data-tab="${t}"][aria-current=page]`, { state: 'attached' });
    assert.equal(await page.locator('.app.menu-aberto').count(), 0, t + ': o painel fecha ao escolher');
  }
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'a página não rola para o lado');
  assert.deepEqual(problemas, []);
  if (process.env.FOTO) await page.screenshot({ path: process.env.FOTO });
  await ctx.close();
});
