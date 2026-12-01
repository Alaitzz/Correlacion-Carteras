#!/usr/bin/env Rscript
# =============================================================================
#  actualizar_datos.R
#
#  Lee el catálogo de fondos (isins.csv), descarga el histórico de precios de
#  cada ISIN desde justETF (o, si no está, desde Yahoo Finance), lo convierte a una moneda
#  común (EUR por defecto), lo pasa a frecuencia semanal y genera
#  docs/datos.js, que es el archivo que lee la página web.
#
#  Uso:
#     Rscript R/actualizar_datos.R          # datos reales de Yahoo Finance
#     DEMO=1 Rscript R/actualizar_datos.R   # datos simulados (para probar)
#
#  Variables de entorno opcionales:
#     MONEDA_BASE   moneda a la que se convierte todo (por defecto EUR)
#     FECHA_INICIO  primera fecha a descargar (por defecto 2005-01-01)
#
#  Paquetes necesarios: jsonlite, curl
# =============================================================================

suppressPackageStartupMessages({
  library(jsonlite)
  library(curl)
})

`%||%` <- function(a, b) if (is.null(a) || length(a) == 0) b else a

# ---------------------------------------------------------------------------
# Configuración
# ---------------------------------------------------------------------------
CONFIG <- list(
  moneda_base  = toupper(Sys.getenv("MONEDA_BASE", "EUR")),
  desde        = as.Date(Sys.getenv("FECHA_INICIO", "2005-01-01")),
  demo         = identical(Sys.getenv("DEMO"), "1"),
  # Al traducir un ISIN, Yahoo devuelve varias cotizaciones del mismo fondo
  # (una por bolsa). Se elige la primera de esta lista que exista.
  bolsas_preferidas = c("GER", "AMS", "PAR", "MIL", "FRA", "EBS", "LSE",
                        "STU", "MUN", "DUS", "BER", "HAM", "MCE", "VIE"),
  pausa_seg    = 0.6   # pausa entre peticiones para no saturar a Yahoo
)

ruta_raiz <- function() {
  args <- commandArgs(trailingOnly = FALSE)
  f <- sub("^--file=", "", args[grepl("^--file=", args)])
  if (length(f) == 1) normalizePath(file.path(dirname(f), "..")) else getwd()
}

RAIZ       <- ruta_raiz()
F_CATALOGO <- file.path(RAIZ, "isins.csv")
D_CACHE    <- file.path(RAIZ, "datos", "precios")
F_TICKERS  <- file.path(RAIZ, "datos", "tickers_resueltos.csv")
F_SALIDA   <- file.path(RAIZ, "docs", "datos.js")

msg <- function(...) cat(format(Sys.time(), "%H:%M:%S"), "|", ..., "\n")

