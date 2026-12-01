#!/usr/bin/env Rscript
# =============================================================================
#  actualizar_posiciones.R
#
#  Para cada ISIN del catálogo, lee en la ficha de justETF qué hay dentro del
#  fondo: número de empresas, sus 10 mayores posiciones (con el ISIN de cada
#  empresa), y el reparto por países y por sectores. Genera docs/posiciones.js,
#  que la página usa para mostrar en qué empresas, países y sectores coinciden
#  los fondos.
#
#  Uso:  Rscript R/actualizar_posiciones.R
#  Paquetes: jsonlite, curl
# =============================================================================

suppressPackageStartupMessages({
  library(jsonlite)
  library(curl)
})
`%||%` <- function(a, b) if (is.null(a) || length(a) == 0) b else a
msg <- function(...) cat(format(Sys.time(), "%H:%M:%S"), "|", ..., "\n")

ruta_raiz <- function() {
  args <- commandArgs(trailingOnly = FALSE)
  f <- sub("^--file=", "", args[grepl("^--file=", args)])
  if (length(f) == 1) normalizePath(file.path(dirname(f), "..")) else getwd()
}
RAIZ       <- ruta_raiz()
F_CATALOGO <- file.path(RAIZ, "isins.csv")
D_CACHE    <- file.path(RAIZ, "datos", "posiciones")
F_SALIDA   <- file.path(RAIZ, "docs", "posiciones.js")
PAUSA      <- 1.5

