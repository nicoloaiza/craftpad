# CraftPad — cliente no oficial de SolidCraft para iPad

**Español** · [English](README.en.md)

> **No oficial.** CraftPad no está afiliado a los mantenedores de SolidCraft ni cuenta con su
> respaldo. «SolidCraft» se usa aquí solo para nombrar el motor sobre el que funciona. Este
> repositorio no contiene código, logos ni iconos de SolidCraft: `scripts/fetch-solidcraft.sh`
> descarga SolidCraft, que se rige por sus propias licencias (MIT o Apache-2.0 para el código y
> LICENSE-BRAND para su nombre, logo e iconos).

CraftPad es una app nativa de iPad (SwiftUI + Metal) que funciona sobre el **núcleo de SolidCraft
en Rust**, sin reescribirlo. El kernel B-rep, el solver de restricciones, el historial
paramétrico, los archivos `.sc` y la exportación son los mismos que usa la app de escritorio de
SolidCraft. CraftPad añade una interfaz pensada para el tacto y el Apple Pencil.

```
┌────────────── SwiftUI (iPad) ───────────────┐
│ DesignView · ToolRail · Paneles · Historial  │
│ CADCanvasView (Metal): Pencil ≠ dedos        │
└──────────────────┬───────────────────────────┘
                   │ Swift generado por UniFFI
┌──────────────────▼───────────────────────────┐
│ solidcraft-ffi (Rust, este repo)              │
│  CraftEngine: execute(cmd, json) · run_script │
│  open/save .sc · display_meshes · timeline    │
└──────────────────┬───────────────────────────┘
                   │ dependencia por ruta
┌──────────────────▼───────────────────────────┐
│ SolidCraft upstream (sin cambios)            │
│  engine → doc → kernel → solidcore           │
└──────────────────────────────────────────────┘
```

## Por qué es un proyecto aparte

El `AGENTS.md` de SolidCraft dice que el código de las apps es **solo Rust** y que **cualquier
integración con otra plataforma necesita el visto bueno del mantenedor**. Una app en Swift no
encaja en el repo oficial sin hablarlo antes. Por eso vive aparte: depende de SolidCraft sin
modificarlo (`SOLIDCRAFT_REV` fija el commit). Para proponer que se integre
habría que abrir antes una discusión con el mantenedor.

## Compilar (en el Mac)

Requisitos: Xcode 16 o posterior, `rustup`, XcodeGen (`brew install xcodegen`).

```sh
scripts/fetch-solidcraft.sh     # clona SolidCraft en ./solidcraft al commit fijado
scripts/build-ios.sh            # motor para iPad y simulador + bindings + proyecto Xcode
open ios/CraftPad.xcodeproj
```

Por defecto compila solo para el simulador y con el perfil `ipad-dev` (optimizado pero sin LTO),
así que un cambio en el puente se recompila en segundos y lo demás es enlazar. Los bindings de
Swift solo se regeneran si cambió el código del puente.

```sh
TARGETS=device scripts/build-ios.sh                       # tu iPad
TARGETS="sim device" PROFILE=release scripts/build-ios.sh # versión final, con LTO
XCODEGEN=1 scripts/build-ios.sh                           # regenerar el proyecto desde ios/project.yml
```

Firma: el proyecto lee `ios/Signing.xcconfig`, que incluye `ios/Local.xcconfig` si existe. Ese
archivo no está en git; crea el tuyo con tu equipo:

```sh
echo 'DEVELOPMENT_TEAM = TU_EQUIPO' > ios/Local.xcconfig
```

La primera compilación de cada perfil y cada target tarda bastante (~1,6 millones de líneas de
Rust). Las siguientes reutilizan todo lo que ya está compilado.

Pruebas del puente (en cualquier sistema):

```sh
cargo test -p solidcraft-ffi    # soporte de ejemplo + contrato con el motor (SVG, undo, patrones, body…)
```