# ---------------------------------------------------------------------------
# Peticiones HTTP a Yahoo Finance
# ---------------------------------------------------------------------------
UA <- paste("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36",
            "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

# Yahoo exige una sesión: una cookie (se obtiene visitando fc.yahoo.com) y un
# "crumb" (código ligado a esa cookie) que se añade a cada petición. Sin ellos
# responde 401/403/429, sobre todo a servidores como los de GitHub Actions.
SESION <- new.env()
SESION$avisos <- 0
SESION$fallos_seguidos <- 0

nuevo_handle <- function() {
  h <- new_handle(useragent = UA, timeout = 20, connecttimeout = 10, followlocation = TRUE,
                  cookiefile = "")  # activa el almacén de cookies en memoria
  handle_setheaders(h, "Accept" = "application/json,text/html,*/*",
                    "Accept-Language" = "en-US,en;q=0.9")
  h
}

abrir_sesion <- function() {
  h <- nuevo_handle()
  for (u in c("https://fc.yahoo.com", "https://finance.yahoo.com/")) {
    tryCatch(curl_fetch_memory(u, handle = h), error = function(e) NULL)
  }
  crumb <- NA_character_
  for (host in c("query1", "query2")) {
    r <- tryCatch(curl_fetch_memory(
      paste0("https://", host, ".finance.yahoo.com/v1/test/getcrumb"), handle = h),
      error = function(e) NULL)
    txt <- if (is.null(r)) "" else rawToChar(r$content)
    if (!is.null(r) && r$status_code == 200 && nchar(txt) > 0 && nchar(txt) < 40 &&
        !grepl("[<{ ]", txt)) { crumb <- txt; break }
    msg("   sesión Yahoo:", host, "getcrumb ->",
        if (is.null(r)) "sin respuesta" else r$status_code)
  }
  SESION$h <- h
  SESION$crumb <- crumb
  msg("Sesión Yahoo", if (is.na(crumb)) "SIN crumb (se intenta igualmente)" else "abierta")
}

http_json <- function(url, intentos = 3) {
  # Si Yahoo ha fallado varias veces seguidas, está bloqueando: no insistir
  if (SESION$fallos_seguidos >= 4) return(NULL)
  if (is.null(SESION$h)) abrir_sesion()
  for (i in seq_len(intentos)) {
    u <- url
    if (!is.na(SESION$crumb)) u <- paste0(u, "&crumb=", curl_escape(SESION$crumb))
    # alterna entre los dos servidores de Yahoo en cada intento
    if (i %% 2 == 0) u <- sub("://query1\\.", "://query2.", u) else u <- sub("://query2\\.", "://query1.", u)
    r <- tryCatch(curl_fetch_memory(u, handle = SESION$h), error = function(e) e)
    if (!inherits(r, "error") && r$status_code == 200) {
      SESION$fallos_seguidos <- 0
      return(tryCatch(fromJSON(rawToChar(r$content), simplifyVector = FALSE),
                      error = function(e) NULL))
    }
    estado <- if (inherits(r, "error")) conditionMessage(r) else r$status_code
    if (SESION$avisos < 15) {   # muestra los primeros errores en el registro
      SESION$avisos <- SESION$avisos + 1
      msg("   ! Yahoo respondió", estado, "para", sub("\\?.*", "", url))
    }
    if (identical(estado, 404L)) return(NULL)            # el ticker no existe
    if (i == intentos) break
    if (estado %in% c(401L, 403L)) abrir_sesion()         # sesión caducada
    Sys.sleep(if (identical(estado, 429L)) 5 * i else 2 * i)  # 429 = demasiadas peticiones
  }
  SESION$fallos_seguidos <- SESION$fallos_seguidos + 1
  if (SESION$fallos_seguidos == 4) {
    msg("!! Yahoo Finance está rechazando las peticiones desde este servidor.",
        "Se omiten las descargas restantes y se usan los datos guardados (si los hay).")
  }
  NULL
}

# Convierte una lista JSON con posibles null en vector numérico con NA
num <- function(x) vapply(x, function(v) if (is.null(v)) NA_real_ else as.numeric(v), 0)

# ---------------------------------------------------------------------------
# 1. ISIN -> ticker de Yahoo
# ---------------------------------------------------------------------------
resolver_isin <- function(isin) {
  url <- paste0("https://query2.finance.yahoo.com/v1/finance/search?q=", isin,
                "&quotesCount=20&newsCount=0&listsCount=0")
  js <- http_json(url)
  q  <- js$quotes
  if (is.null(q) || length(q) == 0) return(NA_character_)
  simbolos <- vapply(q, function(x) x$symbol   %||% NA_character_, "")
  bolsas   <- vapply(q, function(x) x$exchange %||% NA_character_, "")
  orden    <- match(bolsas, CONFIG$bolsas_preferidas)
  orden[is.na(orden)] <- 99
  simbolos <- simbolos[order(orden)]
  simbolos <- simbolos[!is.na(simbolos)]
  if (length(simbolos) == 0) NA_character_ else simbolos[1]
}

# ---------------------------------------------------------------------------
# 2. Descarga de precios diarios (ajustados por dividendos y splits)
# ---------------------------------------------------------------------------
descargar_yahoo <- function(ticker, desde = CONFIG$desde) {
  p1  <- as.numeric(as.POSIXct(desde, tz = "UTC"))
  p2  <- as.numeric(Sys.time())
  url <- sprintf(paste0("https://query1.finance.yahoo.com/v8/finance/chart/%s",
                        "?period1=%.0f&period2=%.0f&interval=1d",
                        "&events=div%%2Csplit&includeAdjustedClose=true"),
                 URLencode(ticker, reserved = TRUE), p1, p2)
  js  <- http_json(url)
  res <- js$chart$result[[1]]
  if (is.null(res) || is.null(res$timestamp)) return(NULL)

  ts     <- num(res$timestamp)
  precio <- num(res$indicators$adjclose[[1]]$adjclose %||% list())
  if (length(precio) != length(ts) || all(is.na(precio))) {
    precio <- num(res$indicators$quote[[1]]$close %||% list())
  }
  if (length(precio) != length(ts)) return(NULL)

  desfase <- as.numeric(res$meta$gmtoffset %||% 0)
  fecha   <- as.Date(as.POSIXct(ts + desfase, origin = "1970-01-01", tz = "UTC"))
  df <- data.frame(fecha = fecha, precio = precio)
  df <- df[!is.na(df$precio) & df$precio > 0, ]
  df <- df[order(df$fecha), ]
  df <- df[!duplicated(df$fecha, fromLast = TRUE), ]
  if (nrow(df) < 10) return(NULL)
  df$moneda <- res$meta$currency %||% NA_character_
  df
}

# ---------------------------------------------------------------------------
# 2b. justETF: histórico por ISIN, ya en la moneda base, con dividendos
# ---------------------------------------------------------------------------
# justETF no tiene API oficial; se usa la misma petición que hace su web para
# dibujar el gráfico de cada ETF. Cubre ETFs y ETCs europeos (no índices ni
# fondos no cotizados, que se buscan en Yahoo).
JUSTETF <- new.env()
JUSTETF$fallos_seguidos <- 0
JUSTETF$avisos <- 0

http_justetf <- function(url, intentos = 3) {
  if (JUSTETF$fallos_seguidos >= 4) return(NULL)
  for (i in seq_len(intentos)) {
    h <- new_handle(useragent = UA, timeout = 40, connecttimeout = 10, followlocation = TRUE)
    handle_setheaders(h, "Accept" = "application/json, text/plain, */*",
                      "Accept-Language" = "en-US,en;q=0.9",
                      "Referer" = "https://www.justetf.com/en/")
    r <- tryCatch(curl_fetch_memory(url, handle = h), error = function(e) e)
    if (!inherits(r, "error") && r$status_code == 200) {
      JUSTETF$fallos_seguidos <- 0
      return(tryCatch(fromJSON(rawToChar(r$content), simplifyVector = FALSE),
                      error = function(e) NULL))
    }
    estado <- if (inherits(r, "error")) conditionMessage(r) else r$status_code
    if (estado %in% c(400L, 404L, 500L)) return(NULL)   # justETF no tiene ese ISIN
    if (JUSTETF$avisos < 15) {
      JUSTETF$avisos <- JUSTETF$avisos + 1
      msg("   ! justETF respondió", estado, "para", sub("\\?.*", "", url))
    }
    if (i < intentos) Sys.sleep(if (identical(estado, 429L)) 5 * i else 2 * i)
  }
  JUSTETF$fallos_seguidos <- JUSTETF$fallos_seguidos + 1
  if (JUSTETF$fallos_seguidos == 4) {
    msg("!! justETF está rechazando las peticiones desde este servidor; se deja de intentar.")
  }
  NULL
}

descargar_justetf <- function(isin, moneda = CONFIG$moneda_base) {
  if (!moneda %in% c("EUR", "USD", "CHF", "GBP")) return(NULL)  # monedas que ofrece justETF
  url <- paste0("https://www.justetf.com/api/etfs/", isin, "/performance-chart",
                "?locale=en&currency=", moneda, "&valuesType=MARKET_VALUE",
                "&reduceData=false&includeDividends=false&features=DIVIDENDS")
  js <- http_justetf(url)
  s  <- js$series
  if (is.null(s) || length(s) < 10) return(NULL)
  fecha <- as.Date(vapply(s, function(x) x$date %||% NA_character_, ""))
  valor <- num(lapply(s, function(x) x$value$raw))
  df <- data.frame(fecha = fecha, precio = valor)
  df <- df[!is.na(df$fecha) & !is.na(df$precio) & df$precio > 0, ]
  df <- df[order(df$fecha), ]
  df <- df[!duplicated(df$fecha, fromLast = TRUE), ]
  if (nrow(df) < 10) return(NULL)

  # Los fondos de distribución reparten dividendos: se reinvierten para que la
  # serie refleje la rentabilidad total (igual que el "cierre ajustado" de Yahoo)
  dv <- js$features$DIVIDENDS
  if (length(dv) > 0) {
    fd <- as.Date(vapply(dv, function(x) x$date %||% NA_character_, ""))
    vd <- num(lapply(dv, function(x) x$value$raw))
    factor <- rep(1, nrow(df))
    for (k in order(fd)) {
      if (is.na(fd[k]) || is.na(vd[k]) || vd[k] <= 0) next
      j <- which(df$fecha >= fd[k])[1]
      if (is.na(j)) next
      factor[j:nrow(df)] <- factor[j:nrow(df)] * (1 + vd[k] / df$precio[j])
    }
    df$precio <- df$precio * factor
  }
  df <- df[df$fecha >= CONFIG$desde, ]
  df$moneda <- moneda
  df
}

# Descarga con caché: si la fuente falla, se usan los últimos datos guardados.
archivo_cache <- function(clave) {
  file.path(D_CACHE, paste0(gsub("[^A-Za-z0-9._-]", "_", clave), ".csv"))
}

obtener_precios <- function(clave, descargar = function() descargar_yahoo(clave),
                            fuente = "yahoo") {
  df <- descargar()
  Sys.sleep(CONFIG$pausa_seg)
  if (!is.null(df)) {
    write.csv(df, archivo_cache(clave), row.names = FALSE)
    attr(df, "fuente") <- fuente
    return(df)
  }
  f <- archivo_cache(clave)
  if (file.exists(f)) {
    df <- read.csv(f, stringsAsFactors = FALSE)
    df$fecha <- as.Date(df$fecha)
    attr(df, "fuente") <- paste(fuente, "(caché)")
    return(df)
  }
  NULL
}

# ---------------------------------------------------------------------------
# 3. Frecuencia semanal y conversión de moneda
# ---------------------------------------------------------------------------
# Cada fecha se asigna al viernes de su semana (lunes a domingo).
viernes <- function(d) d + (5L - as.integer(format(d, "%u")))

a_semanal <- function(df) {
  df$semana <- viernes(df$fecha)
  df <- df[order(df$fecha), ]
  df <- df[!duplicated(df$semana, fromLast = TRUE), ]
  data.frame(semana = df$semana, precio = df$precio)
}

normalizar_moneda <- function(m) {
  if (is.na(m) || m == "") return(NA_character_)
  switch(m, GBp = "GBP", GBX = "GBP", ZAc = "ZAR", ILA = "ILS", toupper(m))
}

cache_fx <- new.env()
fx_semanal <- function(moneda) {
  # Devuelve unidades de 'moneda' por 1 unidad de la moneda base
  if (!is.null(cache_fx[[moneda]])) return(cache_fx[[moneda]])
  tk <- paste0(CONFIG$moneda_base, moneda, "=X")
  df <- obtener_precios(tk)
  out <- if (is.null(df)) NULL else a_semanal(df)
  assign(moneda, out, envir = cache_fx)
  out
}

convertir_a_base <- function(sem, moneda) {
  moneda <- normalizar_moneda(moneda)
  if (is.na(moneda) || moneda == CONFIG$moneda_base) return(sem)
  fx <- fx_semanal(moneda)
  if (is.null(fx)) {
    msg("   ! sin tipo de cambio", moneda, "- se deja en moneda local")
    return(sem)
  }
  m <- merge(sem, fx, by = "semana", suffixes = c("", ".fx"))
  data.frame(semana = m$semana, precio = m$precio / m$precio.fx)
}

# Rellena huecos aislados (semanas sin cotización) con el último precio
rellenar <- function(x) {
  idx <- which(!is.na(x))
  if (length(idx) == 0) return(x)
  for (i in seq(min(idx), max(idx))) if (is.na(x[i])) x[i] <- x[i - 1]
  x
}

# ---------------------------------------------------------------------------
# 4. Datos simulados (modo DEMO), para probar la página sin conexión
# ---------------------------------------------------------------------------
datos_demo <- function(catalogo) {
  set.seed(42)
  semanas <- seq(viernes(as.Date("2008-01-04")), viernes(Sys.Date()), by = 7)
  n <- length(semanas)
  # Factores semanales: mercado global, sesgo EE. UU./tecnología, Europa,
  # emergentes, Japón, tipos de interés, oro, dólar, small caps
  f <- list(
    glob = rnorm(n, 0.0015, 0.022), usa = rnorm(n, 0, 0.009),
    tec  = rnorm(n, 0.0008, 0.014), eur = rnorm(n, 0, 0.011),
    em   = rnorm(n, 0, 0.016), jp  = rnorm(n, 0, 0.014),
    tipos = rnorm(n, 0.0004, 0.007), oro = rnorm(n, 0.0012, 0.02),
    small = rnorm(n, 0, 0.010), reit = rnorm(n, 0, 0.014),
    verde = rnorm(n, 0, 0.03)
  )
  # Correlación negativa moderada entre bolsa y tipos/oro en crisis
  f$tipos <- f$tipos - 0.12 * f$glob
  f$oro   <- f$oro   - 0.10 * f$glob

  cargas <- function(nombre, cat) {
    b <- list()
    if (cat %in% c("Renta variable global"))   b <- list(glob = 1, usa = 0.6, tec = 0.25)
    if (cat == "EE. UU.")                      b <- list(glob = 1, usa = 1.1, tec = 0.35)
    if (grepl("NASDAQ|Nasdaq", nombre))        b <- list(glob = 1.05, usa = 1.1, tec = 1.0)
    if (grepl("Technology", nombre))           b <- list(glob = 1.05, usa = 1.1, tec = 1.3)
    if (grepl("Clean Energy", nombre))         b <- list(glob = 0.9, verde = 1)
    if (grepl("High Dividend", nombre))        b <- list(glob = 0.85, usa = 0.3)
    if (cat == "Europa" || grepl("EURO STOXX|IBEX", nombre)) b <- list(glob = 0.95, eur = 1)
    if (grepl("^Jap", cat) || grepl("Nikkei", nombre)) b <- list(glob = 0.8, jp = 1)
    if (cat == "Emergentes")                   b <- list(glob = 0.85, em = 1)
    if (cat == "Small caps")                   b <- list(glob = 1.05, usa = 0.5, small = 1)
    if (cat == "Inmobiliario (REITs)")         b <- list(glob = 0.8, reit = 1, tipos = 0.6)
    if (cat == "Bonos")                        b <- list(tipos = 1)
    if (grepl("Corporate", nombre))            b <- list(tipos = 0.9, glob = 0.1)
    if (grepl("Treasury", nombre))             b <- list(tipos = 1.1)
    if (cat == "Oro")                          b <- list(oro = 1)
    if (cat == "Monetario")                    b <- list()
    if (grepl("S&P 500|NYSE|NASDAQ Composite", nombre) && grepl("ndice", nombre))
      b <- list(glob = 1, usa = 1.1, tec = if (grepl("NASDAQ", nombre)) 0.9 else 0.3)
    b
  }
  assets <- lapply(seq_len(nrow(catalogo)), function(i) {
    r <- catalogo[i, ]
    b <- cargas(r$nombre, r$categoria)
    ret <- rnorm(n, 0, 0.0015)                       # ruido propio del fondo
    if (r$categoria == "Monetario") ret <- rep(0.0005, n) + rnorm(n, 0, 0.0002)
    for (k in names(b)) ret <- ret + b[[k]] * f[[k]]
    precio <- 100 * cumprod(1 + ret)
    inicio <- sample(c(1, 1, 1, 150, 300, 450, 520), 1)  # algunos fondos son más nuevos
    precio[seq_len(inicio - 1)] <- NA
    list(precio = precio, ticker = ifelse(is.na(r$ticker) | r$ticker == "",
                                          "(demo)", r$ticker),
         moneda = "EUR", fuente = "demo")
  })
  list(semanas = semanas, assets = assets)
}

# ---------------------------------------------------------------------------
# 5. Programa principal
# ---------------------------------------------------------------------------
main <- function() {
  dir.create(D_CACHE, recursive = TRUE, showWarnings = FALSE)
  dir.create(dirname(F_SALIDA), recursive = TRUE, showWarnings = FALSE)

  catalogo <- read.csv(text = readLines(F_CATALOGO, encoding = "UTF-8", warn = FALSE),
                       stringsAsFactors = FALSE,
                       colClasses = "character", strip.white = TRUE)
  catalogo[is.na(catalogo)] <- ""
  catalogo <- catalogo[catalogo$isin != "" | catalogo$ticker != "", ]
  msg("Catálogo:", nrow(catalogo), "activos | moneda base:", CONFIG$moneda_base,
      if (CONFIG$demo) "| MODO DEMO (datos simulados)" else "")

  fallos <- list()

  if (CONFIG$demo) {
    d <- datos_demo(catalogo)
    semanas <- d$semanas
    series  <- lapply(d$assets, function(a) a$precio)
    info    <- d$assets
  } else {
    resueltos <- if (file.exists(F_TICKERS))
      read.csv(F_TICKERS, stringsAsFactors = FALSE, colClasses = "character")
    else data.frame(isin = character(), ticker = character())

    ticker_de <- function(isin) {
      previo <- resueltos$ticker[resueltos$isin == isin]
      if (length(previo) == 1 && !is.na(previo) && previo != "") return(previo)
      tk <- resolver_isin(isin)
      Sys.sleep(CONFIG$pausa_seg)
      if (!is.na(tk)) {
        msg("   ", isin, "-> ticker de Yahoo", tk)
        resueltos <<- rbind(resueltos[resueltos$isin != isin, ],
                            data.frame(isin = isin, ticker = tk))
        return(tk)
      }
      ""
    }

    # --- Descargar precios: justETF por ISIN; si no, Yahoo por ticker -------
    semanales <- list(); info <- list()
    for (i in seq_len(nrow(catalogo))) {
      isin <- catalogo$isin[i]; tk <- catalogo$ticker[i]; df <- NULL
      if (isin != "") {
        df <- obtener_precios(paste0("justetf_", isin),
                              function() descargar_justetf(isin), "justetf")
      }
      if (is.null(df)) {
        if (tk == "" && isin != "") tk <- ticker_de(isin)
        if (tk != "") df <- obtener_precios(tk)
      }
      etiqueta <- if (isin != "") isin else tk
      if (is.null(df)) {
        msg("  x", sprintf("%-14s", etiqueta), "- sin datos en justETF ni en Yahoo Finance")
        fallos[[length(fallos) + 1]] <- list(isin = isin, nombre = catalogo$nombre[i],
                                             motivo = "Sin datos en justETF ni en Yahoo Finance")
        next
      }
      moneda <- df$moneda[1]
      sem <- convertir_a_base(a_semanal(df), moneda)
      msg("  ok", sprintf("%-14s", etiqueta), sprintf("%-16s", attr(df, "fuente")), moneda,
          "|", nrow(sem), "semanas desde", format(min(sem$semana)))
      semanales[[as.character(i)]] <- sem
      info[[as.character(i)]] <- list(ticker = tk,
                                      moneda = normalizar_moneda(moneda),
                                      fuente = attr(df, "fuente"))
    }
    write.csv(resueltos, F_TICKERS, row.names = FALSE)
    if (length(semanales) == 0) stop("No se ha podido descargar ningún activo.")

    ini <- min(do.call(c, lapply(semanales, function(s) min(s$semana))))
    fin <- max(do.call(c, lapply(semanales, function(s) max(s$semana))))
    semanas <- seq(ini, fin, by = 7)
    series <- lapply(semanales, function(s) rellenar(s$precio[match(semanas, s$semana)]))
    catalogo <- catalogo[as.integer(names(semanales)), ]
    info <- unname(info); series <- unname(series)
  }

  # --- Construir el archivo de salida -------------------------------------
  activos <- lapply(seq_len(nrow(catalogo)), function(i) {
    p <- series[[i]]
    validos <- which(!is.na(p))
    list(
      id        = if (catalogo$isin[i] != "") catalogo$isin[i] else info[[i]]$ticker,
      isin      = catalogo$isin[i],
      nombre    = catalogo$nombre[i],
      categoria = catalogo$categoria[i],
      ticker    = info[[i]]$ticker,
      moneda    = info[[i]]$moneda,
      fuente    = info[[i]]$fuente,
      inicio    = format(semanas[min(validos)]),
      precios   = signif(p, 7)
    )
  })

  salida <- list(
    generado    = format(Sys.time(), "%Y-%m-%d %H:%M UTC", tz = "UTC"),
    demo        = CONFIG$demo,
    moneda_base = CONFIG$moneda_base,
    frecuencia  = "semanal",
    semanas     = format(semanas),
    activos     = activos,
    fallos      = fallos
  )
  json <- toJSON(salida, auto_unbox = TRUE, na = "null", null = "null", digits = NA)
  writeLines(c("// Archivo generado automáticamente por R/actualizar_datos.R - no editar a mano",
               paste0("window.DATOS_CORRELACION = ", json, ";")),
             F_SALIDA, useBytes = TRUE)
  msg("Escrito", F_SALIDA, "-", length(activos), "activos,", length(semanas), "semanas,",
      round(file.size(F_SALIDA) / 1024), "KB")
  if (length(fallos) > 0) msg("Avisos:", length(fallos), "activos no se pudieron incluir")
  invisible(salida)
}

if (!interactive() && !identical(Sys.getenv("SOLO_FUNCIONES"), "1")) main()
