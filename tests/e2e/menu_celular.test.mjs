// Menu no celular (390 px): com login, todas as abas precisam caber na barra
// rolável, sem ficar por baixo dos botões de backup.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { abrir } from './_infra.mjs';

test('no celular nenhum botão do menu cobre outro e toda aba abre pelo toque', async () => {
  const { page, ctx, problemas } = await abrir({
    contexto: { viewport: { width: 390, height: 844 } },
    extras: [async ({ route, p, json }) => {
      if (p === '/rest/v1/rpc/meus_simulados' || p === '/rest/v1/rpc/meus_cadernos') { await json(route, 200, []); return true; }
      return undefined;
    }]
  });
  await page.waitForSelector('#side [data-tab=simulados]');
  const caixas = await page.$$eval('#side .nav-btn', bs => bs.map(b => b.getBoundingClientRect()).filter(r => r.width).map(r => [r.left, r.right]).sort((a, b) => a[0] - b[0]));
  for (let i = 1; i < caixas.length; i++) assert.ok(caixas[i][0] >= caixas[i - 1][1] - 1, `botões ${i - 1} e ${i} sobrepostos`);
  const abas = await page.$$eval('#side [data-act=tab]', bs => bs.filter(b => !b.disabled && b.offsetWidth).map(b => b.dataset.tab));
  assert.ok(abas.includes('simulados') && abas.includes('desempenho') && abas.includes('editais'));
  for (const t of abas) {
    await page.click(`#side [data-tab="${t}"]`);
    await page.waitForSelector(`#side [data-tab="${t}"][aria-current=page]`);
    assert.ok(await page.$eval(`#side [data-tab="${t}"]`, b => { const r = b.getBoundingClientRect(); return r.left >= 0 && r.right <= innerWidth; }), t + ' fora da tela');
  }
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'a página não rola para o lado');
  assert.deepEqual(problemas, []);
  if (process.env.FOTO) await page.screenshot({ path: process.env.FOTO });
  await ctx.close();
});