Los tests de `crates/solidcraft-ffi/tests/contract.rs` congelan lo que la app espera del motor
(ids de curvas SVG, profundidad de undo real, patrones con el original incluido, `body` en
redondeo/chaflán/vaciado, Coincidente entre líneas/círculos, huella de mallas), y los de
`bracket.rs`, un soporte completo, la versión del núcleo y que el motor traiga sus licencias. Los tests Swift (`ios/CraftPadTests`) cubren la calculadora, el editor de
restricciones, Coincidente, patrones, los avisos de licencia, el objetivo de Extruir/Girar y que el visor Metal cree sus
pipelines y suba mallas fuera del hilo principal:

```sh
xcodebuild -project ios/CraftPad.xcodeproj -scheme CraftPad \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)' CODE_SIGNING_ALLOWED=NO test
```

## Cómo se maneja

| Entrada | Acción |
|---|---|
| **Apple Pencil** | dibuja con la herramienta activa; un toque selecciona cara o arista |
| Pencil cerca de la pantalla (hover) | vista previa del próximo punto, con imán a la rejilla |
| Doble toque en el Pencil | cambia a la herramienta anterior |
| Squeeze (Pencil Pro) | dentro de un boceto, abre la paleta de herramientas |
| 1 dedo | orbitar |
| 2 dedos | desplazar y pellizcar para zoom |
| Botón junto al cubo de vistas | vista isométrica y encuadrar la pieza |
| Toque con 2 / 3 dedos | deshacer / rehacer |
| Toque con 1 dedo | seleccionar (funciona sin Pencil) |
| Doble toque con 1 dedo | encuadrar la pieza |
| Botón "Dibujar con el dedo" | sin Pencil: 1 dedo dibuja, 2 orbitan, 3 desplazan |
| Trackpad / ratón | clic selecciona, arrastrar orbita, scroll orbita, pellizco hace zoom |
| Teclado (modelo, sin nada seleccionado) | S boceto, L R C (línea, rectángulo, círculo), E extruir, O revolución, F redondear, H chaflán, K vaciar |
| Teclado (boceto, sin curvas seleccionadas) | V L A S R C E G O W P (seleccionar y dibujar), F H (redondeo, chaflán), T X D (recortar, extender, dividir), J B I (proyectar, puente, intersección) |
| Teclado (siempre) | ⌘Z / ⇧⌘Z, ↩ aceptar, Esc cancelar o salir del boceto |

Cuando el Pencil está dibujando, la palma y los dedos apoyados no mueven la vista.

**Modelado:** la barra de iconos de la izquierda cambia según lo que tengas seleccionado: una cara
ofrece Boceto aquí, Desfasar cara o Vaciar; una arista, Redondear y Chaflán; un cuerpo, Mover/Rotar,
Escalar o Simetría, y un submenú «Patrón» a la derecha con **Lineal** y **Circular**.
Los submenús muestran el nombre junto a cada icono. En la barra solo hay iconos: el nombre aparece al
pasar el Pencil o el puntero y al mantener pulsado (sin activar la herramienta), y el último botón de
la barra muestra u oculta los nombres. El resultado se ve en vivo antes de aceptar (`Session::preview_visible_world`:
no toca el documento). Los valores se ajustan arrastrando las flechas o el punto naranja, o tocando
la cifra, que abre la calculadora (admite sumas como «10+5»). Tocar suma o quita elementos de la
selección, y arrastrar el Pencil sobre el modelo elige las aristas que quedan dentro del recuadro.

## Las herramientas en acción

Grabado en la app, en el simulador de iPad. El círculo naranja marca dónde se toca; se añadió solo
para grabar y las pausas están recortadas.

| | |
|---|---|
| **Boceto y cotas**<br>![Dibujar un rectángulo y un círculo, y escribir su diámetro](docs/gifs/boceto.gif) | **Extruir**<br>![Tocar una zona del boceto y arrastrar la flecha para darle altura](docs/gifs/extruir.gif) |
| **Redondear aristas**<br>![Elegir dos aristas y arrastrar para cambiar el radio](docs/gifs/redondear.gif) | **Patrón lineal**<br>![Repetir un cuerpo y arrastrar la flecha para separar las copias](docs/gifs/patron.gif) |
| **Mover y girar**<br>![Seleccionar un cuerpo, subirlo y girarlo con el manipulador](docs/gifs/mover.gif) | **Vista de sección**<br>![Cortar la pieza por un plano y desplazar el corte](docs/gifs/seccion.gif) |
| **Editar el historial**<br>![Cambiar la distancia de una extrusión ya hecha y ver cómo se recalcula la pieza](docs/gifs/historial.gif) | **Planos 2D**<br>![Crear un plano A4 con sus vistas y añadir cotas](docs/gifs/planos.gif) |

