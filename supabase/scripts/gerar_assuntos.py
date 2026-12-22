#!/usr/bin/env python3
"""Valida dados/assuntos.json contra dados/questoes.json e gera a migração 0022.

  python3 supabase/scripts/gerar_assuntos.py            valida e grava a migração
  python3 supabase/scripts/gerar_assuntos.py --conferir valida e confere se a migração está em dia
  python3 supabase/scripts/gerar_assuntos.py --resumo   mostra o nº de questões por matéria e assunto

A lógica do banco fica em assuntos_oficiais.modelo.sql; os dados entram no lugar de {{DADOS}}.
"""
import json, re, sys, unicodedata
from collections import Counter
from pathlib import Path

AQUI = Path(__file__).resolve().parent
RAIZ = AQUI.parents[1]
MODELO = AQUI / 'assuntos_oficiais.modelo.sql'
SAIDA = RAIZ / 'supabase/migrations/20261218000022_assuntos_oficiais.sql'


def norm(s):
    s = ''.join(c for c in unicodedata.normalize('NFD', s) if not unicodedata.combining(c))
    return re.sub(r'\s+', ' ', s).strip().lower()


def sem_repetir(pares):   # o json do Python aceita chave repetida em silêncio; aqui é erro
    d = dict(pares)
    if len(d) != len(pares):
        raise SystemExit('chave repetida no JSON: ' + ', '.join(k for k, n in Counter(k for k, _ in pares).items() if n > 1))
    return d


def carregar():
    fonte = json.loads((RAIZ / 'dados/assuntos.json').read_text('utf-8'), object_pairs_hook=sem_repetir)
    questoes = json.loads((RAIZ / 'dados/questoes.json').read_text('utf-8'))['q']
    erros, arvore = [], {}   # (área, matéria) -> caminhos em ordem

    def desce(lista, pai, caminhos, onde):
        vistos = set()
        for a in lista:
            nome = a['nome']
            if norm(nome) in vistos: erros.append(f'{onde}: assunto repetido "{nome}"')
            vistos.add(norm(nome))
            if not nome or nome != nome.strip() or len(nome) > 120 or ' > ' in nome or '$' in nome: erros.append(f'{onde}: nome inválido "{nome}"')
            if set(a) - {'nome', 'filhos'}: erros.append(f'{onde}: campo desconhecido em "{nome}"')
            if len(pai) >= 3: erros.append(f'{onde}: "{nome}" passa de 3 níveis')
            caminhos.append(' > '.join(pai + [nome]))
            desce(a.get('filhos', []), pai + [nome], caminhos, onde)

    for m in fonte['materias']:
        k = (m['area'], m['materia'])
        if k in arvore: erros.append(f'matéria repetida: {k}')
        arvore[k] = []
        desce(m['assuntos'], [], arvore[k], ' / '.join(k))

    por_id = {q['id']: (q['area'], q['materia']) for q in questoes}
    if len(por_id) != len(questoes): erros.append('ids repetidos em questoes.json')
    marc = fonte['questoes']
    for i in por_id.keys() - marc.keys(): erros.append(f'sem assunto: {i}')
    for i in marc.keys() - por_id.keys(): erros.append(f'id desconhecido: {i}')
    for k in set(por_id.values()) - arvore.keys(): erros.append(f'matéria sem árvore: {k}')
    usos = {}   # (área, matéria, caminho) -> ids, na ordem de questoes.json
    for i, k in por_id.items():
        l = marc.get(i, [])
        if i in marc and (not 1 <= len(l) <= 2 or len(set(l)) != len(l)): erros.append(f'{i}: use 1 ou 2 assuntos diferentes')
        for c in l:
            if c not in arvore.get(k, []): erros.append(f'{i}: "{c}" não existe em {k}')
            usos.setdefault((*k, c), []).append(i)
        if len(l) == 2 and (l[0].startswith(l[1] + ' > ') or l[1].startswith(l[0] + ' > ')): erros.append(f'{i}: assunto e o próprio subassunto')
    for k, cs in arvore.items():
        for c in cs:
            if not any((*k, x) in usos for x in cs if x == c or x.startswith(c + ' > ')): erros.append(f'{k}: assunto sem questão "{c}"')
    if erros: raise SystemExit('\n'.join(['dados/assuntos.json com erro:'] + erros))
    return arvore, usos, por_id, marc


def main():
    arvore, usos, por_id, marc = carregar()
    if '--resumo' in sys.argv:
        for k, cs in arvore.items():
            print(f'{k[0]} / {k[1]}: {sum(v == k for v in por_id.values())} questões, {len(cs)} assuntos')
            for c in cs: print(f'   {len(usos.get((*k, c), [])):3}  {c}')
    t = lambda s: "'" + s.replace("'", "''") + "'"
    linhas = [f'  ({t(a)}, {t(m)}, {t(c)},\n   {t(" ".join(usos[(a, m, c)]))})' for (a, m), cs in arvore.items() for c in cs if (a, m, c) in usos]
    sql = MODELO.read_text('utf-8').replace('{{DADOS}}', ',\n'.join(linhas))
    print(f'{len(por_id)} questões, {len(arvore)} matérias, {sum(map(len, arvore.values()))} assuntos, {sum(len(l) == 2 for l in marc.values())} questões com 2 assuntos')
    if '--conferir' in sys.argv:
        if not SAIDA.exists() or SAIDA.read_text('utf-8') != sql: raise SystemExit('A migração está desatualizada: rode sem --conferir.')
        print('migração em dia')
    elif '--resumo' not in sys.argv:
        SAIDA.write_text(sql, 'utf-8')
        print(f'{SAIDA.relative_to(RAIZ)}: {len(sql.encode()) // 1024} KB')


main()
