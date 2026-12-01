#!/usr/bin/env Rscript
# =============================================================================
#  explorar_posiciones.R  (prueba de una sola vez)
#
#  Descarga, sin procesar, las páginas y archivos donde se publica qué empresas
#  hay dentro de cada fondo, y los guarda en la carpeta exploracion/ para
#  estudiar su formato antes de escribir el lector definitivo.
# =============================================================================
suppressPackageStartupMessages(library(curl))
`%||%` <- function(a, b) if (is.null(a) || length(a) == 0) b else a

UA <- paste("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36",
            "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")
dir.create("exploracion", showWarnings = FALSE)

pruebas <- list(
  # Fichas de justETF de fondos de distintas gestoras
  justetf_iShares_IE00B4L5Y983  = "https://www.justetf.com/en/etf-profile.html?isin=IE00B4L5Y983",
  justetf_Vanguard_IE00BK5BQT80 = "https://www.justetf.com/en/etf-profile.html?isin=IE00BK5BQT80",
  justetf_Xtrackers_IE00BJ0KDQ92 = "https://www.justetf.com/en/etf-profile.html?isin=IE00BJ0KDQ92",
  justetf_Amundi_LU1681043599   = "https://www.justetf.com/en/etf-profile.html?isin=LU1681043599",
  # Lista completa de posiciones publicada por iShares (iShares Core MSCI World)
  ishares_IWDA_csv = paste0("https://www.ishares.com/uk/individual/en/products/251882/",
                            "ishares-msci-world-ucits-etf-acc-fund/1506575576011.ajax",
                            "?fileType=csv&fileName=SWDA_holdings&dataType=fund"),
  ishares_IWDA_pagina = "https://www.ishares.com/uk/individual/en/products/251882/ishares-msci-world-ucits-etf-acc-fund"
)

registro <- c("nombre,estado,bytes,tipo,url_final")
for (nm in names(pruebas)) {
  h <- new_handle(useragent = UA, timeout = 60, followlocation = TRUE)
  handle_setheaders(h, "Accept" = "text/html,application/xhtml+xml,text/csv,*/*",
                    "Accept-Language" = "en-GB,en;q=0.9")
  r <- tryCatch(curl_fetch_memory(pruebas[[nm]], handle = h), error = function(e) e)
  if (inherits(r, "error")) {
    cat(nm, ": ERROR", conditionMessage(r), "\n")
    registro <- c(registro, paste(nm, "error", 0, "", "", sep = ","))
    next
  }
  tipo <- parse_headers_list(r$headers)[["content-type"]] %||% ""
  ext  <- if (grepl("csv", tipo) || grepl("csv", nm)) "csv" else "html"
  writeBin(r$content, file.path("exploracion", paste0(nm, ".", ext)))
  cat(sprintf("%-32s %s  %8d bytes  %s\n", nm, r$status_code, length(r$content), tipo))
  registro <- c(registro, paste(nm, r$status_code, length(r$content),
                                gsub(",", ";", tipo), r$url, sep = ","))
  Sys.sleep(1.5)
}
writeLines(registro, "exploracion/registro.csv")
