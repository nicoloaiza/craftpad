# CraftPad features: what is there and what is not

[Español](FUNCIONES.md) · **English**

A list of features usual in a CAD app and what CraftPad does with each today, checked against the
app's code (`ios/CraftPad`) and the SolidCraft engine's command catalogue
(`solidcraft/docs/features.md`, generated from the command registry).

Key: `[x]` done · `[~]` partial (with the reason) · `[ ]` not there, and not planned: the project only
receives fixes and improvements. In backticks, the engine command that does it. The app's interface is
in Spanish, so menu and button names are given in Spanish, in italics, with their meaning.

Last reviewed: 29 December 2026.

## Summary

| Section | Done | Partial | Not there |
|---|---|---|---|
| Sketch | 20 | 0 | 0 |
| Modelling | 18 | 0 | 0 |
| History and organisation | 8 | 0 | 0 |
| Inspection and display | 2 | 0 | 4 |
| Drawings and exchange | 8 | 1 | 6 |
| Requested usability improvements (outside the initial list) | 8 | 0 | 0 |
| **Total** | **64** | **1** | **10** |

## Sketch

Drawing a rectangle and a circle, dimensioning the diameter and changing it with the calculator:

![Sketch with a diameter dimension](gifs/boceto.gif)

- [x] Arc (3 points and tangent): `sketch.arc.three_point`, `sketch.arc.tangent`
- [x] Spline (interpolated and by control points): `sketch.spline.fit_point`, `sketch.spline.control_point`
- [x] Ellipse: `sketch.ellipse`
- [x] Polygon: `sketch.polygon.inscribed`, `.circumscribed`
- [x] Slot: `sketch.slot.*`
- [x] Text: `sketch.text`, with font, height, bold and italic. The iPad's system fonts work, Georgia included.
- [x] Point: `sketch.point`
- [x] Sketch fillet: `sketch.fillet`; tap corners, then drag the arrow or type the radius
- [x] Sketch chamfer: `sketch.chamfer.*`; equal, two distances, distance and angle
- [x] Project edges or faces into a sketch: `sketch.project`; what is projected stays linked to the model
- [x] Bridge curve: `sketch.blend_curve`, G1 to G4 continuity
- [x] Intersection curve: `sketch.intersect`, the section the sketch plane makes in a body. It does not use `sketch.intersection_curve` (3D curves between faces).
- [x] Curvature combs: `inspect.curvature_comb`, in *Análisis del boceto* (sketch analysis)
- [x] Find loose ends: `sketch.loose_ends` and `sketch.loose_ends.tie`
- [x] Line, rectangle, circle: `sketch.line`, `sketch.circle.center`. A rectangle is created with its constraints, so it keeps its right angles when you dimension a side.
- [x] Trim, extend, split: `sketch.trim`, `sketch.extend`, `sketch.break`
- [x] Offset, mirror, move, copy, rotate, scale curves: `sketch.offset`, `sketch.mirror`, `sketch.move`, `sketch.scale`. Done from the curve selection bar, and also from *Más de boceto* (more sketch tools) → *Desfase* (offset) / *Simetría de boceto* (sketch mirror) and from the menu of a sketch or a shape (they open the sketch with its curves picked).
- [x] Linear and circular sketch pattern: `sketch.pattern.*`
- [x] Constraints and dimensions: `sketch.constraint.*`, `sketch.dimension`
- [x] Import SVG: `sketch.insert_svg`

## Modelling

Extrude: tap an area of the sketch and drag the orange arrow.

![Extruding an area of the sketch](gifs/extruir.gif)

Fillet: pick the edges and drag to change the radius.

![Filleting two edges](gifs/redondear.gif)

Linear pattern: the distance is set by dragging the arrow.

![Linear pattern of a body](gifs/patron.gif)

Move and rotate: *Seleccionar cuerpo* (select body), or *Mover* (move) from a face or an edge, shows the manipulator, with straight arrows to move and curved ones to rotate.

![Moving and rotating a body](gifs/mover.gif)

