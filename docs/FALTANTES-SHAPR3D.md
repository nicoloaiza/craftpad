# Funciones de Shapr3D que faltan en CraftPad

Comparación de lo que ofrece Shapr3D (según su documentación pública y sus notas de versión;
no se probó Shapr3D para esto) con lo que hace CraftPad hoy, verificado contra el código de la
app (`ios/CraftPad`), el historial de git y el catálogo de comandos del motor SolidCraft
(`solidcraft/docs/features.md`, generado desde el registro de comandos).

Leyenda: `[x]` hecho (con el commit donde llegó, si es útil) · `[~]` parcial (con la razón) ·
`[ ]` pendiente. Entre comillas invertidas, el comando del motor que lo hace (si dice
«falta en el motor», no hay comando todavía).

Última revisión: 23 de diciembre de 2026.

## Resumen

| Sección | Hecho | Parcial | Pendiente |
|---|---|---|---|
| Boceto | 20 | 0 | 0 |
| Modelado | 18 | 0 | 0 |
| Historial y organización | 8 | 0 | 0 |
| Inspección y visualización | 2 | 0 | 4 |
| Planos e intercambio | 8 | 1 | 6 |
| Mejoras de uso pedidas (fuera de la lista de Shapr3D) | 8 | 0 | 0 |
| **Total** | **64** | **1** | **10** |

## Boceto

- [x] Arco (3 puntos, tangente, centro): `sketch.arc.three_point`, `sketch.arc.tangent`, `sketch.arc.center_point` (07569bf)
- [x] Spline (interpolada y por puntos de control): `sketch.spline.fit_point`, `sketch.spline.control_point` (07569bf)
- [x] Elipse: `sketch.ellipse` (07569bf)
- [x] Polígono: `sketch.polygon.inscribed`, `.circumscribed`, `.edge` (07569bf)
- [x] Ranura: `sketch.slot.*` (07569bf)
- [x] Texto: `sketch.text`, con fuente, altura, negrita y cursiva (07569bf). Las fuentes del sistema del iPad, Georgia incluida, funcionan desde 795b514.
- [x] Punto: `sketch.point` (07569bf)
- [x] Redondeo de boceto: `sketch.fillet`; se tocan esquinas y se arrastra la flecha o se escribe el radio (031b9ce)
- [x] Chaflán de boceto: `sketch.chamfer.*`; igual, dos distancias, distancia y ángulo (031b9ce)
- [x] Proyectar aristas o caras a un boceto: `sketch.project`; lo proyectado queda enlazado al modelo (031b9ce)
- [x] Curva puente: `sketch.blend_curve`, continuidad G1 a G4 (8fa373f)
- [x] Curva de intersección: `sketch.intersect`, la sección que el plano del boceto hace en un cuerpo (8fa373f). No usa `sketch.intersection_curve` (curvas 3D entre caras).
- [x] Peines de curvatura: `inspect.curvature_comb`, en «Análisis del boceto» (8fa373f)
- [x] Detectar extremos abiertos: `sketch.loose_ends` y `sketch.loose_ends.tie` (8fa373f)
- [x] Línea, rectángulo, círculo: `sketch.line`, `sketch.circle.center`
- [x] Recortar, extender, dividir: `sketch.trim`, `sketch.extend`, `sketch.break`
- [x] Desfase, simetría, mover, copiar, girar, escalar curvas: `sketch.offset`, `sketch.mirror`, `sketch.move`, `sketch.scale`. Se hace desde la barra de la selección de curvas, y también desde «Más de boceto» → «Desfase» / «Simetría de boceto» y desde el menú de un boceto o una figura (abren el boceto con sus curvas elegidas).
- [x] Patrón lineal y circular de boceto: `sketch.pattern.*`
- [x] Restricciones y cotas: `sketch.constraint.*`, `sketch.dimension`
- [x] Importar SVG: `sketch.insert_svg`

## Modelado

