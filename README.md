# CraftPad — cliente no oficial de SolidCraft para iPad

> **No oficial.** CraftPad no está afiliado a los mantenedores de SolidCraft ni cuenta con su
> respaldo. «SolidCraft» se usa aquí solo para nombrar el motor sobre el que funciona. Este
> repositorio no contiene código, logos ni iconos de SolidCraft: `scripts/fetch-solidcraft.sh`
> descarga SolidCraft, que se rige por sus propias licencias (MIT o Apache-2.0 para el código y
> LICENSE-BRAND para su nombre, logo e iconos).

CraftPad es una app nativa de iPad (SwiftUI + Metal) que funciona sobre el **núcleo de SolidCraft
en Rust**, sin reescribirlo. El kernel B-rep, el solver de restricciones, el historial
paramétrico, los archivos `.sc` y la exportación son los mismos que usa la app de escritorio de
SolidCraft. CraftPad solo añade una interfaz pensada para el tacto y el Apple Pencil.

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
redondeo/chaflán/vaciado, Coincidente entre líneas/círculos, versión del núcleo, huella de
mallas). Los tests Swift (`ios/CraftPadTests`) cubren la calculadora, el editor de
restricciones, Coincidente, patrones, el objetivo de Extruir/Girar y que el visor Metal cree sus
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
| Squeeze (Pencil Pro) | abre la paleta de herramientas |
| 1 dedo | orbitar |
| 2 dedos | desplazar y pellizcar para zoom |
| Doble toque con 1 dedo | encuadrar la pieza |
| Toque con 2 / 3 dedos | deshacer / rehacer |
| Toque con 1 dedo | seleccionar (funciona sin Pencil) |
| Botón "Dibujar con el dedo" | sin Pencil: 1 dedo dibuja, 2 orbitan, 3 desplazan |
| Trackpad / ratón | clic selecciona, arrastrar orbita, scroll orbita, pellizco hace zoom |
| Teclado | V L R C (herramientas), S boceto, E extruir, F redondear, ⌘Z / ⇧⌘Z, ↩ terminar boceto |

Cuando el Pencil está dibujando, la palma y los dedos apoyados no mueven la vista.

**Modelado (estilo Shapr3D):** tocas algo y abajo aparecen las herramientas que aplican.
Un boceto ofrece Extruir y Revolución; una cara, Empujar/tirar, Boceto aquí y Vaciar; las
aristas, Redondear y Chaflán. Al abrir una herramienta, el resultado se ve en naranja en vivo
(`Session::preview_visible_world`: no toca el documento hasta «Aceptar»). La distancia de
Extruir también se ajusta arrastrando la flecha naranja, con el Pencil o el dedo. Tocar suma o
quita caras o aristas del mismo tipo, y arrastrar el Pencil sobre el modelo selecciona por área
las aristas que quedan dentro.

## Qué hay (fase 1) y qué falta

**Hecho**
- Puente Rust↔Swift: comandos JSON genéricos, así que cualquier comando nuevo de SolidCraft
  está disponible sin tocar el puente.
- Biblioteca de proyectos en la pantalla inicial: tarjetas con vista previa y nombre, renombrar,
  seleccionar (y seleccionar todo) para eliminar con confirmación, crear documento con **+**,
  importar proyectos y crear carpetas. Los archivos viven en Documentos de la app (visibles en
  Archivos) y se guardan solos mientras se edita.
- Visor Metal (MSAA 4×, transparencias, aristas, resaltado de cara) que redibuja solo cuando hay
  cambios, para cuidar la batería.
- Bocetos en XY/XZ/YZ o sobre una cara tocada (el boceto queda anclado a la cara): líneas
  encadenadas, rectángulos y círculos, con rejilla adaptativa y cierre automático del contorno.
- Extruir (unir/cortar, invertir), redondear aristas elegidas con el Pencil, historial con
  suprimir/eliminar, deshacer/rehacer del sistema.

**Fase 2 (hecha):** herramientas Extruir (boceto o cara, con ángulo de inclinación), Revolución,
Redondear, Chaflán, Vaciar, Empujar/tirar, Mover, Girar, Escalar, Simetría, Combinar, Relieve y
patrones rectangulares y circulares, con vista previa en vivo, flecha arrastrable, campos con
calculadora (admite sumas como «10+5»), acciones sugeridas según la selección, selección
múltiple y por área.

**Fase 3 (hecha):** cotas y restricciones del boceto (`sketch.dimension`,
`sketch.constraint.*`), recortar/extender/dividir, desfase y transformaciones de curvas,
importar SVG, proyectar sobre superficies, importar mallas y STEP, exportar (`file.export`).

**Novedades (20–22 de diciembre de 2026):**
- Barra de iconos con submenús que se abren a la derecha.
- Patrones en el visor: anillos y flecha arrastrable. **Espaciado** es el ángulo o la distancia
  entre copias y **Total** el que ocupan todas; en el patrón lineal los botones de eje muestran
  solo la letra.
- Cada operación puede crear un **cuerpo nuevo**; se recuperaron las herramientas de arista.
- Atributos de curvas del boceto, e icono de la app (`AppIcon`).
- Los toques ya no eligen curvas de boceto que quedan ocultas tras el modelo.
- Correcciones: refresco selectivo de mallas, FFI más robusto y más tests (`contract.rs` y
  `CraftPadTests.swift`).
- **CI** (`.github/workflows/ci.yml`): un solo run por rama (cancela los anteriores), límite de
  4 h por job y simulador solo para arm64 (el motor no trae x86_64).

**Siguiente**
1. Editar operaciones del historial (`timeline.edit`) y la barra de retroceso (`timeline.roll_to`).
2. Arrastrar puntos del boceto con `live: true`, que el motor ya soporta para gestos.
3. Enviar a Bambu Studio (`file.export` con `lay_on_print_faces`).
4. Mover el visor a `viewport-gpu` de SolidCraft (wgpu sobre Metal), para tener los mismos
   colores, secciones y análisis que la app de escritorio.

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
- `project.yml` y `CraftPad/Info.plist` se mantienen a mano a la par.

## Licencia

La app muestra todos los avisos en **Más opciones → Acerca de CraftPad**: los de SolidCraft salen
del motor compilado, y los de las bibliotecas que solo usa CraftPad (UniFFI, entre otras), de
`ios/CraftPad/Resources/THIRD-PARTY-CRAFTPAD.txt`. Ese archivo se regenera con
`scripts/third-party.py` al cambiar `Cargo.lock` o `SOLIDCRAFT_REV`; la CI comprueba que esté al día.

El código de este repositorio se publica bajo la licencia MIT o la Apache-2.0, a tu elección
(`LICENSE-MIT`, `LICENSE-APACHE`). `vendor/backtrace` conserva sus propias licencias (MIT o
Apache-2.0).