## Qué hace

- **Proyectos:** biblioteca con carpetas, vistas previas, importación y papelera de 30 días. Los
  diseños se guardan solos y están visibles en la app Archivos.
- **Boceto:** línea, arco, spline, rectángulo, círculo, elipse, polígono, ranura, texto y punto;
  redondeo, chaflán, recortar, extender, dividir, desfase, simetría y patrones; proyectar, curva
  puente e intersección; restricciones y cotas; imán a puntos; peines de curvatura y extremos abiertos.
- **Sólidos:** extruir, revolución, barrido, recubrir, redondear, chaflán, vaciar, desmoldeo, agujero,
  rosca, relieve, primitivas, operaciones booleanas, dividir y reemplazar caras, alinear, patrones y
  planos, ejes y puntos de construcción. Mover y girar usan un manipulador en el visor, con pivote y copia.
- **Historial:** editar, suprimir, renombrar y agrupar operaciones; variables y expresiones; lista de
  elementos con búsqueda, grupos y aislamiento de cuerpos.
- **Inspección:** medir y vista de sección.
- **Planos 2D:** vistas, cotas y cajetín, con exportación a PDF, SVG y DXF.
- **Importar:** STEP, IGES, Rhino `.3dm`, STL, 3MF, OBJ, PLY, glTF, USD/USDZ, SVG, DXF e imágenes de
  referencia.
- **Exportar:** STL, 3MF, OBJ, STEP, IGES, glTF y USDZ; los bocetos, a DXF y SVG.

El detalle, con el comando del motor que usa cada función, está en
[`docs/FUNCIONES.md`](docs/FUNCIONES.md).

**Estado:** el proyecto solo recibe correcciones y mejoras de lo que ya existe; no se planean
funciones nuevas.

## Límites conocidos

- Los plugins de SolidCraft están apagados: usan wasmtime con Cranelift (JIT), y iOS no lo permite.
- Falta "Lift Cam" (`solid.cam`). Su crate (`solidcraft-engine-cam`) vuelve a encender los plugins,
  así que el puente instala esa familia de comandos vacía (`ensure_installed` en el puente).
- El puente rechaza diseños con más de 1,5 millones de triángulos (`TooLarge`): cada triángulo
  cruza Rust → UniFFI → Swift → Metal y se retiene para picking, y unos pocos millones de
  triángulos pueden agotar la memoria del iPad.
- El guardado y la carga corren en segundo plano (cola serial del motor / cola global), pero
  abrir un `.sc` muy grande sigue tardando lo que tarde el motor en parsearlo.
- La selección se calcula en la CPU. Va bien en piezas normales; para ensambles muy grandes
  convendrá hacerla en la GPU.
- El refresco reconstruye las mallas en segundo plano y solo sube buffers GPU de los cuerpos que
  cambiaron; inspecciona solo los bocetos tocados (los demás se cachean).
- El identificador de la app sigue siendo `dev.nicoloaiza.SolidCraftPad`: con otro, iPadOS la instala
  como una app distinta, sin los diseños guardados.

## Licencia

La app muestra todos los avisos en **Más opciones → Acerca de CraftPad**: los de SolidCraft salen
del motor compilado, y los de las bibliotecas que solo usa CraftPad (UniFFI, entre otras), de
`ios/CraftPad/Resources/THIRD-PARTY-CRAFTPAD.txt`. Ese archivo se regenera con
`scripts/third-party.py` al cambiar `Cargo.lock` o `SOLIDCRAFT_REV`; la CI comprueba que esté al día.

El código de este repositorio se publica bajo la licencia MIT o la Apache-2.0, a tu elección
(`LICENSE-MIT`, `LICENSE-APACHE`). `vendor/backtrace` conserva sus propias licencias (MIT o
Apache-2.0).