UA <- paste("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36",
            "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

# ---------------------------------------------------------------------------
# Peticiones (una sesión por fondo: la página y, después, sus "ver más")
# ---------------------------------------------------------------------------
pedir <- function(url, h) {
  r <- tryCatch(curl_fetch_memory(url, handle = h), error = function(e) e)
  if (inherits(r, "error")) return(list(ok = FALSE, estado = conditionMessage(r)))
  list(ok = r$status_code == 200, estado = r$status_code,
       texto = rawToChar(r$content))
}

nueva_sesion <- function() {
  h <- new_handle(useragent = UA, timeout = 60, connecttimeout = 15,
                  followlocation = TRUE, cookiefile = "")
  handle_setheaders(h, "Accept" = "text/html,application/xhtml+xml,*/*",
                    "Accept-Language" = "en-GB,en;q=0.9")
  h
}

# Pide el contenido completo de "Show more" (países o sectores). justETF usa
# peticiones AJAX de Wicket; si no responde, se usa el resumen de la página.
pedir_mas <- function(html, isin, que, h) {
  patron <- paste0('"u":"([^"]*holdingsSection-', que, '-loadMore[^"]*)"')
  m <- regmatches(html, regexec(patron, html))[[1]]
  if (length(m) < 2) return(NULL)
  url <- paste0("https://www.justetf.com", gsub("\\\\/", "/", m[2]))
  handle_setheaders(h, "Accept" = "application/xml, text/xml, */*; q=0.01",
                    "Wicket-Ajax" = "true",
                    "Wicket-Ajax-BaseURL" = paste0("en/etf-profile.html?isin=", isin),
                    "X-Requested-With" = "XMLHttpRequest",
                    "Referer" = paste0("https://www.justetf.com/en/etf-profile.html?isin=", isin))
  Sys.sleep(0.7)
  r <- pedir(url, h)
  if (!isTRUE(r$ok)) return(NULL)
  r$texto
}

# ---------------------------------------------------------------------------
# Lectura del HTML
# ---------------------------------------------------------------------------
desescapar <- function(x) {
  x <- gsub("&amp;", "&", x, fixed = TRUE); x <- gsub("&#39;", "'", x, fixed = TRUE)
  x <- gsub("&quot;", "\"", x, fixed = TRUE); x <- gsub("&lt;", "<", x, fixed = TRUE)
  gsub("&gt;", ">", x, fixed = TRUE)
}
porcentaje <- function(x) as.numeric(sub("%", "", gsub(",", "", trimws(x)))) / 100

todas <- function(texto, patron) {
  m <- regmatches(texto, gregexpr(patron, texto, perl = TRUE))[[1]]
  if (length(m) == 0) return(matrix(character(), 0, 0))
  do.call(rbind, lapply(m, function(s) regmatches(s, regexec(patron, s, perl = TRUE))[[1]]))
}

# Filas de una tabla de reparto (países o sectores): nombre + porcentaje
leer_reparto <- function(texto, que) {
  p <- paste0('tl_etf-holdings_', que, '_value_name">([^<]*)</td>[\\s\\S]*?',
              'tl_etf-holdings_', que, '_value_percentage">([^<]*)<')
  m <- todas(texto, p)
  if (nrow(m) == 0) return(NULL)
  df <- data.frame(n = desescapar(trimws(m[, 2])), p = porcentaje(m[, 3]),
                   stringsAsFactors = FALSE)
  df <- df[!is.na(df$p) & df$n != "", ]
  df[!duplicated(df$n), ]
}

leer_ficha <- function(html) {
  emp <- todas(html, paste0('tl_etf-holdings_top-holdings_link_name" href="/[a-z]{2}/stock-profiles/([A-Z0-9]+)"',
                            ' title="([^"]*)"[\\s\\S]*?tl_etf-holdings_top-holdings_value_percentage">([^<]*)<'))
  empresas <- if (nrow(emp) > 0) data.frame(
    isin = emp[, 2], nombre = desescapar(emp[, 3]), peso = porcentaje(emp[, 4]),
    stringsAsFactors = FALSE) else NULL
  total <- regmatches(html, regexec("out of ([0-9,.]+)", html))[[1]]
  peso10 <- regmatches(html, regexec(
    'Weight of top 10 holdings[\\s\\S]*?([0-9.]+)%', html, perl = TRUE))[[1]]
  fecha <- regmatches(html, regexec("As of ([0-9]{2}/[0-9]{2}/[0-9]{4})", html))[[1]]
  list(
    n_empresas = if (length(total) == 2) as.integer(gsub("[,.]", "", total[2])) else NA,
    peso_top10 = if (length(peso10) == 2) as.numeric(peso10[2]) / 100 else NA,
    fecha      = if (length(fecha) == 2) format(as.Date(fecha[2], "%d/%m/%Y")) else NA,
    empresas   = empresas,
    paises     = leer_reparto(html, "countries"),
    sectores   = leer_reparto(html, "sectors")
  )
}

# ---------------------------------------------------------------------------
# Un fondo completo
# ---------------------------------------------------------------------------
descargar_fondo <- function(isin) {
  h <- nueva_sesion()
  r <- pedir(paste0("https://www.justetf.com/en/etf-profile.html?isin=", isin), h)
  if (!isTRUE(r$ok)) return(list(error = paste("respuesta", r$estado)))
  if (!grepl("etf-holdings_", r$texto, fixed = TRUE)) return(list(error = "sin composición en la ficha"))
  f <- leer_ficha(r$texto)
  f$paises_completo <- FALSE; f$sectores_completo <- FALSE
  for (que in c("countries", "sectors")) {
    extra <- tryCatch(pedir_mas(r$texto, isin, que, h), error = function(e) NULL)
    if (is.null(extra)) next
    df <- leer_reparto(extra, que)
    if (!is.null(df) && nrow(df) > nrow(f[[if (que == "countries") "paises" else "sectores"]] %||% data.frame())) {
      if (que == "countries") { f$paises <- df; f$paises_completo <- TRUE }
      else { f$sectores <- df; f$sectores_completo <- TRUE }
    }
  }
  f
}

# ---------------------------------------------------------------------------
# Programa principal
# ---------------------------------------------------------------------------
main <- function() {
  dir.create(D_CACHE, recursive = TRUE, showWarnings = FALSE)
  catalogo <- read.csv(text = readLines(F_CATALOGO, encoding = "UTF-8", warn = FALSE),
                       stringsAsFactors = FALSE, colClasses = "character", strip.white = TRUE)
  isins <- unique(catalogo$isin[!is.na(catalogo$isin) & catalogo$isin != ""])
  msg("Leyendo la composición de", length(isins), "fondos en justETF")

  fondos <- list(); fallos_seguidos <- 0
  for (isin in isins) {
    cache <- file.path(D_CACHE, paste0(isin, ".json"))
    f <- if (fallos_seguidos >= 4) list(error = "se dejó de intentar") else descargar_fondo(isin)
    if (is.null(f$error)) {
      fallos_seguidos <- 0
      writeLines(toJSON(f, auto_unbox = TRUE, na = "null", null = "null", digits = NA), cache, useBytes = TRUE)
      msg("  ok", isin, "|", f$n_empresas %||% "?", "empresas |",
          nrow(f$paises %||% data.frame()), "países", if (isTRUE(f$paises_completo)) "(completo)" else "(resumen)", "|",
          nrow(f$sectores %||% data.frame()), "sectores", if (isTRUE(f$sectores_completo)) "(completo)" else "(resumen)")
    } else {
      if (!grepl("sin composición", f$error)) fallos_seguidos <- fallos_seguidos + 1
      if (file.exists(cache)) {
        f <- fromJSON(paste(readLines(cache, encoding = "UTF-8", warn = FALSE), collapse = "\n"),
                      simplifyVector = TRUE)
        msg("  ~", isin, "-", f$error %||% "falló la descarga", "; se usan los datos guardados")
      } else {
        msg("  x", isin, "-", f$error)
        Sys.sleep(PAUSA); next
      }
    }
    fondos[[isin]] <- f
    Sys.sleep(PAUSA)
  }
  if (length(fondos) == 0) stop("No se ha podido leer la composición de ningún fondo.")

  salida <- list(generado = format(Sys.time(), "%Y-%m-%d %H:%M UTC", tz = "UTC"), fondos = fondos)
  json <- toJSON(salida, auto_unbox = TRUE, na = "null", null = "null", digits = NA, dataframe = "rows")
  writeLines(c("// Archivo generado automáticamente por R/actualizar_posiciones.R - no editar a mano",
               paste0("window.POSICIONES = ", json, ";")), F_SALIDA, useBytes = TRUE)
  msg("Escrito", F_SALIDA, "-", length(fondos), "fondos,", round(file.size(F_SALIDA) / 1024), "KB")
}

if (!interactive() && !identical(Sys.getenv("SOLO_FUNCIONES"), "1")) main()