- [x] Sweep: `solid.sweep`; twist, end scale, orientation, new/join/cut
- [x] Loft: `solid.loft`; numbered shapes or faces, new/join/cut
- [x] Split body: `solid.split_body`; by plane, face or sketch lines
- [x] Split face: `solid.split_face`
- [x] Replace face: `solid.replace_face`
- [x] Edge offset (a curve on the face): `surface.offset_curve`
- [x] Align: `solid.align`. Leaves the body resting on and centred over the target face, with a face picked by default that you can change.
- [x] Draft: `solid.draft`
- [x] Hole: `solid.hole`, by diameter or M2–M12 thread
- [x] Thread: `solid.thread`, modelled or annotated only
- [x] Construction planes: `construct.plane`
- [x] Construction axes: `construct.axis`
- [x] Construction points: `construct.point`
- [x] Primitives: box, sphere, cylinder, cone and torus: `solid.box`, `.sphere`, `.cylinder`, `.cone`, `.torus`; in *Insertar* (insert)
- [x] Extrude, revolve, fillet, chamfer, shell: `solid.extrude`, `solid.revolve`, `solid.fillet`, `solid.chamfer`, `solid.shell`
- [x] Offset face, union, subtract, intersect: `solid.offset_face`, `solid.combine`
- [x] Move, rotate, scale, mirror, patterns: `solid.move`, `solid.scale`, `solid.mirror`, `solid.pattern.*`. A manipulator in the viewport: an arrow per axis, curved arrows to rotate, values with the calculator, *Copia* (copy) and a pivot. In a sketch's menu, *Mover boceto* (move sketch) and *Copiar boceto* (copy sketch) use the same manipulator (the latter with *Copia* on).
- [x] Emboss a sketch on a face: `solid.emboss`

## History and organisation

Changing the distance of an existing extrusion: the fillet after it is recalculated by itself.

![Editing an operation in the history](gifs/historial.gif)