- [x] Barrido: `solid.sweep`; giro, escala final, orientación, nuevo/unir/restar (6badde3)
- [x] Recubrir (loft): `solid.loft`; figuras o caras numeradas, nuevo/unir/restar (6badde3)
- [x] Dividir cuerpo: `solid.split_body`; por plano, cara o líneas de boceto (fe13bd0)
- [x] Dividir cara: `solid.split_face` (fe13bd0)
- [x] Reemplazar cara: `solid.replace_face` (fe13bd0)
- [x] Desfase de arista (curva sobre la cara): `surface.offset_curve` (fe13bd0)
- [x] Alinear: `solid.align` (0e04b09). Desde 1bdb21b deja el cuerpo apoyado y centrado sobre la cara destino, con una cara elegida por defecto que se puede cambiar.
- [x] Desmoldeo: `solid.draft` (0e04b09)
- [x] Agujero: `solid.hole`, diámetro o rosca M2–M12 (0e04b09)
- [x] Rosca: `solid.thread`, modelada o solo anotada (0e04b09)
- [x] Planos de construcción: `construct.plane` (5bfa9be, 80ee2fb)
- [x] Ejes de construcción: `construct.axis` (5bfa9be)
- [x] Puntos de construcción: `construct.point` (5bfa9be)
- [x] Primitivas: caja, esfera, cilindro, cono y toroide: `solid.box`, `.sphere`, `.cylinder`, `.cone`, `.torus`; en Insertar (5bfa9be)
- [x] Extruir, revolución, redondeo, chaflán, vaciar: `solid.extrude`, `solid.revolve`, `solid.fillet`, `solid.chamfer`, `solid.shell`
- [x] Desfasar cara, unión, resta, intersección: `solid.offset_face`, `solid.combine`
- [x] Mover, girar, escalar, simetría, patrones: `solid.move`, `solid.scale`, `solid.mirror`, `solid.pattern.*`. El manipulador en el visor llegó en a7ac4cb, 90ade13 y 31b4f8b: flechas por eje, flechas curvas de giro, valor con calculadora, «Copia» y pivote. En el menú de un boceto, «Mover boceto» y «Copiar boceto» usan ese manipulador (Copiar con «Copia» activada).
- [x] Relieve de boceto sobre cara: `solid.emboss`

## Historial y organización

- [x] Editar una operación ya hecha del historial: `timeline.inspect`, `parameters.change`, `timeline.edit`. Al tocar una operación en el historial (o «Editar» en su menú) se abre un panel con sus valores; cada uno abre la calculadora, y el resultado (nuevo/unir/restar/intersecar) se puede cambiar donde la operación lo tiene. Recalcula todo lo que viene después en un solo paso de deshacer y avisa si algo deja de calcularse. Sin manipulador en el visor para esto: los valores van por campo y calculadora.
- [x] Variables y expresiones: panel «Variables» (Insertar → Variables y expresiones) para crear, cambiar, renombrar y borrar variables con unidad (longitud, ángulo o sin unidad); el botón ƒ de «Editar» acepta nombres y fórmulas («ancho / 2»), y cambiar una variable recalcula todo lo que la usa.
- [x] Grupos en el historial: botón de carpeta en el Historial para elegir operaciones seguidas y agruparlas; tocar el grupo lo pliega o despliega, y su menú permite renombrarlo, suprimirlo o desagruparlo.
- [x] Renombrar cuerpos: `body.rename` y `timeline.rename`, deslizando la fila en la lista de elementos (a219f55). También desde «Renombrar» en el menú de un cuerpo seleccionado.
- [x] Aislar cuerpos: `browser.visibility` con `isolate`, `browser.unisolate`. «Aislar» en el menú de un cuerpo, en Modos, en las acciones de la selección y en un grupo de Elementos; arriba aparece «Salir del aislamiento» mientras dura.
- [x] Ocultar y mostrar: `browser.visibility`. Cada cuerpo conserva su fila desde 1954d87.
- [x] Panel de elementos con búsqueda: buscador y selección múltiple (a219f55); grupos de cuerpos (`browser.group`, `browser.rename_group`, `browser.ungroup`) que se pliegan, se ocultan o se aíslan juntos; «Subir» / «Bajar», «Mover a un grupo» y «Sacar del grupo» (`browser.order`, `browser.move`). El orden y los grupos se guardan con el diseño.
- [x] Papelera de proyectos recientes (de la app): «Eliminar» mueve proyectos y carpetas a la papelera (Más opciones → Papelera), donde se restauran a su carpeta o se borran para siempre; lo que lleva más de 30 días se vacía solo.

## Inspección y visualización

- [x] Medir: `inspect.measure`. Botón «Medir» en la barra (y en Modos y en los menús de cara y arista). Un elemento: arista (longitud, radio, diámetro, centro), cara (área, perímetro, radio si es cilíndrica), vértice (X, Y, Z, se imanta a las esquinas) o el cuerpo entero (volumen, área, masa con densidad a elegir, centro de masa, caja envolvente). Dos elementos: distancia mínima con su cota naranja en el visor y ΔX/ΔY/ΔZ, ángulo, centro a centro (línea azul discontinua) y distancia máxima. Cada valor se copia con un toque; «Limpiar» y «Listo».
- [x] Vista de sección: solo de vista, en el renderer de Metal (plano de recorte y tapa con rayado por stencil); no cambia el modelo ni el historial, y no usa `inspect.section`. Desde Modos o el menú de una cara: plano XY, XZ, YZ o paralelo a la cara plana tocada, por el centro del modelo y mirando a la cámara. Flecha para desplazarlo y flechas curvas para inclinarlo (con imán y valor escrito), desfase con calculadora, el punto blanco arrastrado a una esquina hace pasar el corte por ella, «Invertir lado», «Listo» (queda una píldora para volver o quitarlo) y «Quitar corte». Lo cortado no se puede tocar.
- [ ] Materiales: `material.assign`, `material.list`
- [ ] Apariencias (colores, acabados): `appearance.*`. En el menú como «próximamente».
- [ ] Entornos de render: `render.environment.set`; habría que llevarlo a Metal.
- [ ] Análisis de curvatura y cebra: `inspect.curvature_map`, `inspect.zebra`

