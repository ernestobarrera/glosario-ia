-- Que paginas se ofrecen a los buscadores.
--
-- Por que existe: hasta diciembre de 2026 todo el sitio llevaba
-- `noindex, nofollow` desde _quarto.yml, porque ninguna ficha estaba revisada y
-- abrir a buscadores contenido sanitario sin revisar lo expondria fuera de
-- contexto: quien llega desde Google entra directo en la ficha, sin pasar por
-- la portada ni por el aviso. Con fichas ya revisadas, el interruptor pasa a ser
-- de cada pagina:
--
--   - una ficha (tiene `estado`) se indexa solo si esta `revisada`. Pasar una
--     ficha a revisada la abre a los buscadores sin tocar nada mas;
--   - cualquier otra pagina se indexa solo si declara `indexar: true`. Por
--     defecto NO: una pagina nueva o una lamina del Atlas queda fuera hasta que
--     alguien lo decida.
--
-- Lo excluido lleva `noindex, follow`, no `nofollow`: el buscador no lista la
-- pagina, pero sigue sus enlaces y asi llega a las fichas revisadas que enlaza.
--
-- herramientas/sitemap_indexable.py saca del sitemap lo que este filtro marca,
-- leyendo el HTML generado, y validar.ps1 comprueba las dos cosas.

function Meta(meta)
  local indexable

  if meta.estado then
    indexable = pandoc.utils.stringify(meta.estado) == "revisada"
  else
    indexable = meta.indexar == true
  end

  if not indexable then
    quarto.doc.include_text("in-header", '<meta name="robots" content="noindex, follow">')
  end

  return nil
end
