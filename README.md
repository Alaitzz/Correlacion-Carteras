# ¿Diversifica de verdad tu cartera?

Herramienta web para comparar la **correlación entre fondos y ETFs** a partir de su ISIN.
Sirve para detectar fondos que parecen distintos pero se mueven casi igual (por ejemplo,
un MSCI World y un S&P 500) y para encontrar alternativas que aporten diversificación real.

- **R** descarga los precios de Yahoo Finance, los convierte a euros y genera los datos.
- **Una página HTML estática** (sin servidor) hace los cálculos en el navegador.
- **GitHub Actions** actualiza los datos cada semana y publica la página en **GitHub Pages**.

## Qué permite hacer la página

1. Elegir fondos del catálogo por nombre, ISIN o ticker, o pegando una lista de ISINs.
2. Indicar el peso de cada fondo en tu cartera.
3. Ver la **matriz de correlaciones**, ordenada para que los fondos parecidos queden juntos.
4. Ver los **pares redundantes**: los que superan un umbral configurable (0,90 por defecto).
5. Ver un **dendrograma** con los grupos de fondos que se comportan igual.
6. Ver un **ranking de fondos para diversificar**: los del catálogo con menor correlación con *tu cartera*.
7. Ver la **correlación móvil** entre dos fondos (o entre un fondo y tu cartera), para ver si aguanta en las crisis.
8. Copiar un enlace que abre la página con la misma selección.

## Puesta en marcha (unos 10 minutos)

1. **Crea un repositorio** en GitHub (por ejemplo `correlacion-carteras`). Puede ser público o
   privado, pero GitHub Pages en repositorios privados requiere un plan de pago.
2. **Sube todos los archivos** de esta carpeta, manteniendo la estructura, incluida la carpeta
   oculta `.github`. Desde la web: *Add file → Upload files* y arrastra el contenido. O desde la terminal:
   ```bash
   git init && git add . && git commit -m "Primera versión"
   git branch -M main
   git remote add origin https://github.com/TU_USUARIO/correlacion-carteras.git
   git push -u origin main
   ```
3. **Activa GitHub Pages**: *Settings → Pages → Build and deployment → Source:* **GitHub Actions**.
4. **Lanza la primera actualización**: pestaña *Actions → Actualizar datos y publicar → Run workflow*.
   Tarda 3–5 minutos. Al terminar, verás la dirección de la página
   (`https://TU_USUARIO.github.io/correlacion-carteras/`).

Mientras no se ejecute esa primera actualización, la página muestra **datos simulados** con un
aviso en amarillo, para que puedas ver cómo funciona.

A partir de ahí los datos se actualizan solos **cada sábado**. También se actualizan cada vez que
modificas `isins.csv`.

## Añadir o quitar fondos del catálogo

Edita `isins.csv` (directamente en la web de GitHub sirve):

```csv
isin,nombre,categoria,ticker
IE00B4L5Y983,iShares Core MSCI World (Acc),Renta variable global,IWDA.AS
IE00B4K48X80,iShares Core MSCI Europe (Acc),Europa,
,Índice S&P 500,Índices de referencia,^GSPC
```

- **isin**: el ISIN del fondo. Puede quedar vacío para índices, que no tienen ISIN.
- **nombre** y **categoria**: lo que se muestra en la página. Las categorías son libres.
- **ticker** (opcional): el código de Yahoo Finance. **Si lo dejas vacío, el script lo busca
  automáticamente a partir del ISIN.** Prefiere las cotizaciones en euros (Xetra, Ámsterdam, París…)
  y guarda el resultado en `datos/tickers_resueltos.csv`. Rellénalo a mano solo si quieres una
  cotización concreta o si la búsqueda automática falla.

Al guardar el cambio, GitHub Actions vuelve a generar los datos y publica la página. Si algún ISIN
no se encuentra, la página lo indica en la línea de información de la parte superior, y el registro
de la ejecución en *Actions* da el detalle.

> **Fondos indexados (no cotizados):** Yahoo Finance tiene muchos fondos de Vanguard, Amundi,
> Fidelity, etc., con tickers del tipo `0P0000…F`. Si la búsqueda por ISIN no los encuentra,
> busca el fondo en finance.yahoo.com y copia el ticker en la columna `ticker`.

## Ejecutarlo en tu ordenador

Necesitas R (≥ 4.0) y dos paquetes:

```r
install.packages(c("jsonlite", "curl"))
```

```bash
Rscript R/actualizar_datos.R           # datos reales
DEMO=1 Rscript R/actualizar_datos.R    # datos simulados, sin conexión
```

Después, abre `docs/index.html` en el navegador (doble clic; no hace falta servidor).

Opciones (variables de entorno):

| Variable       | Por defecto  | Qué hace                                      |
|----------------|--------------|-----------------------------------------------|
| `MONEDA_BASE`  | `EUR`        | Moneda a la que se convierten todos los precios |
| `FECHA_INICIO` | `2005-01-01` | Primera fecha que se descarga                 |

## Estructura

```
isins.csv                      Catálogo de fondos (lo que editas tú)
R/actualizar_datos.R           Descarga, conversión a EUR, paso a semanal → docs/datos.js
docs/index.html                La página web (HTML + JavaScript, sin dependencias externas)
docs/datos.js                  Datos generados (no editar a mano)
datos/precios/*.csv            Caché de precios: si Yahoo falla, se usan los últimos guardados
datos/tickers_resueltos.csv    Traducciones ISIN → ticker ya encontradas
.github/workflows/actualizar.yml  Actualización semanal y publicación en Pages
```

## Metodología

- **Precios**: cierre ajustado por dividendos y splits (Yahoo Finance), convertido a la moneda base
  con el tipo de cambio de cada semana. Para un inversor en euros, el efecto divisa forma parte del riesgo real.
- **Frecuencia**: semanal, con el cierre del viernes. Las rentabilidades diarias subestiman la correlación
  entre bolsas con horarios distintos (Europa frente a EE. UU. o Asia). Opcionalmente, también mensual.
- **Correlación**: Pearson entre rentabilidades, por pares, usando solo las fechas comunes. Exige un
  mínimo de 26 semanas (o 12 meses) en común.
- **Tu cartera**: media ponderada de las rentabilidades de tus fondos, con reequilibrio semanal,
  desde la fecha en que existen todos.
- **Agrupación**: clúster jerárquico de enlace medio con distancia `1 − correlación`.

## Limitaciones

- Yahoo Finance no tiene una API oficial: puede cambiar o limitar el acceso. El script reintenta las
  descargas y, si fallan, mantiene los últimos datos guardados.
- Los índices (`^GSPC`, `^NYA`…) son índices de precio, sin dividendos. Para correlaciones el efecto es mínimo.
- La correlación pasada no garantiza la futura. En las crisis, las correlaciones tienden a subir justo cuando más falta hace diversificar.
- Correlación baja no significa buena inversión. Esta herramienta es informativa y **no es asesoramiento financiero**.
