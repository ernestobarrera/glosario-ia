#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
Saca del sitemap las paginas que no se ofrecen a los buscadores.

Quarto escribe en sitemap.xml todas las paginas del sitio. Desde que la
indexacion se decide por pagina (filters/robots.lua: solo fichas revisadas y
paginas con `indexar: true`), eso deja en el sitemap paginas marcadas
`noindex`: un sitemap que pide indexar lo que la pagina prohibe es una
contradiccion que Search Console senala como error en cada una.

La fuente de verdad es el HTML generado, no el frontmatter: se quita del
sitemap toda URL cuyo HTML lleve una etiqueta robots con `noindex`. Asi el
sitemap no puede discrepar de lo que la pagina dice, aunque cambie el filtro.

Se ejecuta como post-render de Quarto. A mano, despues de `quarto render`:
    python herramientas/sitemap_indexable.py
"""

import os
import re
import sys
from pathlib import Path

ROBOTS_NOINDEX = re.compile(
    r'<meta\s+name="robots"\s+content="[^"]*\bnoindex\b[^"]*"', re.IGNORECASE
)
URL = re.compile(r"\s*<url>.*?</url>", re.DOTALL)
LOC = re.compile(r"<loc>\s*([^<]+?)\s*</loc>")
SITE_URL = re.compile(r'^\s*site-url:\s*"?([^"\s]+)"?\s*$', re.MULTILINE)


def main() -> int:
    raiz = Path(__file__).resolve().parent.parent
    salida = Path(os.environ.get("QUARTO_PROJECT_OUTPUT_DIR", raiz / "_site"))
    if not salida.is_absolute():
        salida = raiz / salida
    sitemap = salida / "sitemap.xml"
    if not sitemap.exists():
        print("sitemap_indexable: no hay sitemap.xml; nada que hacer")
        return 0

    base = SITE_URL.search((raiz / "_quarto.yml").read_text(encoding="utf-8"))
    if not base:
        sys.exit("sitemap_indexable: falta website.site-url en _quarto.yml")
    base = base.group(1).rstrip("/") + "/"

    texto = sitemap.read_text(encoding="utf-8")
    quitadas = 0
    conservadas = 0

    def filtrar(bloque: re.Match) -> str:
        nonlocal quitadas, conservadas
        loc = LOC.search(bloque.group(0))
        if not loc or not loc.group(1).startswith(base):
            conservadas += 1
            return bloque.group(0)
        relativa = loc.group(1)[len(base):]
        if relativa == "" or relativa.endswith("/"):
            relativa += "index.html"
        pagina = salida / relativa
        if pagina.exists():
            cabeza = pagina.read_text(encoding="utf-8", errors="replace")
            cabeza = cabeza.split("</head>", 1)[0]
            if ROBOTS_NOINDEX.search(cabeza):
                quitadas += 1
                return ""
        conservadas += 1
        return bloque.group(0)

    nuevo = URL.sub(filtrar, texto)
    if nuevo != texto:
        sitemap.write_text(nuevo, encoding="utf-8", newline="\n")
    print(f"sitemap_indexable: {conservadas} URL en el sitemap, {quitadas} retiradas por noindex")
    return 0


if __name__ == "__main__":
    sys.exit(main())
