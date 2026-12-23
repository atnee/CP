/* Aviso de erros do site (Sprint 8, migração 0026). Usado por index.html e admin.html.
   Só avisa de erro do próprio site e com a pessoa logada; falha de rede, login expirado,
   extensões do navegador e erros já tratados na tela ficam de fora. Nada de texto digitado,
   resposta ou conteúdo de questão é enviado: só mensagem, arquivo:linha e navegador.
   Banco sem a 0026: para de tentar até recarregar. */
window.ERROS = (() => {
  'use strict';
  const MAX_PAGINA = 10, MAX_FILA = 5;
  const vistos = new Set(), fila = [];
  let cfg = null, enviados = 0, parado = false;

  const IGNORAR = /^(uncaught )?(typeerror: )?(script error\.?$|failed to fetch|load failed|networkerror|the network connection was lost|a network error|sem login|sess[aã]o expirada|resizeobserver loop)/i;
  function navegador() {
    const u = navigator.userAgent;
    const m = /(Edg|OPR|SamsungBrowser|Firefox|FxiOS|CriOS|Chrome)\/(\d+)/.exec(u) || (/Safari\//.test(u) && /(Version)\/(\d+)/.exec(u));
    const nome = m ? ({ Edg: 'Edge', OPR: 'Opera', SamsungBrowser: 'Samsung', FxiOS: 'Firefox', CriOS: 'Chrome', Version: 'Safari' }[m[1]] || m[1]) + ' ' + m[2] : 'Outro';
    const so = /Android/.test(u) ? 'Android' : /iPhone|iPad/.test(u) ? 'iOS' : /Windows/.test(u) ? 'Windows' : /Mac OS/.test(u) ? 'macOS' : /Linux/.test(u) ? 'Linux' : '';
    return nome + (so ? ' · ' + so : '');
  }
  /* "https://site/pasta/index.html?x#y:10:5" → "index.html:10:5"; de outra origem → '' */
  function lugar(url, linha, coluna) {
    try {
      const u = new URL(url, location.href);
      if (u.origin !== location.origin) return '';
      return (u.pathname.split('/').pop() || 'index.html') + (linha ? ':' + linha + ':' + (coluna || 0) : '');
    } catch (e) { return ''; }
  }
  function lugarDaPilha(pilha) {
    for (const l of String(pilha || '').split('\n')) {
      const m = /((?:https?|blob|chrome-extension|moz-extension|safari-web-extension):[^\s()]+?):(\d+):(\d+)\)?$/.exec(l.trim());
      if (m) return lugar(m[1], m[2], m[3]);   // só a primeira: é onde quebrou
    }
    return '';
  }
  async function mandar(x) {
    if (parado || enviados >= MAX_PAGINA) return;
    enviados++;
    try { await cfg.enviar({ p_pagina: cfg.pagina, p_mensagem: x.mensagem, p_local: x.local, p_navegador: navegador() }); }
    catch (e) { parado = true; }   // sem a migração, sem rede ou sem permissão: não insiste
  }
  function registrar(mensagem, local) {
    const msg = String(mensagem || '').trim().slice(0, 300);
    if (!msg || IGNORAR.test(msg)) return;
    const chave = msg + '|' + local;
    if (vistos.has(chave) || vistos.size > 100) return;
    vistos.add(chave);
    if (cfg && cfg.logado()) mandar({ mensagem: msg, local });
    else if (fila.length < MAX_FILA) fila.push({ mensagem: msg, local });
  }
  window.addEventListener('error', e => {
    if (!e.message) return;   // imagem ou arquivo que não carregou
    const local = lugar(e.filename || '', e.lineno, e.colno);
    if (e.filename && local) registrar(e.message, local);
  });
  window.addEventListener('unhandledrejection', e => {
    const r = e.reason;
    if (!(r instanceof Error) || r.name === 'AbortError' || r.status !== undefined) return;   // com status = resposta do servidor, já contada em http()
    const local = lugarDaPilha(r.stack);
    if (local) registrar(r.name + ': ' + r.message, local);
  });
  return {
    /* pagina: 'app' | 'painel'; enviar(corpo): promessa; logado(): boolean */
    iniciar(c) { cfg = c; this.soltar(); },
    /* depois do login: manda o que aconteceu antes dele */
    soltar() { if (cfg && cfg.logado()) for (const x of fila.splice(0)) mandar(x); },
    /* resposta 5xx do servidor; sem os parâmetros da busca */
    http(status, caminho) {
      const p = String(caminho).split('?')[0];
      if (status >= 500 && p !== 'rpc/registrar_erro') registrar('HTTP ' + status + ' em ' + p, 'servidor');
    }
  };
})();
