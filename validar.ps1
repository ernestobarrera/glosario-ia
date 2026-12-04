[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$raiz = Split-Path -Parent $MyInvocation.MyCommand.Path
$carpetaTerminos = Join-Path $raiz "terminos"
$carpetaAtlas = Join-Path $raiz "atlas"
$carpetaSitio = Join-Path $raiz "_site"
$errores = [System.Collections.Generic.List[string]]::new()
$avisos = [System.Collections.Generic.List[string]]::new()

function Quitar-Comillas {
  param([string]$Valor)

  $resultado = $Valor.Trim()
  if (
    $resultado.Length -ge 2 -and
    (
      ($resultado.StartsWith('"') -and $resultado.EndsWith('"')) -or
      ($resultado.StartsWith("'") -and $resultado.EndsWith("'"))
    )
  ) {
    return $resultado.Substring(1, $resultado.Length - 2)
  }

  return $resultado
}

function Leer-YamlPlano {
  param([string]$Texto)

  $datos = @{}
  $claveActual = $null

  foreach ($linea in ($Texto -split "\r?\n")) {
    if ($linea -match "^\s*#") {
      continue
    }

    if ($linea -match "^([A-Za-z0-9-]+):\s*(.*)$") {
      $claveActual = $Matches[1]
      $valor = $Matches[2]
      if ([string]::IsNullOrWhiteSpace($valor)) {
        $datos[$claveActual] = [System.Collections.Generic.List[string]]::new()
      }
      else {
        $datos[$claveActual] = Quitar-Comillas $valor
      }
      continue
    }

    if ($null -ne $claveActual -and $linea -match "^\s+-\s+(.+?)\s*$") {
      if ($datos[$claveActual] -isnot [System.Collections.Generic.List[string]]) {
        $datos[$claveActual] = [System.Collections.Generic.List[string]]::new()
      }
      $datos[$claveActual].Add((Quitar-Comillas $Matches[1]))
    }
  }

  return $datos
}

function Leer-Ficha {
  param([System.IO.FileInfo]$Archivo)

  $texto = Get-Content -LiteralPath $Archivo.FullName -Encoding UTF8 -Raw
  $coincidencia = [regex]::Match(
    $texto,
    "\A---\s*\r?\n(?<yaml>[\s\S]*?)\r?\n---\s*\r?\n(?<body>[\s\S]*)"
  )

  if (-not $coincidencia.Success) {
    $errores.Add("$($Archivo.Name): frontmatter ausente o mal delimitado")
    return $null
  }

  return [pscustomobject]@{
    Archivo = $Archivo
    Meta = Leer-YamlPlano $coincidencia.Groups["yaml"].Value
    Cuerpo = $coincidencia.Groups["body"].Value
    Texto = $texto
  }
}

function Registrar-Error {
  param([string]$Mensaje)
  $errores.Add($Mensaje)
}

function Registrar-Aviso {
  param([string]$Mensaje)
  $avisos.Add($Mensaje)
}

$taxonomia = Leer-YamlPlano (
  Get-Content -LiteralPath (Join-Path $raiz "taxonomia.yml") -Encoding UTF8 -Raw
)
$categoriasPermitidas = @($taxonomia["categories"])

# Las frases de tema son un mapa y el lector plano de arriba solo entiende listas,
# asi que se leen aparte. Son contenido editorial: viven en taxonomia.yml junto a
# la categoria que describen y filters/temas.lua las lleva a la pagina de Temas.
$frasesTema = @{}
$textoTaxonomia = Get-Content -LiteralPath (Join-Path $raiz "taxonomia.yml") -Encoding UTF8 -Raw
# Comillas simples: entre dobles, PowerShell tomaria el $(...) del regex por
# una subexpresion suya.
$bloqueFrases = [regex]::Match($textoTaxonomia, '(?ms)^frases:\s*?$(?<cuerpo>.*?)(?=^\S|\z)')
if ($bloqueFrases.Success) {
  foreach ($linea in [regex]::Matches($bloqueFrases.Groups["cuerpo"].Value, '(?m)^\s+"(?<categoria>[^"]+)":\s*"(?<frase>[^"]*)"\s*$')) {
    $frasesTema[$linea.Groups["categoria"].Value] = $linea.Groups["frase"].Value
  }
}
$estadosPermitidos = @($taxonomia["estados"])
$tiposPermitidos = @($taxonomia["tipos"])

if (
  $categoriasPermitidas.Count -eq 0 -or
  $estadosPermitidos.Count -eq 0 -or
  $tiposPermitidos.Count -eq 0
) {
  Registrar-Error "taxonomia.yml: faltan categories, estados o tipos"
}

# Sistema de color de tema.
#
# El tono de cada categoria se declara una sola vez, en styles.css, y lo leen
# tres consumidores: la plantilla de la portada, la regla de los listados y
# filters/matices.lua para la ficha. Aqui se comprueba que la tabla cubre la
# taxonomia y que los tres siguen enganchados. Hasta la fase 2 el color existia
# solo en la portada, asi que esta comprobacion tambien es la que impide que
# vuelva a encogerse sin que nada avise.
function Slug-Categoria {
  param([string]$Valor)

  $plano = [string]::Join("", (
    $Valor.Normalize([Text.NormalizationForm]::FormD).ToCharArray() | Where-Object {
      [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne
        [Globalization.UnicodeCategory]::NonSpacingMark
    }
  ))
  $plano = [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToLower($plano)
  return ([regex]::Replace($plano, "[^a-z0-9]+", "-")).Trim("-")
}

# El token que Quarto pone en el manejador de cada etiqueta de categoria de un
# listado: base64(encodeURIComponent(categoria)). Se recalcula aqui en vez de
# copiarlo, de modo que si Quarto cambiara el mecanismo la validacion lo dice.
function Token-Categoria {
  param([string]$Valor)

  return [Convert]::ToBase64String(
    [Text.Encoding]::UTF8.GetBytes([Uri]::EscapeDataString($Valor))
  )
}

$rutaEstilos = Join-Path $raiz "styles.css"
$estilos = Get-Content -LiteralPath $rutaEstilos -Encoding UTF8 -Raw
$tokensTaxonomia = @{}

foreach ($categoria in $categoriasPermitidas) {
  $slugCategoria = Slug-Categoria $categoria
  $token = Token-Categoria $categoria
  $tokensTaxonomia[$token] = $categoria

  if ($estilos.IndexOf("--h-$slugCategoria" + ":", [StringComparison]::Ordinal) -lt 0) {
    Registrar-Error "styles.css: la categoria '$categoria' no tiene tono '--h-$slugCategoria'"
  }
}

$rutaPlantilla = Join-Path (Join-Path $raiz "templates") "listado-portada.ejs.md"
if (-not (Test-Path -LiteralPath $rutaPlantilla)) {
  Registrar-Error "falta templates/listado-portada.ejs.md"
}
else {
  $plantillaPortada = Get-Content -LiteralPath $rutaPlantilla -Encoding UTF8 -Raw
  if ($plantillaPortada.IndexOf("var(--h-", [StringComparison]::Ordinal) -lt 0) {
    Registrar-Error (
      "listado-portada.ejs.md: ya no lee la tabla de tonos de styles.css; " +
      "la portada volveria a llevar su propia tabla de matices"
    )
  }
}

$rutaFiltroMatices = Join-Path (Join-Path $raiz "filters") "matices.lua"
if (-not (Test-Path -LiteralPath $rutaFiltroMatices)) {
  Registrar-Error "falta filters/matices.lua: la ficha se quedaria sin color de tema"
}

$bib = Get-Content -LiteralPath (Join-Path $raiz "references.bib") -Encoding UTF8 -Raw
$clavesBib = @{}
foreach ($coincidencia in [regex]::Matches($bib, "(?m)^@\w+\s*\{\s*([^,\s]+)\s*,")) {
  $clave = $coincidencia.Groups[1].Value
  if ($clavesBib.ContainsKey($clave)) {
    Registrar-Error "references.bib: citekey duplicado '$clave'"
  }
  else {
    $clavesBib[$clave] = $true
  }
}

if ($clavesBib.Count -eq 0) {
  Registrar-Error "references.bib: no se detectaron entradas bibliograficas"
}

$camposObligatorios = @(
  "title",
  "aliases",
  "sinonimos",
  "ingles",
  "mesh",
  "description",
  "categories",
  "date-modified",
  "estado",
  "tipo"
)
# El modelo de datos NO se codifica aqui: vive en esquema.yml y llega por
# esquema.lock.yml. Un modelo anterior escrito a mano permitio que faltaran dos
# de los siete campos del documento de origen sin que el validador detectara la
# omision.
$rutaLock = Join-Path $raiz "esquema.lock.yml"
$rutaEsquema = Join-Path $raiz "esquema.yml"

if (-not (Test-Path -LiteralPath $rutaLock)) {
  Registrar-Error "falta esquema.lock.yml: ejecuta 'python herramientas/esquema_lock.py'"
}

$lock = Leer-YamlPlano (Get-Content -LiteralPath $rutaLock -Encoding UTF8 -Raw)
$seccionesOrden = @($lock["secciones-orden"])
$seccionesObligatorias = @($lock["secciones-obligatorias"])
$seccionesRecomendadas = @($lock["secciones-recomendadas"])

# Guarda de obsolescencia: si esquema.yml cambio y nadie regenero el lock,
# el validador estaria comprobando un modelo viejo. Falla en vez de mentir.
# Se normalizan los finales de linea antes de calcular el hash: si no, un
# editor que cambie CRLF por LF marcaria el lock como obsoleto sin que el
# modelo de datos haya cambiado.
$textoEsquema = (Get-Content -LiteralPath $rutaEsquema -Encoding UTF8 -Raw) -replace "`r`n", "`n" -replace "`r", "`n"
$sha = [Security.Cryptography.SHA256]::Create()
try {
  $shaEsquema = [BitConverter]::ToString(
    $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($textoEsquema))
  ).Replace("-", "").ToLower().Substring(0, 16)
}
finally {
  $sha.Dispose()
}
if ($lock["esquema-sha"] -ne $shaEsquema) {
  Registrar-Error (
    "esquema.lock.yml esta obsoleto (lock: $($lock['esquema-sha']), esquema: $shaEsquema). " +
    "Ejecuta 'python herramientas/esquema_lock.py'"
  )
}

if ($seccionesObligatorias.Count -eq 0) {
  Registrar-Error "esquema.lock.yml: no se leyeron secciones obligatorias"
}
$aliasVistos = @{}
$slugVistos = @{}
$fichas = @()

# Busqueda en PubMed. Las consultas de los dos filtros las deja
# herramientas/filtro_pubmed.py (pre-render de Quarto) en
# pubmed-filtro-<clave>.txt: en cada uno es la unica linea no comentada.
# pubmed-rutas.txt lo escribe herramientas/comprobar_pubmed.py: las fichas que
# no usan el especifico, con su ruta (sensible u oculta).
$filtrosPubmed = @{}
foreach ($clave in @("especifico", "sensible")) {
  $rutaFiltro = Join-Path $raiz "pubmed-filtro-$clave.txt"
  if (-not (Test-Path -LiteralPath $rutaFiltro)) {
    Registrar-Error "falta pubmed-filtro-$clave.txt: ejecuta 'python herramientas/filtro_pubmed.py'"
    continue
  }
  $consultaFiltro = @(Get-Content -LiteralPath $rutaFiltro -Encoding UTF8 |
    Where-Object { $_ -ne "" -and -not $_.StartsWith("#") }) | Select-Object -Last 1
  if ([string]::IsNullOrWhiteSpace($consultaFiltro)) {
    Registrar-Error "pubmed-filtro-$clave.txt no contiene ninguna consulta"
  }
  else {
    $filtrosPubmed[$clave] = $consultaFiltro
  }
}
$rutasPubmed = @{}
$rutaRutas = Join-Path $raiz "pubmed-rutas.txt"
if (Test-Path -LiteralPath $rutaRutas) {
  foreach ($linea in Get-Content -LiteralPath $rutaRutas -Encoding UTF8) {
    if ($linea.TrimStart().StartsWith("#")) {
      continue
    }
    $partes = [regex]::Match($linea, '^\s*(?<slug>[a-z0-9-]+)\s+(?<ruta>[a-z]+)')
    if ($partes.Success) {
      $rutaFicha = $partes.Groups["ruta"].Value
      if (@("sensible", "oculta") -notcontains $rutaFicha) {
        Registrar-Error "pubmed-rutas.txt: ruta desconocida '$rutaFicha' para '$($partes.Groups["slug"].Value)'"
      }
      $rutasPubmed[$partes.Groups["slug"].Value] = $rutaFicha
    }
  }
}
$busquedasPorRuta = @{ "especifico" = 0; "sensible" = 0; "oculta" = 0 }
$busquedasConMesh = 0

foreach ($archivo in Get-ChildItem -LiteralPath $carpetaTerminos -Filter "*.qmd" -File | Sort-Object Name) {
  $ficha = Leer-Ficha $archivo
  if ($null -eq $ficha) {
    continue
  }
  $fichas += $ficha
  $meta = $ficha.Meta
  $nombre = $archivo.Name
  $slug = $archivo.BaseName

  foreach ($campo in $camposObligatorios) {
    if (-not $meta.ContainsKey($campo)) {
      Registrar-Error "$nombre`: falta el campo '$campo'"
    }
  }

  foreach ($campoObsoleto in @("slug", "status", "also-known-as")) {
    if ($meta.ContainsKey($campoObsoleto)) {
      Registrar-Error "$nombre`: conserva el campo obsoleto '$campoObsoleto'"
    }
  }

  if ($slug -notmatch "^[a-z0-9]+(?:-[a-z0-9]+)*$") {
    Registrar-Error "$nombre`: el nombre no es un slug canonico"
  }
  if ($slugVistos.ContainsKey($slug)) {
    Registrar-Error "$nombre`: slug/filename duplicado '$slug'"
  }
  else {
    $slugVistos[$slug] = $true
  }

  $salidaCanonica = Join-Path $carpetaSitio "terminos\$slug.html"
  if (-not (Test-Path -LiteralPath $salidaCanonica)) {
    Registrar-Error "$nombre`: no existe la salida canonica terminos/$slug.html"
  }

  $categorias = @($meta["categories"])
  if ($categorias.Count -lt 1 -or $categorias.Count -gt 3) {
    Registrar-Error "$nombre`: debe tener entre 1 y 3 categorias"
  }
  foreach ($categoria in $categorias) {
    if ($categoria -notin $categoriasPermitidas) {
      Registrar-Error "$nombre`: categoria no controlada '$categoria'"
    }
  }

  if ($meta["estado"] -notin $estadosPermitidos) {
    Registrar-Error "$nombre`: estado no permitido '$($meta["estado"])'"
  }
  if ($meta["tipo"] -notin $tiposPermitidos) {
    Registrar-Error "$nombre`: tipo no permitido '$($meta["tipo"])'"
  }

  $fecha = [datetime]::MinValue
  $fechaValida = [datetime]::TryParseExact(
    [string]$meta["date-modified"],
    "yyyy-MM-dd",
    [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::None,
    [ref]$fecha
  )
  if (-not $fechaValida) {
    Registrar-Error "$nombre`: date-modified no sigue YYYY-MM-DD"
  }
  elseif ($fecha.Date -gt (Get-Date).Date) {
    Registrar-Error "$nombre`: date-modified esta en el futuro"
  }

  $aliases = @($meta["aliases"])
  if ($aliases.Count -eq 0) {
    Registrar-Error "$nombre`: aliases debe incluir al menos un redirect"
  }
  foreach ($alias in $aliases) {
    $aliasNormalizado = ([string]$alias).Replace("\", "/").ToLowerInvariant()
    if ($aliasNormalizado -notmatch "^/terminos/[a-z0-9-]+\.html$") {
      Registrar-Error "$nombre`: alias no canonico '$alias'"
    }
    if ($aliasVistos.ContainsKey($aliasNormalizado)) {
      Registrar-Error "$nombre`: alias duplicado '$alias'"
    }
    else {
      $aliasVistos[$aliasNormalizado] = $nombre
    }
    if ($aliasNormalizado -eq "/terminos/$slug.html") {
      Registrar-Error "$nombre`: un alias coincide con su ruta canonica"
    }

    $rutaAlias = Join-Path $carpetaSitio $aliasNormalizado.TrimStart("/").Replace("/", "\")
    if (-not (Test-Path -LiteralPath $rutaAlias)) {
      Registrar-Error "$nombre`: no se genero el redirect '$alias'"
    }
  }

  $sinonimos = @($meta["sinonimos"])
  if ($sinonimos.Count -eq 0) {
    Registrar-Error "$nombre`: sinonimos debe contener al menos un valor"
  }

  # `ingles` senala un termino ya declarado; no es uno nuevo. Si apuntara a algo
  # que no esta en title ni en sinonimos, el buscador y el A-Z no lo conocerian
  # y la ficha prometeria bajo el titulo un termino que no la encuentra.
  $ingles = [string]$meta["ingles"]
  $inglesEsTitulo = $false
  if (-not [string]::IsNullOrWhiteSpace($ingles)) {
    $inglesEsTitulo = [string]::Equals($ingles, [string]$meta["title"], [StringComparison]::OrdinalIgnoreCase)
    $declarado = $inglesEsTitulo -or (@($sinonimos | Where-Object {
      [string]::Equals([string]$_, $ingles, [StringComparison]::OrdinalIgnoreCase)
    }).Count -gt 0)
    if (-not $declarado) {
      Registrar-Error "$nombre`: ingles '$ingles' no coincide con el titulo ni con ningun sinonimo"
    }
  }
  elseif ($meta.ContainsKey("ingles")) {
    Registrar-Error "$nombre`: ingles esta vacio"
  }

  # El descriptor se verifica contra NCBI con herramientas/comprobar_pubmed.py,
  # que necesita red. Aqui solo la forma: un valor, o el literal 'ninguno'.
  $mesh = [string]$meta["mesh"]
  if ($meta.ContainsKey("mesh") -and [string]::IsNullOrWhiteSpace($mesh)) {
    Registrar-Error "$nombre`: mesh esta vacio; escribe el descriptor o 'ninguno'"
  }
  elseif ($mesh -match '[\[\]"]') {
    Registrar-Error "$nombre`: mesh debe ser el nombre del descriptor, sin etiquetas ni comillas"
  }

  if ($ficha.Texto -match "<!--\s*end list\s*-->") {
    Registrar-Error "$nombre`: conserva un artefacto '<!-- end list -->'"
  }

  $ultimaPosicion = -1
  foreach ($seccion in $seccionesOrden) {
    $posicion = $ficha.Cuerpo.IndexOf($seccion, [StringComparison]::Ordinal)
    if ($posicion -lt 0) {
      if ($seccionesObligatorias -contains $seccion) {
        Registrar-Error "$nombre`: falta la seccion '$seccion'"
      }
      elseif ($seccionesRecomendadas -contains $seccion) {
        Registrar-Aviso "$nombre`: sin la seccion recomendada '$seccion'"
      }
      continue
    }
    if ($posicion -le $ultimaPosicion) {
      Registrar-Error "$nombre`: la seccion '$seccion' esta fuera de orden"
    }
    else {
      $ultimaPosicion = $posicion
    }
  }

  foreach ($cita in [regex]::Matches($ficha.Cuerpo, "(?<![\w.])@([A-Za-z0-9_:.+-]+)")) {
    $claveCitada = $cita.Groups[1].Value
    if (-not $clavesBib.ContainsKey($claveCitada)) {
      Registrar-Error "$nombre`: citekey inexistente '$claveCitada'"
    }
  }

  foreach ($enlace in [regex]::Matches($ficha.Cuerpo, "\]\(([^)#]+\.qmd)(?:#[^)]+)?\)")) {
    $destinoRelativo = $enlace.Groups[1].Value
    $destino = [IO.Path]::GetFullPath((Join-Path $archivo.DirectoryName $destinoRelativo))
    if (-not (Test-Path -LiteralPath $destino)) {
      Registrar-Error "$nombre`: enlace interno roto '$destinoRelativo'"
    }
  }

  $htmlCanonico = Join-Path $carpetaSitio "terminos\$slug.html"
  if (Test-Path -LiteralPath $htmlCanonico) {
    $html = Get-Content -LiteralPath $htmlCanonico -Encoding UTF8 -Raw
    # El estado tiene que llegar al HTML. Es campo obligatorio del esquema, pero
    # Quarto no lo emite: lo pone filters/estado.lua. Sin esta comprobacion, si
    # el filtro deja de aplicarse, las fichas dejan de decir que son borradores
    # y nada falla.
    if ($html.IndexOf('<div class="estado-ficha">', [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error "$nombre`: no se renderizo la linea de estado"
    }
    else {
      $marcaEstado = 'distintivo-' + [string]$meta["estado"]
      if ($html.IndexOf($marcaEstado, [StringComparison]::Ordinal) -lt 0) {
        Registrar-Error "$nombre`: el estado '$($meta["estado"])' no aparece en el HTML"
      }
    }

    $bloqueSinonimos = [regex]::Match(
      $html,
      '<div class="sinonimos"[^>]*>(?<contenido>[\s\S]*?)</div>'
    )
    if (-not $bloqueSinonimos.Success) {
      Registrar-Error "$nombre`: la linea de sinonimos no esta renderizada"
    }
    else {
      $textoSinonimos = [regex]::Replace(
        $bloqueSinonimos.Groups["contenido"].Value,
        "<[^>]+>",
        " "
      )
      $textoSinonimos = [Net.WebUtility]::HtmlDecode($textoSinonimos)
      $textoSinonimos = [regex]::Replace($textoSinonimos, "\s+", " ").Trim()
      $prefijoSinonimos = "^Sin" + [char]0x00F3 + "nimos:\s*"
      $separadorSinonimos = "\s*" + [char]0x00B7 + "\s*"
      $textoSinonimos = $textoSinonimos -replace $prefijoSinonimos, ""
      $sinonimosRenderizados = @($textoSinonimos -split $separadorSinonimos)
      if (($sinonimosRenderizados -join "`n") -cne ($sinonimos -join "`n")) {
        Registrar-Error "$nombre`: sinonimos renderizados distintos del frontmatter"
      }
    }

    # Termino ingles bajo el titulo: lo pone filters/sinonimos.lua en la ranura
    # de subtitulo. Si el titulo ya es el termino ingles, no debe repetirse.
    if (-not [string]::IsNullOrWhiteSpace($ingles)) {
      $marcaIngles = 'class="ingles-termino" lang="en">' + [Net.WebUtility]::HtmlEncode($ingles) + '<'
      $subtitulo = [regex]::Match($html, '<p class="subtitle[^"]*">(?<s>[\s\S]*?)</p>')
      if ($inglesEsTitulo -and $subtitulo.Success) {
        Registrar-Error "$nombre`: repite bajo el titulo un termino ingles que ya es el titulo"
      }
      elseif (-not $inglesEsTitulo -and (-not $subtitulo.Success -or
          $subtitulo.Groups["s"].Value.IndexOf($marcaIngles, [StringComparison]::Ordinal) -lt 0)) {
        Registrar-Error "$nombre`: el termino ingles '$ingles' no aparece bajo el titulo"
      }
    }

    # Busqueda en PubMed: filters/pubmed.lua. Se comprueban las dos piezas por
    # separado. La estatica, el filtro, tiene que ir LITERAL, tal como lo dejo
    # herramientas/filtro_pubmed.py: es la garantia de que el enlace llama al
    # filtro de pubmed-filters y no a una copia que se quedo atras. La
    # dinamica, el termino de la ficha, tiene que abrir la consulta. Y la ruta
    # que usa el enlace tiene que ser la que registra pubmed-rutas.txt.
    $bloquePubmed = [regex]::Match($html, '<div class="busqueda-pubmed"(?<attrs>[^>]*)>')
    if (-not $bloquePubmed.Success) {
      Registrar-Error "$nombre`: no se renderizo la busqueda en PubMed"
    }
    else {
      $atributosPubmed = $bloquePubmed.Groups["attrs"].Value
      $rutaEsperada = if ($rutasPubmed.ContainsKey($slug)) { $rutasPubmed[$slug] } else { "especifico" }
      $rutaHtml = [regex]::Match($atributosPubmed, '\sdata-ruta="(?<r>[^"]*)"').Groups["r"].Value
      if ($rutaHtml -ne $rutaEsperada) {
        Registrar-Error "$nombre`: la busqueda en PubMed usa la ruta '$rutaHtml', pero pubmed-rutas.txt dice '$rutaEsperada'"
      }
      $claveActiva = if ($rutaEsperada -eq "sensible") { "sensible" } else { "especifico" }

      $consultasHtml = @{}
      foreach ($atributo in @("consulta", "consulta-especifico", "consulta-sensible")) {
        $valor = [regex]::Match($atributosPubmed, "\sdata-$atributo=`"(?<q>[^`"]*)`"")
        if (-not $valor.Success) {
          Registrar-Error "$nombre`: la busqueda en PubMed no declara data-$atributo"
        }
        $consultasHtml[$atributo] = [Net.WebUtility]::HtmlDecode($valor.Groups["q"].Value)
      }
      if ($consultasHtml["consulta"] -cne $consultasHtml["consulta-$claveActiva"]) {
        Registrar-Error "$nombre`: el enlace a PubMed no usa la consulta de su ruta ($claveActiva)"
      }
      foreach ($clave in @("especifico", "sensible")) {
        $consultaClave = $consultasHtml["consulta-$clave"]
        if ($filtrosPubmed.ContainsKey($clave) -and
            $consultaClave.IndexOf($filtrosPubmed[$clave], [StringComparison]::Ordinal) -lt 0) {
          Registrar-Error "$nombre`: la busqueda en PubMed no lleva el filtro literal de pubmed-filtro-$clave.txt"
        }
        elseif (-not $consultaClave.StartsWith('("', [StringComparison]::Ordinal) -or
            $consultaClave.IndexOf($ingles.TrimEnd('s'), [StringComparison]::OrdinalIgnoreCase) -lt 0) {
          Registrar-Error "$nombre`: la busqueda en PubMed ($clave) no empieza por el termino ingles '$ingles'"
        }
        if ($mesh -ne "ninguno" -and
            $consultaClave.IndexOf('"' + $mesh + '"[Mesh]', [StringComparison]::Ordinal) -lt 0) {
          Registrar-Error "$nombre`: la busqueda en PubMed ($clave) no incluye el descriptor '$mesh'"
        }
      }
      $oculta = $atributosPubmed -match '\shidden(=|\s|$)'
      if ($oculta -ne ($rutaEsperada -eq "oculta")) {
        Registrar-Error "$nombre`: la busqueda en PubMed esta oculta=$oculta, pero su ruta es '$rutaEsperada'"
      }
      $busquedasPorRuta[$rutaEsperada]++
      if ($mesh -ne "ninguno") {
        $busquedasConMesh++
      }
    }

    # Matiz de tema en la cabecera de la ficha. Lo emite filters/matices.lua,
    # porque el title block de Quarto no da ningun asidero a CSS: sin el filtro
    # las etiquetas volverian al gris de antes de la fase 2 y nada fallaria.
    # Se comprueba posicion a posicion, que es como el filtro las escribe.
    $posicionCategoria = 1
    foreach ($categoria in $categorias) {
      $reglaEsperada = (
        "#title-block-header .quarto-category:nth-child($posicionCategoria)" +
        "{--h:var(--h-" + (Slug-Categoria $categoria) + ",192)}"
      )
      if ($html.IndexOf($reglaEsperada, [StringComparison]::Ordinal) -lt 0) {
        Registrar-Error "$nombre`: la categoria '$categoria' no recibe matiz en la cabecera"
      }
      $posicionCategoria++
    }
  }
}

# Una entrada de pubmed-rutas.txt que no es una ficha es una lista vieja: la
# ficha cambio de nombre y su busqueda volveria a la ruta por defecto sin medirla.
foreach ($slugConRuta in $rutasPubmed.Keys) {
  if (-not $slugVistos.ContainsKey($slugConRuta)) {
    Registrar-Error "pubmed-rutas.txt: '$slugConRuta' no es ninguna ficha"
  }
}

# Las laminas son documentos autonomos, pero comparten la taxonomia de las
# fichas. Se validan aparte porque no deben heredar aliases, sinonimos, estado,
# tipo ni la estructura editorial obligatoria de un termino.
$laminas = @()
$camposObligatoriosLamina = @("title", "description", "categories", "date-modified", "image", "image-alt")

if (-not (Test-Path -LiteralPath $carpetaAtlas)) {
  Registrar-Error "falta la carpeta atlas"
}
else {
  foreach ($archivo in Get-ChildItem -LiteralPath $carpetaAtlas -Filter "*.qmd" -File | Sort-Object Name) {
    $lamina = Leer-Ficha $archivo
    if ($null -eq $lamina) {
      continue
    }

    $laminas += $lamina
    $meta = $lamina.Meta
    $nombre = "atlas/$($archivo.Name)"
    $slug = $archivo.BaseName

    foreach ($campo in $camposObligatoriosLamina) {
      if (-not $meta.ContainsKey($campo)) {
        Registrar-Error "$nombre`: falta el campo '$campo'"
      }
    }

    $categorias = @($meta["categories"])
    if ($categorias.Count -lt 1 -or $categorias.Count -gt 3) {
      Registrar-Error "$nombre`: debe tener entre 1 y 3 categorias"
    }
    foreach ($categoria in $categorias) {
      if ($categoria -notin $categoriasPermitidas) {
        Registrar-Error "$nombre`: categoria no controlada '$categoria'"
      }
    }

    if ($meta.ContainsKey("image")) {
      $rutaImagen = [IO.Path]::GetFullPath((Join-Path $archivo.DirectoryName $meta["image"]))
      if (-not (Test-Path -LiteralPath $rutaImagen)) {
        Registrar-Error "$nombre`: no existe la imagen '$($meta['image'])'"
      }
    }

    foreach ($cita in [regex]::Matches($lamina.Cuerpo, "(?<![\w.])@([A-Za-z0-9_:.+-]+)")) {
      $claveCitada = $cita.Groups[1].Value
      if (-not $clavesBib.ContainsKey($claveCitada)) {
        Registrar-Error "$nombre`: citekey inexistente '$claveCitada'"
      }
    }

    foreach ($enlace in [regex]::Matches($lamina.Cuerpo, "\]\(([^)#]+\.qmd)(?:#[^)]+)?\)")) {
      $destinoRelativo = $enlace.Groups[1].Value
      $destino = [IO.Path]::GetFullPath((Join-Path $archivo.DirectoryName $destinoRelativo))
      if (-not (Test-Path -LiteralPath $destino)) {
        Registrar-Error "$nombre`: enlace interno roto '$destinoRelativo'"
      }
    }

    $htmlCanonico = Join-Path $carpetaSitio "atlas\$slug.html"
    if (-not (Test-Path -LiteralPath $htmlCanonico)) {
      Registrar-Error "$nombre`: no existe la salida canonica atlas/$slug.html"
      continue
    }

    $html = Get-Content -LiteralPath $htmlCanonico -Encoding UTF8 -Raw
    $posicionCategoria = 1
    foreach ($categoria in $categorias) {
      $reglaEsperada = (
        "#title-block-header .quarto-category:nth-child($posicionCategoria)" +
        "{--h:var(--h-" + (Slug-Categoria $categoria) + ",192)}"
      )
      if ($html.IndexOf($reglaEsperada, [StringComparison]::Ordinal) -lt 0) {
        Registrar-Error "$nombre`: la categoria '$categoria' no recibe matiz en la cabecera"
      }
      $posicionCategoria++
    }
  }
}

foreach ($alias in $aliasVistos.Keys) {
  $slugAlias = [IO.Path]::GetFileNameWithoutExtension($alias)
  if ($slugVistos.ContainsKey($slugAlias)) {
    Registrar-Error "$($aliasVistos[$alias]): el alias '$alias' colisiona con una ficha canonica"
  }
}

$searchPath = Join-Path $carpetaSitio "search.json"
if (-not (Test-Path -LiteralPath $searchPath)) {
  Registrar-Error "_site/search.json no existe; ejecuta primero quarto render"
}
else {
  $search = Get-Content -LiteralPath $searchPath -Encoding UTF8 -Raw
  foreach ($ficha in $fichas) {
    foreach ($sinonimo in @($ficha.Meta["sinonimos"])) {
      if ($search.IndexOf([string]$sinonimo, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        Registrar-Error "$($ficha.Archivo.Name): el sinonimo '$sinonimo' no aparece en search.json"
      }
    }
  }
}

# Columnas de busqueda declaradas frente al HTML realmente emitido.
#
# filter-ui hace que Quarto genere searchColumns con la forma 'listing-<campo>',
# pero quien emite esas clases es la plantilla del listado. Un campo que la
# plantilla no pinta deja la columna muerta: el filtro no encuentra nada y nada
# falla. Ocurrio con 'sinonimos' en las tres paginas de listado, con los sinonimos
# correctamente indexados en search.json -lo que la comprobacion anterior ya
# verificaba- y el filtro de la pagina sin encontrarlos. Indexado y filtrable no
# son lo mismo, y hasta ahora solo se comprobaba lo primero.
$columnasComprobadas = 0
foreach ($pagina in @("index.html", "indice-az.html", "temas.html", "atlas.html")) {
  $rutaListado = Join-Path $carpetaSitio $pagina
  if (-not (Test-Path -LiteralPath $rutaListado)) {
    Registrar-Error "$pagina`: no existe la salida del listado"
    continue
  }

  $htmlListado = Get-Content -LiteralPath $rutaListado -Encoding UTF8 -Raw

  # Solo tiene sentido comprobarlo donde hay caja de filtro. Sin filter-ui,
  # Quarto emite igualmente unas searchColumns por defecto que incluyen campos
  # no renderizados (listing-author, listing-image): columnas muertas que no
  # enganan a nadie porque no hay filtro que las use. Visto en el ensayo de
  # temas agrupados del 2026-09-05.
  if ($htmlListado.IndexOf('class="search form-control"', [StringComparison]::Ordinal) -lt 0) {
    continue
  }

  $declaradas = [regex]::Match($htmlListado, 'searchColumns:\s*\[(?<columnas>[^\]]*)\]')
  if (-not $declaradas.Success) {
    Registrar-Aviso "$pagina`: el listado no declara columnas de busqueda"
    continue
  }

  foreach ($columna in ($declaradas.Groups["columnas"].Value -split ",")) {
    $clase = $columna.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($clase)) {
      continue
    }

    $patronClase = 'class="[^"]*\b' + [regex]::Escape($clase) + '\b'
    if ($htmlListado -notmatch $patronClase) {
      Registrar-Error (
        "$pagina`: la columna de busqueda '$clase' no aparece en el HTML; " +
        "el filtro de la pagina no puede encontrarla"
      )
    }
    else {
      $columnasComprobadas++
    }
  }
}

# Guardian dormido: las etiquetas de categoria de un listado nativo.
#
# Hoy no las pinta ninguna pagina —la portada usa plantilla propia, Temas agrupa
# por secciones y el A-Z es un indice—, asi que esto no dice nada y no gasta
# atencion. Si alguna vista vuelve a emitirlas, despierta: esas etiquetas no
# llevan ningun atributo que diga de que categoria son, y la unica forma de
# teñirlas sin tocar el markup es casar el token del manejador que dispara el
# filtro nativo, base64(encodeURIComponent(categoria)). El token se recalcula
# aqui, no se copia, de modo que tambien detecta que Quarto haya cambiado el
# mecanismo. Sin esto, una cuadricula reintroducida saldria gris y nadie lo
# sabria hasta mirarla.
foreach ($pagina in @("index.html", "indice-az.html", "temas.html", "atlas.html")) {
  $rutaPagina = Join-Path $carpetaSitio $pagina
  if (-not (Test-Path -LiteralPath $rutaPagina)) {
    continue
  }

  $htmlPagina = Get-Content -LiteralPath $rutaPagina -Encoding UTF8 -Raw

  foreach ($emitido in ([regex]::Matches($htmlPagina, "quartoListingCategory\('(?<token>[^']+)'\)") |
      ForEach-Object { $_.Groups["token"].Value } | Sort-Object -Unique)) {
    if (-not $tokensTaxonomia.ContainsKey($emitido)) {
      Registrar-Error (
        "$pagina`: el token de categoria '$emitido' no corresponde a ninguna categoria " +
        "de la taxonomia; esa etiqueta no podria recibir su matiz"
      )
      continue
    }

    $selector = '[onclick*="(' + "'" + $emitido + "'" + ')"]'
    if ($estilos.IndexOf($selector, [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error (
        "$pagina`: vuelve a haber etiquetas de categoria de un listado nativo " +
        "('$($tokensTaxonomia[$emitido])') y styles.css no tiene regla de matiz para su token; " +
        "saldrian grises"
      )
    }
  }
}

# El indice del Atlas debe contener una entrada por cada lamina. La presencia de
# los .qmd no basta: un patron de contents roto publicaria un indice vacio sin
# que Quarto lo tratase como error.
$rutaAtlas = Join-Path $carpetaSitio "atlas.html"
if (-not (Test-Path -LiteralPath $rutaAtlas)) {
  Registrar-Error "atlas.html: no existe la salida del indice"
}
else {
  $htmlAtlas = Get-Content -LiteralPath $rutaAtlas -Encoding UTF8 -Raw
  $laminasEnIndice = ([regex]::Matches($htmlAtlas, 'class="quarto-post')).Count
  if ($laminasEnIndice -ne $laminas.Count) {
    Registrar-Error (
      "atlas.html: el indice muestra $laminasEnIndice laminas y existen $($laminas.Count) fuentes"
    )
  }

  foreach ($lamina in $laminas) {
    $rutaEsperada = "atlas/$($lamina.Archivo.BaseName).html"
    if ($htmlAtlas.IndexOf($rutaEsperada, [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error "atlas.html: falta el enlace a '$rutaEsperada'"
    }
  }

  # Cada miniatura es un enlace cuyo unico contenido es la imagen: sin alt, el
  # lector de pantalla lo anuncia vacio o por el nombre del fichero.
  foreach ($miniatura in [regex]::Matches($htmlAtlas, '<img[^>]*class="thumbnail-image"[^>]*>')) {
    if ($miniatura.Value -notmatch '\salt="[^"]+"') {
      Registrar-Error "atlas.html: miniatura sin texto alternativo: $($miniatura.Value)"
    }
  }
}

# El vinculo inverso: cada ficha que una lamina enlaza debe decir, al pie, que
# aparece en esa lamina.
#
# Lo escribe filters/atlas.lua y hasta ahora nada lo comprobaba: si el filtro
# dejara de ejecutarse, o si una lamina nueva se publicara sin renderizar las
# fichas que enlaza, el Atlas seguiria apuntando a sus fichas y ellas no sabrian
# nada, sin que fallara nada. Se buscan los enlaces con el mismo patron exacto
# que usa el filtro, (../terminos/<slug>.qmd), porque solo esos producen el
# vinculo. Un enlace con ancla o con titulo pasa la comprobacion de enlaces
# rotos pero el filtro no lo reconoce: se avisa, para que la omision sea visible.
$vinculosInversos = 0
foreach ($lamina in $laminas) {
  $slugLamina = $lamina.Archivo.BaseName
  $destinoLamina = 'href="../atlas/' + $slugLamina + '.html"'

  foreach ($enlace in [regex]::Matches($lamina.Cuerpo, "\]\(\.\./terminos/([A-Za-z0-9-]+)\.qmd[#\s][^)]*\)")) {
    Registrar-Aviso (
      "atlas/$($lamina.Archivo.Name): el enlace a '$($enlace.Groups[1].Value)' lleva ancla o titulo; " +
      "filters/atlas.lua no lo reconoce y esa ficha no enlazara de vuelta a la lamina"
    )
  }

  $slugsEnlazados = @(
    [regex]::Matches($lamina.Cuerpo, "\]\(\.\./terminos/([A-Za-z0-9-]+)\.qmd\)") |
      ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
  )

  foreach ($slugFicha in $slugsEnlazados) {
    $htmlFicha = Join-Path $carpetaSitio "terminos\$slugFicha.html"
    if (-not (Test-Path -LiteralPath $htmlFicha)) {
      continue
    }

    $contenidoFicha = Get-Content -LiteralPath $htmlFicha -Encoding UTF8 -Raw
    $bloque = [regex]::Match($contenidoFicha, '<div class="atlas-relacionado">(?<dentro>.*?)</div>', "Singleline")
    if (-not $bloque.Success -or
        $bloque.Groups["dentro"].Value.IndexOf($destinoLamina, [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error (
        "terminos/$slugFicha.html: la lamina '$slugLamina' la enlaza, pero la ficha " +
        "no enlaza de vuelta a la lamina (bloque atlas-relacionado)"
      )
    }
    else {
      $vinculosInversos++
    }
  }
}

# El indice A-Z: una entrada por ficha y una remision por cada sinonimo.
#
# Que el sinonimo este en search.json -lo comprueba el bloque de arriba- solo
# dice que el buscador lo encuentra. Aqui se comprueba lo otro: que ademas se VE,
# en su letra, remitiendo a su ficha. Las remisiones no son fichas y no las
# produce ningun listado: las arma templates/indice-az.ejs.md, asi que si esa
# plantilla se rompe el indice seguiria valiendo como lista de terminos y nadie
# lo notaria.
$rutaIndice = Join-Path $carpetaSitio "indice-az.html"
if (-not (Test-Path -LiteralPath $rutaIndice)) {
  Registrar-Error "indice-az.html: no existe la salida del indice"
}
else {
  $htmlIndice = Get-Content -LiteralPath $rutaIndice -Encoding UTF8 -Raw
  $remisionesEsperadas = 0

  foreach ($ficha in $fichas) {
    foreach ($sinonimo in @($ficha.Meta["sinonimos"])) {
      $remisionesEsperadas++
      $marca = 'az-remision">' + [string]$sinonimo + '<'
      if ($htmlIndice.IndexOf($marca, [StringComparison]::Ordinal) -lt 0) {
        Registrar-Error (
          "$($ficha.Archivo.Name): el sinonimo '$sinonimo' no tiene remision en el indice A-Z"
        )
      }
    }
  }

  $entradasIndice = ([regex]::Matches($htmlIndice, 'class="az-entrada')).Count
  $entradasEsperadas = $fichas.Count + $remisionesEsperadas

  if ($entradasIndice -ne $entradasEsperadas) {
    Registrar-Error (
      "indice-az.html: el indice tiene $entradasIndice entradas y se esperaban " +
      "$entradasEsperadas ($($fichas.Count) fichas y $remisionesEsperadas remisiones)"
    )
  }

  if (($htmlIndice.IndexOf('class="az-rail"', [StringComparison]::Ordinal)) -lt 0) {
    Registrar-Error "indice-az.html: falta el rail alfabetico"
  }
}

# La pagina de Temas, seccion a seccion.
#
# Son nueve listados independientes, uno por categoria. Dos cosas pueden
# estropearse en silencio: que una categoria se quede sin su frase -y la seccion
# salga muda- y que el 'include: categories' de una seccion deje de casar y esa
# seccion aparezca vacia o incompleta sin que el render se queje. Lo segundo se
# comprueba contra el recuento real de pertenencias de las fichas.
$htmlTemas = Get-Content -LiteralPath (Join-Path $carpetaSitio "temas.html") -Encoding UTF8 -Raw
$pertenencias = @{}

foreach ($ficha in $fichas) {
  foreach ($categoria in @($ficha.Meta["categories"])) {
    if ($pertenencias.ContainsKey($categoria)) {
      $pertenencias[$categoria]++
    }
    else {
      $pertenencias[$categoria] = 1
    }
  }
}

$fichasEnSecciones = 0
$laminasEnTemas = 0

foreach ($categoria in $categoriasPermitidas) {
  if (-not $frasesTema.ContainsKey($categoria)) {
    Registrar-Error "taxonomia.yml: la categoria '$categoria' no tiene frase en el bloque 'frases'"
  }
  elseif ([string]::IsNullOrWhiteSpace($frasesTema[$categoria])) {
    Registrar-Error "taxonomia.yml: la frase de la categoria '$categoria' esta vacia"
  }
  elseif ($htmlTemas.IndexOf($frasesTema[$categoria], [StringComparison]::Ordinal) -lt 0) {
    Registrar-Error (
      "temas.html: la frase de '$categoria' no llego a la pagina; " +
      "revisa filters/temas.lua y que el epigrafe se llame igual que la categoria"
    )
  }

  # El recuento del epigrafe. Lo cuenta filters/temas.lua leyendo el frontmatter
  # de las fichas, por un camino distinto del que usa el listado para filtrar la
  # seccion; aqui se comprueba que los dos dan lo mismo. Un numero que se queda
  # atras es peor que no tener numero: se sigue leyendo y ya no es verdad.
  $esperadasCategoria = 0
  if ($pertenencias.ContainsKey($categoria)) {
    $esperadasCategoria = $pertenencias[$categoria]
  }

  $epigrafe = [regex]::Match(
    $htmlTemas,
    'data-anchor-id="' + [regex]::Escape((Slug-Categoria $categoria)) + '"[^>]*>(?<contenido>[\s\S]*?)</h2>'
  )

  if (-not $epigrafe.Success) {
    Registrar-Error "temas.html: la categoria '$categoria' no tiene epigrafe de seccion"
  }
  else {
    $recuento = [regex]::Match($epigrafe.Groups["contenido"].Value, 'recuento-tema">(?<n>\d+)<')

    if (-not $recuento.Success) {
      Registrar-Error (
        "temas.html: el epigrafe de '$categoria' no muestra su recuento de fichas"
      )
    }
    elseif ([int]$recuento.Groups["n"].Value -ne $esperadasCategoria) {
      Registrar-Error (
        "temas.html: el epigrafe de '$categoria' dice $($recuento.Groups["n"].Value) fichas " +
        "y las fichas declaran $esperadasCategoria"
      )
    }
  }

  $slugCategoria = Slug-Categoria $categoria
  $inicio = $htmlTemas.IndexOf("id=""listing-t-$slugCategoria""", [StringComparison]::Ordinal)

  if ($inicio -lt 0) {
    Registrar-Error "temas.html: la categoria '$categoria' no tiene su seccion 'listing-t-$slugCategoria'"
    continue
  }

  # La linea «En el Atlas visual» que filters/temas.lua pone entre la frase y el
  # listado. Debe enlazar exactamente las laminas que declaran la categoria, en
  # orden de archivo, y no existir si ninguna la declara.
  $laminasEsperadas = @(
    $laminas |
      Where-Object { @($_.Meta["categories"]) -contains $categoria } |
      ForEach-Object { "atlas/$($_.Archivo.BaseName).html" }
  )
  $laminasEnTema = @()

  if ($epigrafe.Success) {
    $desde = $epigrafe.Index + $epigrafe.Length
    $cabecera = $htmlTemas.Substring($desde, [Math]::Max(0, $inicio - $desde))
    $lineaAtlas = [regex]::Match($cabecera, 'class="atlas-en-tema"[\s\S]*?</div>')

    if ($lineaAtlas.Success) {
      $laminasEnTema = @(
        [regex]::Matches($lineaAtlas.Value, 'href="(?<ruta>atlas/[^"]+\.html)"') |
          ForEach-Object { $_.Groups["ruta"].Value }
      )
    }
  }

  if (($laminasEsperadas -join "|") -ne ($laminasEnTema -join "|")) {
    Registrar-Error (
      "temas.html: la seccion '$categoria' enlaza en el Atlas [$($laminasEnTema -join ', ')] " +
      "y las laminas que la declaran son [$($laminasEsperadas -join ', ')]"
    )
  }
  $laminasEnTemas += $laminasEnTema.Count

  $fin = $htmlTemas.IndexOf("</section>", $inicio, [StringComparison]::Ordinal)
  if ($fin -lt 0) {
    $fin = $htmlTemas.Length
  }

  $seccion = $htmlTemas.Substring($inicio, $fin - $inicio)
  $enSeccion = ([regex]::Matches($seccion, 'class="quarto-post')).Count
  $fichasEnSecciones += $enSeccion
  if ($enSeccion -ne $esperadasCategoria) {
    Registrar-Error (
      "temas.html: la seccion '$categoria' muestra $enSeccion fichas y las fichas declaran $esperadasCategoria"
    )
  }
}

# Colision de identidad entre fichas.
#
# Hasta ahora solo se comprobaba la unicidad de slug y de alias. Los sinonimos
# y los titulos no se cruzaban, asi que dos fichas podian reclamar el mismo
# termino y la validacion pasaba en limpio. En este corpus eso no es
# hipotetico: el documento de origen trae 12 pares del tipo
# "Backpropagation (Retropropagacion)" / "Retropropagacion (Backpropagation)",
# invisibles a un dedupe por cadena exacta.
function Normalizar-Identidad {
  param([string]$Valor)

  $plano = [string]::Join("", (
    [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToLower($Valor).Normalize(
      [Text.NormalizationForm]::FormD
    ).ToCharArray() | Where-Object {
      [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne
        [Globalization.UnicodeCategory]::NonSpacingMark
    }
  ))
  $plano = [regex]::Replace($plano, "\([^)]*\)", " ")
  $plano = [regex]::Replace($plano, "[^a-z0-9\s]", " ")
  return [regex]::Replace($plano, "\s+", " ").Trim()
}

$identidades = @{}
foreach ($ficha in $fichas) {
  $nombre = $ficha.Archivo.Name
  $reclamos = @($ficha.Meta["title"]) + @($ficha.Meta["sinonimos"])
  foreach ($reclamo in ($reclamos | Where-Object { $_ })) {
    $clave = Normalizar-Identidad ([string]$reclamo)
    if ([string]::IsNullOrWhiteSpace($clave)) {
      continue
    }
    if ($identidades.ContainsKey($clave) -and $identidades[$clave] -ne $nombre) {
      Registrar-Error (
        "colision de identidad '$reclamo': reclamada por $($identidades[$clave]) y por $nombre"
      )
    }
    else {
      $identidades[$clave] = $nombre
    }
  }
}

# Recorridos: selecciones editoriales en orden, declaradas en recorridos.yml y
# volcadas en su pagina por filters/recorridos.lua. Nadie las regenera si una
# ficha desaparece, asi que cada ficha debe existir, no repetirse dentro de su
# recorrido y salir enlazada en el HTML; la pagina debe reservar el sitio del
# recorrido y estar enlazada desde la portada.
#
# El YAML se lee por lineas, como taxonomia.yml: basta con dos formas, `- id:`
# abre un recorrido y `- ficha:` le anade un paso, este en `pasos` o dentro de
# una etapa. Cualquier otra forma de escribir `id:` o `ficha:` (entre comillas,
# en linea con llaves) es un error y no se ignora: el filtro la aceptaria y esta
# lectura no la veria, asi que una ficha repetida saldria publicada dos veces
# sin aviso. Un id declarado dos veces tambien es error: el filtro se queda con
# el ultimo y la pagina no mostraria el que se esta leyendo. Y cada paso necesita
# su porque: el filtro detiene el render sin el, y esta comprobacion es la red si
# alguna vez dejara de hacerlo.
$recorridos = New-Object System.Collections.ArrayList
$rutaRecorridos = Join-Path $raiz "recorridos.yml"
if (-not (Test-Path -LiteralPath $rutaRecorridos)) {
  Registrar-Error "recorridos.yml: no existe"
}
else {
  $recorridoActual = $null
  $idsRecorrido = @{}
  $numeroLinea = 0
  $pasoSinPorque = $null
  foreach ($linea in (Get-Content -LiteralPath $rutaRecorridos -Encoding UTF8)) {
    $numeroLinea++
    if ($pasoSinPorque -and $linea -match '^\s*-\s+(id|ficha|pregunta):') {
      Registrar-Error "recorridos.yml:$($pasoSinPorque.Linea)`: el paso de la ficha '$($pasoSinPorque.Ficha)' no tiene porque"
      $pasoSinPorque = $null
    }
    if ($linea -match '^\s*-\s+id:\s*([A-Za-z0-9-]+)\s*$') {
      $idLeido = $Matches[1]
      if ($idsRecorrido.ContainsKey($idLeido)) {
        Registrar-Error "recorridos.yml:$numeroLinea`: el recorrido '$idLeido' esta declarado dos veces"
      }
      $idsRecorrido[$idLeido] = $true
      $recorridoActual = @{ Id = $idLeido; Fichas = New-Object System.Collections.ArrayList; Etapas = 0 }
      [void]$recorridos.Add($recorridoActual)
    }
    elseif ($recorridoActual -and $linea -match '^\s*-\s+ficha:\s*([A-Za-z0-9-]+)\s*$') {
      [void]$recorridoActual.Fichas.Add($Matches[1])
      $pasoSinPorque = @{ Ficha = $Matches[1]; Linea = $numeroLinea }
    }
    elseif ($linea -match '^\s+porque:\s*(.*?)\s*$') {
      if ($Matches[1] -notin @('', '""', "''")) {
        $pasoSinPorque = $null
      }
    }
    elseif ($recorridoActual -and $linea -match '^\s*-\s+pregunta:\s*\S') {
      $recorridoActual['Etapas'] = $recorridoActual['Etapas'] + 1
    }
    elseif ($linea -match '^[^#"]*\b(id|ficha)\s*:') {
      Registrar-Error "recorridos.yml:$numeroLinea`: '$($Matches[1]):' no tiene la forma admitida (- $($Matches[1]): slug, sin comillas)"
    }
  }
  if ($pasoSinPorque) {
    Registrar-Error "recorridos.yml:$($pasoSinPorque.Linea)`: el paso de la ficha '$($pasoSinPorque.Ficha)' no tiene porque"
  }
  if ($recorridos.Count -eq 0) {
    Registrar-Error "recorridos.yml: no declara ningun recorrido"
  }
}

$enlacesRecorrido = @{}
$fichasEnRecorridos = @{}
$htmlPortada = Get-Content -LiteralPath (Join-Path $carpetaSitio "index.html") -Encoding UTF8 -Raw
foreach ($recorrido in $recorridos) {
  $id = $recorrido.Id
  $fuente = "$id.qmd"
  $salida = "$id.html"
  $enlacesRecorrido[$id] = 0
  $rutaRecorrido = Join-Path $raiz $fuente
  if (-not (Test-Path -LiteralPath $rutaRecorrido)) {
    Registrar-Error "recorridos.yml: el recorrido '$id' no tiene pagina ($fuente)"
    continue
  }
  $textoRecorrido = Get-Content -LiteralPath $rutaRecorrido -Encoding UTF8 -Raw
  if ($textoRecorrido.IndexOf("recorrido=`"$id`"", [StringComparison]::Ordinal) -lt 0) {
    Registrar-Error "$fuente`: no reserva el sitio del recorrido (falta el bloque con recorrido=`"$id`")"
  }
  $htmlRecorridoRuta = Join-Path $carpetaSitio $salida
  $htmlRecorrido = if (Test-Path -LiteralPath $htmlRecorridoRuta) {
    Get-Content -LiteralPath $htmlRecorridoRuta -Encoding UTF8 -Raw
  }
  else {
    Registrar-Error "$salida`: no existe la salida del recorrido"
    ""
  }
  $vistosRecorrido = @{}
  foreach ($slugRecorrido in $recorrido.Fichas) {
    if ($vistosRecorrido.ContainsKey($slugRecorrido)) {
      Registrar-Error "recorridos.yml: el recorrido '$id' repite la ficha '$slugRecorrido'"
      continue
    }
    $vistosRecorrido[$slugRecorrido] = $true
    if (-not (Test-Path -LiteralPath (Join-Path $raiz "terminos\$slugRecorrido.qmd"))) {
      Registrar-Error "recorridos.yml: el recorrido '$id' enlaza la ficha inexistente '$slugRecorrido'"
      continue
    }
    if ($htmlRecorrido -and $htmlRecorrido.IndexOf("href=`"./terminos/$slugRecorrido.html`"", [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error "$salida`: falta el enlace renderizado a '$slugRecorrido'"
      continue
    }
    $enlacesRecorrido[$id]++
    $fichasEnRecorridos[$slugRecorrido] = $true
  }
  if ($enlacesRecorrido[$id] -eq 0) {
    Registrar-Error "recorridos.yml: el recorrido '$id' no enlaza ninguna ficha"
  }
  # Cada etapa sale como una seccion con id etapa-n; si falta una, la pagina ha
  # perdido una pregunta aunque conserve sus fichas.
  for ($n = 1; $n -le $recorrido.Etapas; $n++) {
    if ($htmlRecorrido -and $htmlRecorrido.IndexOf("id=`"etapa-$n`"", [StringComparison]::Ordinal) -lt 0) {
      Registrar-Error "$salida`: falta la etapa $n del recorrido '$id'"
    }
  }
  if ($htmlPortada.IndexOf("href=`"./$salida`"", [StringComparison]::Ordinal) -lt 0) {
    Registrar-Error "index.html: la portada no enlaza el recorrido '$id'"
  }
}

# Guia de uso: pasos declarados en guia.yml, llevados a la portada y a cada
# ficha por filters/guia.lua y mostrados por assets/guia.js. Un paso que senala
# un elemento que ya no existe no falla en ningun sitio: el script lo salta en
# silencio y la guia pierde un paso sin que nadie lo note. Por eso cada destino
# debe existir en el HTML de CADA pagina de su guia; y cada una de esas paginas
# debe llevar los datos y el script.
#
# Se lee por lineas, como recorridos.yml: `- id:` abre una guia, `- titulo:`
# abre un paso, y `destino:` y `texto:` son del ultimo paso abierto. El destino
# solo puede ser "#id" o ".clase": es lo que se puede comprobar aqui sin un
# motor de selectores, y basta para senalar cualquier cosa del glosario.
$guias = New-Object System.Collections.ArrayList
$rutaGuia = Join-Path $raiz "guia.yml"
if (-not (Test-Path -LiteralPath $rutaGuia)) {
  Registrar-Error "guia.yml: no existe"
}
else {
  $guiaActual = $null
  $pasoActual = $null
  $numeroLinea = 0
  foreach ($linea in (Get-Content -LiteralPath $rutaGuia -Encoding UTF8)) {
    $numeroLinea++
    if ($linea -match '^\s*-\s+id:\s*([A-Za-z0-9-]+)\s*$') {
      $guiaActual = @{ Id = $Matches[1]; Pagina = $null; Rotulo = $null; Continua = $null; ContinuaTexto = $null; VuelveA = $null; VuelveTexto = $null; Pasos = New-Object System.Collections.ArrayList }
      $pasoActual = $null
      [void]$guias.Add($guiaActual)
    }
    elseif ($guiaActual -and $linea -match '^\s+pagina:\s*(portada|ficha)\s*$') {
      $guiaActual['Pagina'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s+rotulo:\s*"(.+)"\s*$') {
      $guiaActual['Rotulo'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s+continua-en-recorrido:\s*([A-Za-z0-9-]+)\s*$') {
      $guiaActual['Continua'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s+continua-texto:\s*"(.+)"\s*$') {
      $guiaActual['ContinuaTexto'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s+vuelve-a:\s*(index|terminos/[A-Za-z0-9-]+)\s*$') {
      $guiaActual['VuelveA'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s+vuelve-texto:\s*"(.+)"\s*$') {
      $guiaActual['VuelveTexto'] = $Matches[1]
    }
    elseif ($guiaActual -and $linea -match '^\s*-\s+titulo:\s*"(.+)"\s*$') {
      $pasoActual = @{ Titulo = $Matches[1]; Destino = $null; Texto = $false; Linea = $numeroLinea }
      [void]$guiaActual.Pasos.Add($pasoActual)
    }
    elseif ($pasoActual -and $linea -match '^\s+destino:\s*"([#.][A-Za-z0-9_-]+)"\s*$') {
      $pasoActual['Destino'] = $Matches[1]
    }
    elseif ($pasoActual -and $linea -match '^\s+texto:\s*"(.+)"\s*$') {
      $pasoActual['Texto'] = $true
    }
    elseif ($linea -match '^[^#"]*(?<![\w-])(id|pagina|rotulo|continua-en-recorrido|continua-texto|vuelve-a|vuelve-texto|titulo|destino|texto)\s*:') {
      Registrar-Error "guia.yml:$numeroLinea`: '$($Matches[1]):' no tiene la forma admitida (ver la cabecera del fichero)"
    }
  }
  if ($guias.Count -eq 0) {
    Registrar-Error "guia.yml: no declara ninguna guia"
  }
}

$paginasConGuia = @{}
foreach ($guia in $guias) {
  if (-not $guia.Pagina) {
    Registrar-Error "guia.yml: la guia '$($guia.Id)' no dice su pagina (portada o ficha)"
    continue
  }
  if ($paginasConGuia.ContainsKey($guia.Pagina)) {
    Registrar-Error "guia.yml: hay dos guias para la pagina '$($guia.Pagina)'"
  }
  $paginasConGuia[$guia.Pagina] = $guia
  if ($guia.Pasos.Count -eq 0) {
    Registrar-Error "guia.yml: la guia '$($guia.Id)' no tiene pasos"
  }
  foreach ($paso in $guia.Pasos) {
    if (-not $paso.Texto) {
      Registrar-Error "guia.yml:$($paso.Linea)`: el paso '$($paso.Titulo)' no tiene texto"
    }
  }
}

$htmlGuiaPorPagina = @{
  portada = @("index.html")
  ficha = @($fichas | ForEach-Object { "terminos/$($_.Archivo.BaseName).html" })
}
foreach ($guia in $guias) {
  if (-not $guia.Pagina) {
    continue
  }
  # El rotulo dice que parte es; sin el, la guia de la ficha parece otra guia.
  if (-not $guia.Rotulo) {
    Registrar-Error "guia.yml: la guia '$($guia.Id)' no tiene rotulo"
  }
  # La continuacion lleva a una ficha al azar del recorrido: el recorrido tiene
  # que estar declarado (que sus fichas existan ya lo comprueba su apartado) y
  # sus fichas tienen guia, porque la tiene toda ficha.
  if ($guia.Continua) {
    if (-not $guia.ContinuaTexto) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' tiene continua-en-recorrido sin continua-texto"
    }
    if (-not $idsRecorrido -or -not $idsRecorrido.ContainsKey($guia.Continua)) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' continua en el recorrido '$($guia.Continua)', que recorridos.yml no declara"
    }
    if (-not $paginasConGuia.ContainsKey("ficha")) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' continua en fichas, que no tienen guia"
    }
  }
  if ($guia.VuelveA) {
    if (-not $guia.VuelveTexto) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' tiene vuelve-a sin vuelve-texto"
    }
    $paginaVuelve = if ($guia.VuelveA -eq "index") { "portada" } else { "ficha" }
    if (-not (Test-Path -LiteralPath (Join-Path $raiz "$($guia.VuelveA).qmd"))) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' vuelve a '$($guia.VuelveA)', que no existe"
    }
    elseif (-not $paginasConGuia.ContainsKey($paginaVuelve)) {
      Registrar-Error "guia.yml: la guia '$($guia.Id)' vuelve a '$($guia.VuelveA)', que no tiene guia"
    }
  }
  # Un destino que falta se cuenta por paginas, no se lista pagina a pagina: en
  # las fichas serian cientos de lineas iguales.
  $faltas = @{}
  $sinDatos = New-Object System.Collections.ArrayList
  foreach ($salida in $htmlGuiaPorPagina[$guia.Pagina]) {
    $rutaHtml = Join-Path $carpetaSitio $salida
    if (-not (Test-Path -LiteralPath $rutaHtml)) {
      Registrar-Error "$salida`: no existe la salida de una pagina con guia"
      continue
    }
    $html = Get-Content -LiteralPath $rutaHtml -Encoding UTF8 -Raw
    if ($html.IndexOf('id="guia-datos"', [StringComparison]::Ordinal) -lt 0 -or
        $html.IndexOf('guia-de-uso-1/guia.js', [StringComparison]::Ordinal) -lt 0) {
      [void]$sinDatos.Add($salida)
    }
    foreach ($paso in $guia.Pasos) {
      if (-not $paso.Destino) {
        continue
      }
      $nombreDestino = [regex]::Escape($paso.Destino.Substring(1))
      $patron = if ($paso.Destino.StartsWith("#")) {
        "\bid=`"$nombreDestino`""
      }
      else {
        "\bclass=`"(?:[^`"]*\s)?$nombreDestino(?:\s[^`"]*)?`""
      }
      if ($html -notmatch $patron) {
        if (-not $faltas.ContainsKey($paso.Destino)) {
          $faltas[$paso.Destino] = New-Object System.Collections.ArrayList
        }
        [void]$faltas[$paso.Destino].Add($salida)
      }
    }
  }
  if ($sinDatos.Count -gt 0) {
    Registrar-Error "guia '$($guia.Id)': $($sinDatos.Count) paginas sin los datos o el script de la guia (primera: $($sinDatos[0]))"
  }
  foreach ($destino in $faltas.Keys) {
    Registrar-Error "guia '$($guia.Id)': el destino '$destino' falta en $($faltas[$destino].Count) de $($htmlGuiaPorPagina[$guia.Pagina].Count) paginas (primera: $($faltas[$destino][0]))"
  }
}
# Sin este icono, la guia solo se abre escribiendo ?tour=1 a mano. Tiene que ser
# una herramienta de la barra (tools): un elemento de right queda en el movil
# dentro del menu plegado.
if ($htmlPortada -notmatch '<a href="\./index\.html\?tour=1"[^>]*class="quarto-navigation-tool') {
  Registrar-Error "index.html: falta en la barra el icono que abre la guia de uso (tools, index.html?tour=1)"
}

# Indexacion en buscadores, por pagina.
#
# filters/robots.lua marca `noindex, follow` todo lo que no sea una ficha
# revisada o una pagina con `indexar: true`, y herramientas/sitemap_indexable.py
# saca esas paginas del sitemap. Lo que se protege es asimetrico: un borrador
# indexado expone a terceros, fuera de contexto, contenido sanitario que el
# propio glosario declara sin revisar; una revisada sin indexar solo pierde
# visibilidad. Las dos cosas se comprueban, y tambien que no reaparezca el
# `nofollow` global, que impedia al buscador llegar a las revisadas.
$patronNoindex = '<meta\s+name="robots"\s+content="[^"]*\bnoindex\b'
$indexablesEsperadas = @{}
$excluidasEsperadas = @{}
foreach ($ficha in $fichas) {
  $rel = "terminos/$($ficha.Archivo.BaseName).html"
  if ([string]$ficha.Meta["estado"] -eq "revisada") { $indexablesEsperadas[$rel] = $true }
  else { $excluidasEsperadas[$rel] = $true }
}
$paginasSueltas = @(Get-ChildItem -LiteralPath $raiz -Filter "*.qmd" -File | Where-Object { -not $_.Name.StartsWith("_") }) +
  @(Get-ChildItem -LiteralPath $carpetaAtlas -Filter "*.qmd" -File)
foreach ($archivo in $paginasSueltas) {
  $prefijo = if ($archivo.DirectoryName -eq $carpetaAtlas) { "atlas/" } else { "" }
  $rel = "$prefijo$($archivo.BaseName).html"
  $texto = Get-Content -LiteralPath $archivo.FullName -Encoding UTF8 -Raw
  $frontmatter = [regex]::Match($texto, "\A---\s*\r?\n([\s\S]*?)\r?\n---").Groups[1].Value
  if ($frontmatter -match '(?m)^indexar:\s*true\s*$') { $indexablesEsperadas[$rel] = $true }
  else { $excluidasEsperadas[$rel] = $true }
}

$rutaSitemap = Join-Path $carpetaSitio "sitemap.xml"
$enSitemap = @{}
if (-not (Test-Path -LiteralPath $rutaSitemap)) {
  Registrar-Error "_site/sitemap.xml no existe; ejecuta primero quarto render"
}
else {
  $baseSitio = [regex]::Match(
    (Get-Content -LiteralPath (Join-Path $raiz "_quarto.yml") -Encoding UTF8 -Raw),
    '(?m)^\s*site-url:\s*"?([^"\s]+)"?\s*$'
  ).Groups[1].Value.TrimEnd("/") + "/"
  foreach ($loc in [regex]::Matches((Get-Content -LiteralPath $rutaSitemap -Encoding UTF8 -Raw), '<loc>\s*([^<]+?)\s*</loc>')) {
    $url = $loc.Groups[1].Value
    if (-not $url.StartsWith($baseSitio)) { continue }
    $rel = $url.Substring($baseSitio.Length)
    if ($rel -eq "" -or $rel.EndsWith("/")) { $rel += "index.html" }
    $enSitemap[$rel] = $true
  }
}

foreach ($rel in @($indexablesEsperadas.Keys) + @($excluidasEsperadas.Keys)) {
  $rutaHtml = Join-Path $carpetaSitio $rel
  if (-not (Test-Path -LiteralPath $rutaHtml)) { continue }
  $cabeza = (Get-Content -LiteralPath $rutaHtml -Encoding UTF8 -Raw) -split "</head>", 2 | Select-Object -First 1
  $conNoindex = $cabeza -match $patronNoindex
  if ($cabeza -match '<meta\s+name="robots"\s+content="[^"]*\bnofollow\b') {
    Registrar-Error "$rel`: lleva nofollow; los buscadores no llegarian a las fichas que enlaza"
  }
  if ($indexablesEsperadas.ContainsKey($rel)) {
    if ($conNoindex) { Registrar-Error "$rel`: deberia indexarse y lleva noindex" }
    if (-not $enSitemap.ContainsKey($rel)) { Registrar-Error "$rel`: deberia indexarse y falta en sitemap.xml" }
  }
  else {
    if (-not $conNoindex) { Registrar-Error "$rel`: no es una ficha revisada ni declara indexar: true, y no lleva noindex" }
    if ($enSitemap.ContainsKey($rel)) { Registrar-Error "$rel`: lleva noindex y sigue en sitemap.xml" }
  }
}

if ($errores.Count -gt 0) {
  Write-Host "VALIDACION FALLIDA ($($errores.Count) errores)" -ForegroundColor Red
  foreach ($errorValidacion in $errores) {
    Write-Host "  - $errorValidacion" -ForegroundColor Red
  }
  exit 1
}

Write-Host "VALIDACION CORRECTA" -ForegroundColor Green
Write-Host "  Fichas: $($fichas.Count)"
Write-Host "  Laminas del Atlas: $($laminas.Count), con categorias controladas y entrada en el indice"
Write-Host "  Vinculos inversos lamina-ficha: $vinculosInversos"
Write-Host "  Citekeys: $($clavesBib.Count)"
Write-Host "  Slugs derivados y unicos: $($slugVistos.Count)"
Write-Host "  Aliases unicos y generados: $($aliasVistos.Count)"
Write-Host "  Identidades sin colision (titulo + sinonimos): $($identidades.Count)"
Write-Host "  Sinonimos renderizados e indexados: OK"
Write-Host "  Columnas de filtro presentes en el HTML: $columnasComprobadas"
Write-Host "  Matiz de tema en portada, listados y ficha: $($categoriasPermitidas.Count) categorias"
Write-Host "  Temas: $($categoriasPermitidas.Count) secciones con frase, recuento y $fichasEnSecciones pertenencias; $laminasEnTemas enlaces al Atlas"
Write-Host "  Indice A-Z: $entradasIndice entradas, con remision para cada sinonimo"
Write-Host "  Termino ingles: declarado en $($fichas.Count) fichas, bajo el titulo cuando no es el propio titulo"
Write-Host "  Busqueda en PubMed: $($busquedasPorRuta['especifico']) con el filtro especifico, $($busquedasPorRuta['sensible']) con el sensible y $($busquedasPorRuta['oculta']) ocultas; $busquedasConMesh con descriptor MeSH; filtros literales de pubmed-filtro-*.txt"
foreach ($recorrido in $recorridos) {
  $enEtapas = if ($recorrido.Etapas -gt 0) { ", en $($recorrido.Etapas) etapas" } else { "" }
  Write-Host "  Recorrido $($recorrido.Id): $($enlacesRecorrido[$recorrido.Id]) fichas enlazadas, unicas y renderizadas$enEtapas"
}
Write-Host "  Fichas en algun recorrido: $($fichasEnRecorridos.Count) de $($fichas.Count)"
foreach ($guia in $guias) {
  $conDestino = @($guia.Pasos | Where-Object { $_.Destino }).Count
  Write-Host "  Guia de uso $($guia.Id): $($guia.Pasos.Count) pasos, $conDestino destinos presentes en $($htmlGuiaPorPagina[$guia.Pagina].Count) paginas"
}
Write-Host "  Estado renderizado: OK"
Write-Host "  Indexacion: $($indexablesEsperadas.Count) paginas para buscadores y en el sitemap, $($excluidasEsperadas.Count) con noindex y fuera de el"
Write-Host "  Fechas, taxonomia, enlaces y citas: OK"
Write-Host "  Modelo de datos: esquema.lock.yml sha $($lock['esquema-sha']) ($($seccionesObligatorias.Count) secciones obligatorias)"

if ($avisos.Count -gt 0) {
  Write-Host ""
  Write-Host "AVISOS ($($avisos.Count))" -ForegroundColor Yellow
  foreach ($aviso in $avisos) {
    Write-Host "  - $aviso" -ForegroundColor Yellow
  }
}