- [x] Edit an existing operation in the history: `timeline.inspect`, `parameters.change`, `timeline.edit`. Tapping an operation in the history (or *Editar*, edit, in its menu) opens a panel with its values; each opens the calculator, and the result (new/join/cut/intersect) can be changed where the operation has one. It recalculates everything after it in a single undo step and warns if something stops computing. There is no viewport manipulator for this: values go through fields and the calculator.
- [x] Variables and expressions: the *Variables* panel (*Insertar* → *Variables y expresiones*) to create, change, rename and delete variables with a unit (length, angle or none); the ƒ button in *Editar* accepts names and formulas ("ancho / 2"), and changing a variable recalculates everything that uses it.
- [x] Groups in the history: a folder button in *Historial* (history) to pick consecutive operations and group them; tapping the group folds or unfolds it, and its menu lets you rename, suppress or ungroup it.
- [x] Rename bodies: `body.rename` and `timeline.rename`, by swiping the row in the element list. Also from *Renombrar* (rename) in a selected body's menu.
- [x] Isolate bodies: `browser.visibility` with `isolate`, `browser.unisolate`. *Aislar* (isolate) in a body's menu, in *Modos* (modes), in the selection's actions and on a group in *Elementos* (elements); *Salir del aislamiento* (leave isolation) shows at the top while it lasts.
- [x] Hide and show: `browser.visibility`. Each body keeps its row.
- [x] Element panel with search: a search field and multiple selection; body groups (`browser.group`, `browser.rename_group`, `browser.ungroup`) that fold, hide or isolate together; *Subir* / *Bajar* (up / down), *Mover a un grupo* (move to a group) and *Sacar del grupo* (take out of the group) (`browser.order`, `browser.move`). Order and groups are saved with the design.
- [x] Bin for recent projects (the app's own): *Eliminar* (delete) moves projects and folders to the bin (*Más opciones* → *Papelera*), where they can be restored to their folder or deleted for good; anything older than 30 days is emptied automatically.

## Inspection and display

Section view through the XZ plane, sliding the cut with the arrow:

![Section view](gifs/seccion.gif)

- [x] Measure: `inspect.measure`. The *Medir* (measure) button in the bar (and in *Modos* and in the face and edge menus). One item: an edge (length, radius, diameter, centre), a face (area, perimeter, radius if cylindrical), a vertex (X, Y, Z, snapping to corners) or the whole body (volume, area, mass with a density you choose, centre of mass, bounding box). Two items: minimum distance with its orange dimension in the viewport and ΔX/ΔY/ΔZ, angle, centre to centre (dashed blue line) and maximum distance. Each value is copied with a tap; *Limpiar* (clear) and *Listo* (done).
- [x] Section view: display only, in the Metal renderer (clipping plane and hatched cap by stencil); it changes neither the model nor the history, and does not use `inspect.section`. From *Modos* or a face's menu: the XY, XZ or YZ plane, or parallel to the flat face tapped, through the model's centre and facing the camera. An arrow to slide it and curved arrows to tilt it (with snapping and typed values), an offset with the calculator, a white dot that makes the cut pass through a corner when dragged onto it, *Invertir lado* (flip side), *Listo* (a pill stays to return to it or remove it) and *Quitar corte* (remove cut). What is cut away cannot be tapped.
- [ ] Materials: `material.assign`, `material.list`
- [ ] Appearances (colours, finishes): `appearance.*`. In the menu as *próximamente* (coming soon).
- [ ] Render environments: `render.environment.set`; it would have to be brought to Metal.
- [ ] Curvature and zebra analysis: `inspect.curvature_map`, `inspect.zebra`

## Drawings and exchange

An A4 drawing with the model's views and dimensions added by tapping edges:

![2D drawing with dimensions](gifs/planos.gif)

- [x] 2D drawings with views and dimensions: `drawing.create`, `drawing.view.move`, `drawing.dimension.add`, `drawing.sheet.set`. *Modos* → *Planos 2D* (2D drawings): front, top, side and isometric with dashed hidden lines; A4, A3 or Letter sheet (landscape or portrait) with an editable title block; move views by dragging (aligned ones follow); length, radius, diameter and angle dimensions by tapping edges; select and delete; undo. The drawing is saved in the design and redrawn from the model when opened.
- [x] Export DXF: `drawing.export` (the drawing) and `sketch.export_dxf` (a sketch), from the drawing's *Exportar* (export) button or the *Exportar* menu → *En 2D* (in 2D), with the share sheet.
- [ ] Export DWG: not possible today. The only free library that writes DWG is LibreDWG, under the GPL, which cannot be used in CraftPad (MIT/Apache) or in SolidCraft. Alternative: export DXF, which AutoCAD and the others open, and save it as DWG there.
- [x] Export PDF: `drawing.export` (vector, with real text), from the drawing.
- [x] Export SVG: `drawing.export` (the drawing) and `sketch.export_svg` (a sketch).
- [x] Export STL, 3MF, OBJ, STEP, IGES, glTF, USDZ: `file.export`
- [x] Import DXF: `sketch.insert_dxf`. *Insertar* → *Importar archivo* (import file): lines, arcs, circles, polylines and splines as a sketch, centred in the open sketch, on the chosen face or on XY, with adjustable scale.
- [ ] Import DWG: not possible today. There is no free DWG reader that is not GPL (LibreDWG is). The engine recognises the format and says so: export the model as STEP, or the drawing as DXF, from the source app.
- [x] Reference images: `canvas.insert`, `canvas.edit`, `canvas.delete`. *Insertar* → *Imagen de referencia desde Fotos* (from Photos) or *desde Archivos* (from Files) (PNG, JPG, HEIC): on the open sketch's plane, the chosen face, or plan, front or side view, semi-transparent. A panel for real width (scale), opacity, rotation, centre, hide, lock and delete. Saved in the design. Not done yet: calibrating by tapping two points and tracing to a sketch (`canvas.calibrate`, `canvas.to_sketch`).
- [ ] Import SketchUp (.skp): not possible today. The format is closed and the engine has no free reader. From SketchUp: export to STEP (Pro), or to OBJ, STL or glTF, which CraftPad imports as a mesh.
- [ ] Native formats (SolidWorks, Inventor, Fusion, CATIA, Creo, NX, Solid Edge, Parasolid…): the engine has readers for several (`cadmpeg`), but SolidCraft leaves them off on purpose, under its rule of not taking data from commercial CAD; turning them on is the owner's decision. Meanwhile: export to STEP or IGES from those apps. It does read STEP, IGES and Rhino `.3dm`.
- [x] Import meshes and STEP: `file.insert_mesh`, `file.insert_step`
- [ ] Cloud sync (the app's own, iCloud Drive)
- [ ] Share links (the app's own). Today, files are shared with the share sheet.
- [~] Augmented reality: partial. It exports USDZ, which opens in Quick Look with AR; there is no AR inside the app.

## Requested usability improvements (outside the initial list)

- [x] Left bar with icons only and submenus to the right, with the name beside each icon; every button responds across its whole square and nothing is repeated
- [x] Tooltips when the Pencil hovers or on a long press, and names to the right of the bar that can be shown or hidden. No overflow or flicker in the submenus.
- [x] Element list: multiple selection of bodies and operations on all of them
- [x] Independent visibility per body
- [x] Patterns: *Separación* (spacing) and *Total* clearly defined; circular pattern with a draggable centre point, axis/direction arrows, angle by calculator or rings, quantity (3× by default) and *Uniforme* / *Girado* (uniform / rotated) orientation; linear pattern with direction and quantity in its bar, distance by calculator (for bodies, also by dragging the orange arrow) and an optional second direction
- [x] Move and rotate manipulator for bodies, sketches and curves, with a pivot, *Copia* and the calculator
- [x] Text with the iPad's system fonts
- [x] Menus without *próximamente* on what already works: *Renombrar*, *Mover boceto*, *Copiar boceto*, *Desfase*, *Simetría de boceto*, *Aislar*