## Planos e intercambio

- [x] Planos 2D con vistas y cotas: `drawing.create`, `drawing.view.move`, `drawing.dimension.add`, `drawing.sheet.set`. Modos → «Planos 2D»: frente, superior, lateral e isométrica con líneas ocultas a trazos, hoja A4, A3 o Carta (horizontal o vertical) con cajetín editable, mover vistas arrastrando (las alineadas siguen), cotas de longitud, radio, diámetro y ángulo tocando aristas, elegir y eliminar, deshacer. El plano se guarda en el diseño y se vuelve a dibujar desde el modelo al abrirlo.
- [x] Exportar DXF: `drawing.export` (el plano) y `sketch.export_dxf` (un boceto), desde el botón Exportar del plano o el menú Exportar → «En 2D», con la hoja de compartir.
- [ ] Exportar DWG: no es posible hoy. La única biblioteca libre que escribe DWG es LibreDWG, con licencia GPL, que no se puede usar en CraftPad (MIT/Apache) ni en SolidCraft. Alternativa: exportar DXF, que AutoCAD y los demás abren, y guardarlo como DWG allí.
- [x] Exportar PDF: `drawing.export` (vectorial, con texto real), desde el plano.
- [x] Exportar SVG: `drawing.export` (el plano) y `sketch.export_svg` (un boceto).
- [x] Exportar STL, 3MF, OBJ, STEP, IGES, glTF, USDZ: `file.export`
- [x] Importar DXF: `sketch.insert_dxf`. Insertar → «Importar archivo»: líneas, arcos, círculos, polilíneas y splines como un boceto, centrado en el boceto abierto, en la cara elegida o en XY, con su escala ajustable.
- [ ] Importar DWG: no es posible hoy. No hay un lector de DWG libre que no sea GPL (LibreDWG lo es). El motor lo reconoce y avisa: exportar el modelo como STEP, o el plano como DXF, desde la app de origen.
- [x] Imágenes de referencia: `canvas.insert`, `canvas.edit`, `canvas.delete`. Insertar → «Imagen de referencia desde Fotos» o «desde Archivos» (PNG, JPG, HEIC): sobre el plano del boceto abierto, la cara elegida o planta, alzado o perfil, semitransparente. Panel para ancho real (escala), opacidad, giro, centro, ocultar, bloquear y eliminar. Se guarda en el diseño. Pendiente: calibrar tocando dos puntos y calcar a boceto (`canvas.calibrate`, `canvas.to_sketch`).
- [ ] Importar SketchUp (.skp): no es posible hoy. El formato es cerrado y no hay lector libre en el motor. Desde SketchUp: exportar a STEP (Pro), o a OBJ, STL o glTF, que CraftPad importa como malla.
- [ ] Formatos nativos (SolidWorks, Inventor, Fusion, CATIA, Creo, NX, Solid Edge, Parasolid…): el motor trae lectores para varios (`cadmpeg`), pero SolidCraft los deja apagados a propósito por su norma de no tomar datos de CAD comercial; encenderlos es decisión del propietario. Mientras tanto: exportar a STEP o IGES desde esas apps. Sí lee STEP, IGES y Rhino `.3dm`.
- [x] Importar mallas y STEP: `file.insert_mesh`, `file.insert_step`
- [ ] Sincronización en la nube (de la app, iCloud Drive)
- [ ] Enlaces para compartir (de la app). Hoy se comparten archivos con la hoja de compartir.
- [~] Realidad aumentada: parcial. Se exporta USDZ y se abre en Vista rápida con AR; no hay AR dentro de la app.

## Mejoras de uso pedidas (fuera de la lista de Shapr3D)

- [x] Barra izquierda solo con iconos y submenús a la derecha (145e143); cada icono responde en todo su cuadro y no hay repetidos (5bfa9be)
- [x] Tooltips al pasar el Pencil y nombres a la derecha que se muestran u ocultan (b276d95). Sin desbordes ni parpadeo en los submenús desde 31b4f8b.
- [x] Lista de elementos: selección múltiple de cuerpos y operación sobre todos (a219f55)
- [x] Visibilidad independiente por cuerpo (1954d87)
- [x] Patrones: «Espaciado» y «Total» bien definidos (676c265); el patrón lineal sin flechas (277e243)
- [x] Manipulador de mover y girar para cuerpos, bocetos y curvas, con pivote, «Copia» y calculadora (a7ac4cb, 90ade13, 31b4f8b)
- [x] Texto con las fuentes del sistema del iPad (795b514)
- [x] Menús sin «próximamente» en lo que ya funciona: Renombrar, Mover boceto, Copiar boceto, Desfase, Simetría de boceto, Aislar

## Orden de trabajo

1. **Boceto** (hecho) y **Modelado** (hecho).
2. **Historial y organización** (hecho).
3. **Medir** y **vista de sección** (hechos).
