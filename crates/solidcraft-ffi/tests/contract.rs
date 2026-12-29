//! What the iPad app relies on from the engine's replies and from the bridge, checked so an
//! upstream change that breaks it fails here and not on the iPad.

use serde_json::{Value, json};
use solidcraft_ffi::CraftEngine;

const SVG: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" width="40mm" height="20mm" viewBox="0 0 40 20"><rect x="0" y="0" width="40" height="20"/><circle cx="10" cy="10" r="4"/><ellipse cx="30" cy="10" rx="6" ry="3"/><path d="M0 0 C 10 30, 30 -10, 40 0"/></svg>"#;

fn run(e: &CraftEngine, command: &str, params: Value) -> Value {
    let text = e.execute(command.into(), params.to_string()).unwrap_or_else(|err| panic!("{command}: {err}"));
    serde_json::from_str(&text).unwrap()
}

/// A 10 mm cube with a corner at the origin, as one body.
fn cube(e: &CraftEngine) -> String {
    run(e, "sketch.create", json!({"plane": "XY"}));
    run(e, "sketch.line", json!({"points": [[0, 0], [10, 0], [10, 10], [0, 10]], "closed": true}));
    let sketch = run(e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(e, "solid.extrude", json!({"sketch": sketch, "distance": 10}));
    let meshes = e.display_meshes().unwrap();
    assert_eq!(meshes.len(), 1);
    meshes[0].name.clone()
}

#[test]
fn svg_insert_names_its_sketch_and_curves() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let r = run(&e, "sketch.insert_svg", json!({"text": SVG, "plane": "XY", "align": "center", "at": [0, 0]}));
    let sketch = r["created_sketch"].as_u64().expect("a new sketch is named in created_sketch");
    let curves: Vec<&str> = r["created"]["curves"].as_array().expect("created.curves").iter().filter_map(Value::as_str).collect();
    assert_eq!(curves.len(), 7, "rectangle, circle, ellipse and spline: {curves:?}");
    run(&e, "sketch.finish", json!({}));

    // Every curve comes back sampled, free-form ones too.
    let lines = e.sketch_curves(sketch).unwrap();
    assert_eq!(lines.len(), 7);
    for id in &curves {
        let line = lines.iter().find(|l| l.id == *id).unwrap_or_else(|| panic!("{id} sampled"));
        assert!(line.points.len() >= 4, "{id} has at least two points");
    }
    assert!(lines.iter().all(|l| !l.construction));
}

#[test]
fn undo_depth_counts_what_really_happened() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let d = e.undo_depth();
    run(&e, "sketch.insert_svg", json!({"text": SVG, "plane": "XY"}));
    run(&e, "sketch.finish", json!({}));
    assert_eq!(e.undo_depth() - d, 1, "an SVG into a new sketch is one step, finish included");

    let d = e.undo_depth();
    assert!(e.execute("sketch.insert_svg".into(), json!({"text": "<svg></svg>", "plane": "XZ"}).to_string()).is_err());
    assert_eq!(e.undo_depth(), d, "a failed command leaves no step");

    run(&e, "sketch.create", json!({"plane": "XZ"}));
    run(&e, "sketch.cancel", json!({}));
    assert_eq!(e.undo_depth() - d, 2, "create then cancel leaves two steps behind");
    e.undo().unwrap();
    e.undo().unwrap();
    assert_eq!(e.undo_depth(), d, "undo takes them back off");

    // Undo is how the app takes a half-made sketch back: to the depth it started at.
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0]]}));
    while e.undo_depth() > d {
        e.undo().unwrap();
    }
    assert!(e.execute("sketch.inspect".into(), "{}".into()).is_err(), "no sketch left open");
    assert_eq!(e.timeline().unwrap().len(), 1, "only the SVG's sketch");
}

#[test]
fn pattern_count_includes_the_original() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "solid.pattern.rectangular", json!({"bodies": [body], "dir1": [1, 0, 0], "count1": 3, "spacing1": 20}));
    assert_eq!(e.display_meshes().unwrap().len(), 3, "count1 3 = the original and 2 copies");

    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "solid.pattern.circular", json!({"bodies": [body], "axis": "Z", "count": 3, "angle": "360 deg"}));
    assert_eq!(e.display_meshes().unwrap().len(), 3, "count 3 = the original and 2 copies");
}

#[test]
fn fillet_and_shell_take_the_body() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    assert!(!e.display_meshes().unwrap()[0].is_mesh, "an extrude is a B-rep body");
    run(&e, "solid.fillet", json!({"edges": [[5, 0, 0]], "radius": 1, "body": body}));
    run(&e, "solid.chamfer", json!({"edges": [[5, 10, 10]], "distance": 1, "body": body}));
    run(&e, "solid.shell", json!({"faces": [], "thickness": 1, "body": body}));
    assert_eq!(e.display_meshes().unwrap().len(), 1);
}

#[test]
fn coincident_takes_two_lines_and_two_rounds() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0]]}));
    run(&e, "sketch.line", json!({"points": [[0, 5], [10, 5]]}));
    run(&e, "sketch.circle.center", json!({"center": [30, 0], "diameter": 4}));
    run(&e, "sketch.circle.center", json!({"center": [40, 0], "diameter": 4}));
    let inspect = run(&e, "sketch.inspect", json!({}));
    let curves: Vec<&str> = inspect["curves"].as_array().unwrap().iter().filter_map(|c| c["id"].as_str()).collect();
    let lines: Vec<&str> = inspect["curves"].as_array().unwrap().iter().filter(|c| c["type"] == "line").filter_map(|c| c["id"].as_str()).collect();
    let rounds: Vec<&str> = inspect["curves"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|c| c["type"] == "circle" || c["type"] == "arc")
        .filter_map(|c| c["id"].as_str())
        .collect();
    assert!(curves.len() >= 4, "{curves:?}");
    // The engine turns two coincident lines into Collinear; two rounds into concentric + equal.
    run(&e, "sketch.constraint.coincident", json!({"a": lines[0], "b": lines[1]}));
    run(&e, "sketch.constraint.coincident", json!({"a": rounds[0], "b": rounds[1]}));
    let after = run(&e, "sketch.inspect", json!({}));
    let kinds: Vec<&str> = after["constraints"].as_array().unwrap().iter().filter_map(|c| c["type"].as_str()).collect();
    assert!(kinds.iter().any(|k| k.contains("collinear") || *k == "coincident"), "{kinds:?}");
    assert!(kinds.iter().any(|k| k.contains("concentric")), "{kinds:?}");
}

#[test]
fn a_whole_sketch_edit_undoes_to_where_it_started() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let d = e.undo_depth();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [40, 0]], "closed": false}));
    let dim = run(&e, "sketch.dimension", json!({"entities": ["l1"], "type": "length"}));
    let param = dim["param"].as_str().expect("the dimension names a parameter");
    run(&e, "parameters.change", json!({"name": param, "expression": "20 mm"}));
    assert!(e.undo_depth() > d);
    while e.undo_depth() > d {
        e.undo().unwrap();
    }
    assert!(e.timeline().unwrap().is_empty(), "undo takes the whole sketch back");
    assert!(e.execute("sketch.inspect".into(), "{}".into()).is_err(), "no sketch stays open");
}

#[test]
fn svg_into_an_open_sketch_is_one_undo_step() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0]]}));
    let d = e.undo_depth();
    let open = run(&e, "sketch.inspect", json!({}));
    let id = open["id"].as_u64().unwrap();
    let before = open["curves"].as_array().unwrap().len();
    let r = run(&e, "sketch.insert_svg", json!({"text": SVG, "align": "center", "at": [0, 0]}));
    assert!(r["created_sketch"].is_null(), "it went into the open sketch");
    run(&e, "sketch.finish", json!({}));
    assert_eq!(e.undo_depth() - d, 1, "an SVG into an open sketch is one step, finish included");
    let after = e.sketch_curves(id).unwrap();
    assert!(after.len() > before);
    e.undo().unwrap();
    assert_eq!(e.undo_depth(), d);
}

#[test]
fn display_fingerprint_skips_unchanged_bodies() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let empty = e.display_fingerprint().unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0], [10, 10], [0, 10]], "closed": true}));
    assert_eq!(e.display_fingerprint().unwrap(), empty, "a sketch alone draws no body");
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "solid.extrude", json!({"sketch": sketch, "distance": 10}));
    let with_body = e.display_fingerprint().unwrap();
    assert_ne!(with_body, empty, "extruding adds a body");
    // An unrelated new sketch does not change the body: the fingerprint stays put.
    run(&e, "sketch.create", json!({"plane": "XZ"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [5, 0]]}));
    run(&e, "sketch.finish", json!({}));
    assert_eq!(e.display_fingerprint().unwrap(), with_body, "another sketch leaves the body untouched");
    let body = e.display_meshes().unwrap()[0].name.clone();
    let timeline = e.timeline().unwrap();
    let sk = timeline.iter().find(|f| f.kind == "Sketch").unwrap().id;
    run(&e, "sketch.edit", json!({"sketch": sk}));
    let line = run(&e, "sketch.inspect", json!({}))["curves"][0]["id"].as_str().unwrap().to_string();
    run(&e, "sketch.move", json!({"entities": [line], "translate": [2, 0]}));
    run(&e, "sketch.finish", json!({}));
    assert_ne!(e.display_fingerprint().unwrap(), with_body, "a sketch edit that rebuilds the body changes it");
    let _ = body;
}

#[test]
fn display_fingerprint_tracks_geometry_placement_and_undo() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0], [10, 10], [0, 10]], "closed": true}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "solid.extrude", json!({"sketch": sketch, "distance": 10}));
    let body = e.display_meshes().unwrap()[0].name.clone();
    let original = e.display_fingerprint().unwrap();

    // The same geometry in another place must not be mistaken for unchanged.
    run(&e, "solid.move", json!({"bodies": [body.clone()], "translate": [0, 0, 5]}));
    assert_ne!(e.display_fingerprint().unwrap(), original, "moving a body changes the fingerprint");

    // Undo returns to the same evaluated geometry, so the fingerprint is stable again.
    e.undo().unwrap();
    assert_eq!(e.display_fingerprint().unwrap(), original, "undo restores the geometry key");

    // A colour change is visible too, with identical triangles.
    run(&e, "appearance.assign", json!({"bodies": [body], "color": [0.9, 0.2, 0.2]}));
    assert_ne!(e.display_fingerprint().unwrap(), original, "colour changes the fingerprint");
}

#[test]
fn display_meshes_delta_returns_only_what_changed() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0], [10, 10], [0, 10]], "closed": true}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "solid.extrude", json!({"sketch": sketch, "distance": 10}));
    let body = e.display_meshes().unwrap()[0].name.clone();
    let start: std::collections::HashMap<String, u64> = e.display_meshes().unwrap().into_iter().map(|m| (m.name.clone(), m.fingerprint)).collect();
    let known = serde_json::to_string(&start).unwrap();

    let same = e.display_meshes_delta(known.clone()).unwrap();
    assert!(same.upserts.is_empty() && same.removed.is_empty(), "nothing changed");
    assert_eq!(same.order, vec![body.clone()]);

    run(&e, "solid.move", json!({"bodies": [body.clone()], "translate": [0, 0, 5]}));
    let moved = e.display_meshes_delta(known).unwrap();
    assert_eq!(moved.upserts.len(), 1, "only the moved body crosses the bridge");
    assert_eq!(moved.upserts[0].name, body);
    let b = &moved.upserts[0];
    assert!(b.bounds_min.len() == 3 && b.bounds_max.len() == 3 && b.bounds_max[2] > b.bounds_min[2]);

    run(&e, "solid.remove", json!({"bodies": [body]}));
    let known2 = serde_json::to_string(&std::collections::HashMap::<String, u64>::from([(b.name.clone(), b.fingerprint)])).unwrap();
    let deleted = e.display_meshes_delta(known2).unwrap();
    assert!(deleted.upserts.is_empty());
    assert_eq!(deleted.removed, vec![b.name.clone()]);
    assert!(deleted.order.is_empty());
}

#[test]
fn mesh_bodies_survive_convert_and_undo() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    // A tiny closed ASCII STL tetrahedron: enough for file.insert_mesh as a mesh body.
    let stl = "solid tetra\n\
facet normal 0 0 -1\nouter loop\nvertex 0 0 0\nvertex 0 10 0\nvertex 10 0 0\nendloop\nendfacet\n\
facet normal 0 -1 0\nouter loop\nvertex 0 0 0\nvertex 10 0 0\nvertex 0 0 10\nendloop\nendfacet\n\
facet normal -1 0 0\nouter loop\nvertex 0 0 0\nvertex 0 0 10\nvertex 0 10 0\nendloop\nendfacet\n\
facet normal 1 1 1\nouter loop\nvertex 10 0 0\nvertex 0 10 0\nvertex 0 0 10\nendloop\nendfacet\n\
endsolid tetra\n";
    let path = std::env::temp_dir().join(format!("craftpad-test-{}.stl", std::process::id()));
    std::fs::write(&path, stl).unwrap();
    run(&e, "file.insert_mesh", json!({"path": path.to_string_lossy()}));
    let _ = std::fs::remove_file(&path);
    let meshes = e.display_meshes().unwrap();
    assert_eq!(meshes.len(), 1);
    let body = meshes[0].name.clone();
    assert!(meshes[0].is_mesh);
    assert_eq!(e.mesh_bodies().unwrap(), vec![body.clone()]);
    run(&e, "mesh.convert", json!({"body": body, "repair": true}));
    assert!(e.mesh_bodies().unwrap().is_empty(), "the converted body is no longer a mesh");
    e.undo().unwrap();
    assert_eq!(e.mesh_bodies().unwrap(), vec![body], "undo brings the mesh body back");
}

/// Sketch fillets and chamfers work on a closed sketch named by id (the app keeps no edit
/// session open), on several corners at once, each one undo step.
#[test]
fn sketch_corners_round_and_cut_by_sketch_id() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [20, 0], [20, 10], [0, 10]], "closed": true}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let curves = info["curves"].as_array().unwrap();
    // The corner shared by the first two lines.
    let corner = curves[0]["end"].as_str().unwrap().to_string();
    let other = curves[2]["end"].as_str().unwrap().to_string();
    let d0 = e.undo_depth();
    run(&e, "sketch.fillet", json!({"sketch": sketch, "points": [corner], "radius": 2}));
    assert_eq!(e.undo_depth() - d0, 1, "a fillet is one undo step");
    let d1 = e.undo_depth();
    run(&e, "sketch.chamfer.equal_distance", json!({"sketch": sketch, "points": [other], "distance": 1.5}));
    assert_eq!(e.undo_depth() - d1, 1);
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let kinds: Vec<&str> = info["curves"].as_array().unwrap().iter().filter_map(|c| c["type"].as_str()).collect();
    assert!(kinds.contains(&"arc"), "the fillet made an arc: {kinds:?}");
    assert_eq!(kinds.len(), 6, "4 lines, an arc and a chamfer line: {kinds:?}");
}

/// Projecting a model edge into a sketch named by id gives linked curves.
#[test]
fn sketch_project_takes_a_model_edge_by_sketch_id() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "sketch.create", json!({"plane": "XY", "offset": 20}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let d0 = e.undo_depth();
    let r = run(&e, "sketch.project", json!({"sketch": sketch, "refs": [{"edge": [5, 0, 10], "body": body}]}));
    assert!(e.undo_depth() > d0, "{r}");
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let curves = info["curves"].as_array().unwrap();
    assert_eq!(curves.len(), 1, "{info}");
    assert!(!curves[0]["link"].is_null(), "a projected curve is linked: {}", curves[0]);
    // A face gives its edge loop.
    run(&e, "sketch.project", json!({"sketch": sketch, "refs": [{"face": [5, 5, 10], "body": body}]}));
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    assert!(info["curves"].as_array().unwrap().len() >= 4, "{info}");
}

/// What the sketch analysis tools take and give: a bridge between two ends named by point id,
/// open and untied ends, curvature combs in world space, and a section of the model.
#[test]
fn sketch_bridge_ends_combs_and_section_by_sketch_id() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "sketch.create", json!({"plane": "XY", "offset": 5}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "sketch.line", json!({"sketch": sketch, "points": [[20, 0], [30, 0]]}));
    run(&e, "sketch.line", json!({"sketch": sketch, "points": [[40, 10], [40, 20]]}));
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let curves = info["curves"].as_array().unwrap();
    let a = curves[0]["end"].as_str().unwrap().to_string();
    let b = curves[1]["start"].as_str().unwrap().to_string();

    // Two loose lines: four open ends, at sketch coordinates.
    let ends = run(&e, "sketch.loose_ends", json!({"sketch": sketch}));
    assert_eq!(ends["open"].as_array().unwrap().len(), 4, "{ends}");
    assert!(ends["open"][0]["at"].is_array(), "{ends}");

    let d0 = e.undo_depth();
    let r = run(&e, "sketch.blend_curve", json!({"sketch": sketch, "a": a, "b": b, "continuity": "g2"}));
    assert_eq!(e.undo_depth() - d0, 1, "a bridge is one undo step: {r}");
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let bridge = info["curves"].as_array().unwrap().last().unwrap().clone();
    assert_ne!(bridge["type"], "line", "{bridge}");
    // Bridged: two open ends left.
    let ends = run(&e, "sketch.loose_ends", json!({"sketch": sketch}));
    assert_eq!(ends["open"].as_array().unwrap().len(), 2, "{ends}");

    let id = bridge["id"].as_str().unwrap();
    let combs = run(&e, "inspect.curvature_comb", json!({"sketch": sketch, "curves": [id]}));
    let teeth = combs["combs"][0]["teeth"].as_array().unwrap();
    assert!(teeth.len() >= 10, "{combs}");
    assert_eq!(teeth[0][0].as_array().unwrap().len(), 3, "teeth are world points");
    run(&e, "inspect.curvature_comb", json!({"clear": true}));

    // A line drawn from another's end is joined to it (nothing left untied), and tying works
    // on a sketch named by id.
    run(&e, "sketch.line", json!({"sketch": sketch, "points": [[40, 20], [50, 20]]}));
    let ends = run(&e, "sketch.loose_ends", json!({"sketch": sketch}));
    assert!(ends["untied"].as_array().unwrap().is_empty(), "{ends}");
    run(&e, "sketch.loose_ends.tie", json!({"sketch": sketch}));

    // The cube cut by the sketch plane: its square section. Only in the sketch being edited.
    let d1 = e.undo_depth();
    run(&e, "sketch.edit", json!({"sketch": sketch}));
    run(&e, "sketch.intersect", json!({"refs": [{"body": body}]}));
    run(&e, "sketch.finish", json!({}));
    assert!(e.undo_depth() > d1);
    let info = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    assert_eq!(info["curves"].as_array().unwrap().len(), 8, "4 + the section's 4: {info}");
}

/// Primitives (Insertar ▸ Primitivas): each is one undo step, placed where the app asks, and a
/// cylinder on a body's face joins it when the app says so.
#[test]
fn primitives_place_size_and_join() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let r = run(&e, "solid.box", json!({"length": 20, "width": 10, "height": 5, "center": [0, 0, 2.5], "operation": "new"}));
    assert_eq!(r["created_bodies"], json!(["Body1"]));
    assert_eq!(e.undo_depth(), 1);
    // On the box's top, along its normal, joined into it.
    let r = run(
        &e,
        "solid.cylinder",
        json!({"radius": 3, "height": 8, "base": [0, 0, 5], "axis": [0, 0, 1], "operation": "join", "targets": ["Body1"]}),
    );
    assert_eq!(r["changed_bodies"], json!(["Body1"]));
    let r = run(
        &e,
        "solid.cone",
        json!({"radius": 4, "top_radius": 1, "height": 6, "base": [30, 0, 0], "axis": [1, 0, 0], "operation": "new"}),
    );
    assert_eq!(r["created_bodies"].as_array().unwrap().len(), 1);
    run(&e, "solid.sphere", json!({"radius": 4, "center": [0, 30, 4], "operation": "new"}));
    run(&e, "solid.torus", json!({"major": 6, "minor": 2, "center": [0, -30, 2], "operation": "new"}));
    assert_eq!(e.display_meshes().unwrap().len(), 4);
    assert_eq!(e.undo_depth(), 5);
    // The previews the tool panel draws come back without changing anything.
    let meshes = e
        .preview_meshes("solid.box".into(), json!({"length": 4, "width": 4, "height": 4, "center": [50, 0, 2], "operation": "new"}).to_string())
        .unwrap();
    assert_eq!(meshes.len(), 5);
    assert_eq!(e.undo_depth(), 5);
}

/// Construction planes, axes and points (Construir): the app gives the references it tapped to
/// `construct.plane|axis|point`, which picks the method; the bridge hands back where they are,
/// before (preview) and after.
#[test]
fn construction_geometry_from_refs() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "solid.box", json!({"length": 20, "width": 10, "height": 5, "operation": "new"}));
    // Offset from the top face.
    let preview = e
        .preview_construction("construct.plane".into(), json!({"refs": [{"face": [10, 5, 5]}], "with": {"offset": 3}}).to_string())
        .unwrap();
    assert_eq!(preview.len(), 1);
    assert_eq!(preview[0].kind, "plane");
    assert!((preview[0].origin[2] - 8.0).abs() < 1e-4, "{:?}", preview[0].origin);
    assert_eq!(e.undo_depth(), 1, "a preview changes nothing");
    let r = run(&e, "construct.plane", json!({"refs": [{"face": [10, 5, 5]}], "with": {"offset": 3}}));
    assert_eq!(r["method"], "construct.plane.offset");
    // An origin plane, offset; two opposite faces: the plane between them.
    assert_eq!(run(&e, "construct.plane", json!({"refs": ["XY"], "with": {"offset": 7}}))["method"], "construct.plane.offset");
    assert_eq!(
        run(&e, "construct.plane", json!({"refs": [{"face": [0, 5, 2.5]}, {"face": [20, 5, 2.5]}]}))["method"],
        "construct.plane.midplane"
    );
    // At an angle about an edge.
    assert_eq!(
        run(&e, "construct.plane", json!({"refs": [{"edge": [10, 0, 5]}], "with": {"angle": "30deg"}}))["method"],
        "construct.plane.at_angle"
    );
    assert_eq!(
        run(&e, "construct.plane", json!({"refs": ["XY", {"edge": [10, 0, 5]}], "with": {"angle": "30deg"}}))["method"],
        "construct.plane.at_angle"
    );
    // An axis along an edge, one through two corners; points on an edge and at a corner.
    run(&e, "construct.axis", json!({"refs": [{"edge": [10, 0, 0]}]}));
    run(&e, "construct.axis", json!({"refs": [{"vertex": [0, 0, 0]}, {"vertex": [20, 10, 5]}]}));
    run(&e, "construct.point", json!({"refs": [{"edge": [10, 0, 0]}], "with": {"t": 0.25}}));
    run(&e, "construct.point", json!({"refs": [{"vertex": [20, 10, 5]}]}));
    let items = e.construction_geometry().unwrap();
    let kinds: Vec<&str> = items.iter().map(|i| i.kind.as_str()).collect();
    assert_eq!(kinds.iter().filter(|k| **k == "plane").count(), 5, "{kinds:?}");
    assert_eq!(kinds.iter().filter(|k| **k == "axis").count(), 2);
    assert_eq!(kinds.iter().filter(|k| **k == "point").count(), 2);
    let along = items.iter().find(|i| i.kind == "axis").unwrap();
    assert!(
        (along.dir_x[0].abs() - 1.0).abs() < 1e-4 && along.origin[1].abs() < 1e-4 && along.origin[2].abs() < 1e-4,
        "the axis runs along the edge: {along:?}"
    );
    let quarter = items.iter().find(|i| i.kind == "point").unwrap();
    assert!((quarter.origin[0] - 5.0).abs() < 1e-3 || (quarter.origin[0] - 15.0).abs() < 1e-3, "{quarter:?}");
    // A sketch goes on a construction plane by its name; hiding one is reported.
    let plane = items.iter().find(|i| i.kind == "plane").unwrap().name.clone();
    run(&e, "sketch.create", json!({"plane": plane}));
    run(&e, "sketch.cancel", json!({}));
    run(&e, "browser.visibility", json!({"items": [plane.clone()], "visible": false}));
    assert!(!e.construction_geometry().unwrap().iter().find(|i| i.name == plane).unwrap().visible);
}

/// Barrido: a profile region (sketch and its region index) or a planar face, swept along
/// curves of one or several sketches ({sketch, curve}) or a chain of a body's edges, with
/// orientation, twist and end scale. One undo step; the preview changes nothing.
#[test]
fn sweep_takes_regions_or_faces_along_curves_or_edges() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XZ"}));
    run(&e, "sketch.line", json!({"points": [[-2, -2], [2, -2], [2, 2], [-2, 2]], "closed": true}));
    let profile = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [0, 30], [15, 45]]}));
    let path = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let curves: Vec<String> = run(&e, "sketch.inspect", json!({"sketch": path}))["curves"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["id"].as_str().unwrap().to_string())
        .collect();
    assert_eq!(curves.len(), 2);
    let entries: Vec<Value> = curves.iter().map(|c| json!({"sketch": path, "curve": c})).collect();
    let params = json!({"sketch": profile, "profiles": [0], "path_sketch": path, "path": entries,
                        "orientation": "perpendicular", "twist": "45deg", "scale": 0.5, "operation": "new"});
    let d0 = e.undo_depth();
    assert_eq!(e.preview_meshes("solid.sweep".into(), params.to_string()).unwrap().len(), 1);
    assert_eq!(e.undo_depth(), d0, "a preview changes nothing");
    let r = run(&e, "solid.sweep", params);
    assert_eq!(r["created_bodies"].as_array().unwrap().len(), 1, "{r}");
    assert_eq!(e.undo_depth() - d0, 1, "one undo step");
    // A box's top face swept up a construction-free edge path: its own vertical edge.
    let body = run(&e, "solid.box", json!({"length": 10, "width": 10, "height": 10, "corner": [40, 0, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    run(&e, "sketch.create", json!({"plane": "XZ"}));
    run(&e, "sketch.line", json!({"points": [[45, 10], [45, 25]]}));
    let up = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let up_curve = run(&e, "sketch.inspect", json!({"sketch": up}))["curves"][0]["id"].as_str().unwrap().to_string();
    let r = run(
        &e,
        "solid.sweep",
        json!({"face": [45, 5, 10], "face_body": body, "path_sketch": up, "path": [{"sketch": up, "curve": up_curve}],
                                         "operation": "join", "targets": [body]}),
    );
    assert_eq!(r["changed_bodies"], json!([body]), "{r}");
    // Along a chain of a body's edges.
    let pipe = run(&e, "solid.box", json!({"length": 20, "width": 20, "height": 20, "corner": [0, 60, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    run(&e, "sketch.create", json!({"plane": "XZ", "offset": -60}));
    run(&e, "sketch.circle.center", json!({"center": [0, 0], "diameter": 2}));
    let ring = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let r = run(&e, "solid.sweep", json!({"sketch": ring, "path_body": pipe, "path_edges": [[0, 70, 0]], "operation": "new"}));
    assert_eq!(r["created_bodies"].as_array().unwrap().len(), 1, "{r}");
}

/// Recubrir: 2… sections in order, each a sketch region or a planar face; one undo step.
#[test]
fn loft_takes_regions_and_faces_in_order() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[-5, -5], [5, -5], [5, 5], [-5, 5]], "closed": true}));
    let a = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    run(&e, "sketch.create", json!({"plane": "XY", "offset": 20}));
    run(&e, "sketch.circle.center", json!({"center": [0, 0], "diameter": 6}));
    let b = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let params = json!({"sections": [{"sketch": a, "profiles": [0]}, {"sketch": b, "profiles": [0]}], "operation": "new"});
    let d0 = e.undo_depth();
    assert_eq!(e.preview_meshes("solid.loft".into(), params.to_string()).unwrap().len(), 1);
    let r = run(&e, "solid.loft", params);
    assert_eq!(r["created_bodies"].as_array().unwrap().len(), 1, "{r}");
    assert_eq!(e.undo_depth() - d0, 1);
    // From a box's top face to a circle above it, joined.
    let body = run(&e, "solid.box", json!({"length": 10, "width": 10, "height": 10, "corner": [40, -5, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    run(&e, "sketch.create", json!({"plane": "XY", "offset": 25}));
    run(&e, "sketch.circle.center", json!({"center": [45, 0], "diameter": 4}));
    let c = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let r = run(
        &e,
        "solid.loft",
        json!({"sections": [{"face": [45, 0, 10], "body": body}, {"sketch": c, "profiles": [0]}],
                                       "operation": "join", "targets": [body]}),
    );
    assert_eq!(r["changed_bodies"], json!([body]), "{r}");
}

/// The elements list: every body in model order with its visibility, so hiding one keeps every
/// row where it was and touches no other body; hidden bodies are still listed.
#[test]
fn body_list_keeps_order_and_hides_one_body() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    for x in [0, 20, 40] {
        run(&e, "solid.box", json!({"length": 5, "width": 5, "height": 5, "corner": [x, 0, 0], "operation": "new"}));
    }
    let list = |e: &CraftEngine| e.body_list().unwrap().into_iter().map(|b| (b.name, b.visible)).collect::<Vec<_>>();
    let names: Vec<String> = list(&e).into_iter().map(|b| b.0).collect();
    assert_eq!(names.len(), 3);
    run(&e, "browser.visibility", json!({"items": [names[1]], "visible": false}));
    assert_eq!(list(&e), vec![(names[0].clone(), true), (names[1].clone(), false), (names[2].clone(), true)]);
    assert_eq!(e.display_meshes().unwrap().len(), 2);
    run(&e, "browser.visibility", json!({"items": [names[1]], "visible": true}));
    assert!(list(&e).iter().all(|b| b.1));
}

/// Dividir cuerpo y cara, reemplazar cara y desfase de arista, as the app sends them: the
/// splitting tool a plane, a face of a body or a sketch; the offset of an edge a 3D curve in a
/// sketch of its own (three commands, one undo step as the app runs them).
#[test]
fn split_replace_and_edge_offset() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    let d0 = e.undo_depth();
    // A body split by a plane: two bodies, one undo step; previewed first.
    let params = json!({"body": body, "plane": {"origin": [5, 5, 5], "normal": [1, 0, 0]}});
    assert_eq!(e.preview_meshes("solid.split_body".into(), params.to_string()).unwrap().len(), 2);
    assert_eq!(e.undo_depth(), d0);
    let r = run(&e, "solid.split_body", params);
    assert_eq!(r["bodies"].as_array().map(|a| a.len()), Some(2), "{r}");
    assert_eq!(e.undo_depth() - d0, 1);
    run(&e, "edit.undo", json!({}));
    // By a face of another body, and by a sketch line.
    let other = run(&e, "solid.box", json!({"length": 4, "width": 20, "height": 20, "corner": [3, -5, -5], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    run(&e, "solid.split_body", json!({"body": body, "tool": {"body": other, "point": [3, 5, 5]}}));
    run(&e, "edit.undo", json!({}));
    run(&e, "sketch.create", json!({"plane": "XY", "offset": 10}));
    run(&e, "sketch.line", json!({"points": [[-5, 2], [15, 8]]}));
    let cut = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let line = run(&e, "sketch.inspect", json!({"sketch": cut}))["curves"][0]["id"].as_str().unwrap().to_string();
    run(&e, "solid.split_body", json!({"body": body, "sketch": cut, "curves": [line]}));
    run(&e, "edit.undo", json!({}));
    // Faces split by a plane and by a sketch, on their body.
    let r = run(
        &e,
        "solid.split_face",
        json!({"faces": [[5, 5, 10]], "body": body, "plane": {"origin": [5, 5, 5], "normal": [1, 0, 0]}}),
    );
    assert!(r.is_object(), "{r}");
    run(&e, "solid.split_face", json!({"faces": [[2, 2, 10]], "body": body, "sketch": cut}));
    // A side face replaced by an offset plane, and the bottom by another body's bottom face.
    let r = run(
        &e,
        "solid.replace_face",
        json!({"faces": [[10, 5, 5]], "body": body, "target": {"origin": [14, 0, 0], "normal": [1, 0, 0]}}),
    );
    assert_eq!(r["changed_bodies"], json!([body]), "{r}");
    run(&e, "solid.replace_face", json!({"faces": [[5, 5, 0]], "body": body, "target_face": [5, 0, -5]}));
    // An edge's offset on its face: in a sketch of its own.
    let d1 = e.undo_depth();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    let r = run(
        &e,
        "surface.offset_curve",
        json!({"face": [5, 5, -5], "body": body, "from": {"edge": [5, 0, -5], "body": body}, "distance": 2}),
    );
    assert!(r.is_object(), "{r}");
    let made = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    assert!(e.undo_depth() > d1);
    let info = run(&e, "sketch.inspect", json!({"sketch": made}));
    assert!(info.to_string().contains("curve"), "{info}");
}

/// Alinear, desmoldeo, agujero y rosca, as the app sends them: a face of the body that moves
/// onto a face of another; faces drafted about a plane; a hole at a point on a face (plain, or
/// tapped); a thread on a round face, modelled.
#[test]
fn align_draft_hole_and_thread() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    let other = run(&e, "solid.box", json!({"length": 10, "width": 10, "height": 10, "corner": [30, 0, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    // Alinear: the other box's left face onto the cube's right face.
    let params = json!({"bodies": [other], "from_face": [30, 5, 5], "to_face": [10, 5, 5]});
    assert!(!e.preview_meshes("solid.align".into(), params.to_string()).unwrap().is_empty());
    let d0 = e.undo_depth();
    let r = run(&e, "solid.align", params);
    assert!(r.is_object(), "{r}");
    assert_eq!(e.undo_depth() - d0, 1);
    run(&e, "edit.undo", json!({}));
    run(&e, "solid.align", json!({"bodies": [other], "from_face": [30, 5, 5], "to_face": [10, 5, 5], "flip": true}));
    run(&e, "edit.undo", json!({}));
    // Desmoldeo: two side faces, 5°, about the ground and about a face's plane.
    let r = run(&e, "solid.draft", json!({"faces": [[0, 5, 5], [10, 5, 5]], "body": body, "angle": "5deg", "neutral": "XY"}));
    assert_eq!(r["changed_bodies"], json!([body]), "{r}");
    run(&e, "edit.undo", json!({}));
    run(
        &e,
        "solid.draft",
        json!({"faces": [[5, 0, 5]], "body": body, "angle": "3deg", "neutral": {"origin": [0, 0, 10], "normal": [0, 0, 1]}}),
    );
    // Agujero: plain through, blind, and tapped M4.
    let r = run(&e, "solid.hole", json!({"position": [5, 5, 10], "diameter": 3, "targets": [body]}));
    assert!(r.is_object(), "{r}");
    run(&e, "edit.undo", json!({}));
    run(&e, "solid.hole", json!({"position": [5, 5, 10], "diameter": 3, "depth": 4, "targets": [body]}));
    run(&e, "edit.undo", json!({}));
    run(&e, "solid.hole", json!({"position": [5, 5, 10], "thread": "M4", "depth": 6, "targets": [body]}));
    // Rosca: a cylinder, its round face, sized automatically and modelled.
    let cyl = run(&e, "solid.cylinder", json!({"radius": 4, "height": 12, "base": [60, 0, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    let r = run(&e, "solid.thread", json!({"faces": [{"body": cyl, "point": [64, 0, 6]}], "modeled": true}));
    assert!(r.is_object(), "{r}");
    let r = run(&e, "model.threads", json!({}));
    assert!(r.to_string().contains("M8"), "{r}");
}

/// Renombrar desde la lista: a body keeps its geometry and visibility under its new name, in
/// one undo step; a sketch is renamed in the history.
#[test]
fn rename_body_and_sketch() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "browser.visibility", json!({"items": [body], "visible": false}));
    let d0 = e.undo_depth();
    run(&e, "body.rename", json!({"body": body, "name": "Soporte"}));
    assert_eq!(e.undo_depth() - d0, 1);
    let list = e.body_list().unwrap();
    assert_eq!(list.len(), 1);
    assert_eq!((list[0].name.as_str(), list[0].visible), ("Soporte", false));
    run(&e, "edit.undo", json!({}));
    assert_eq!(e.body_list().unwrap()[0].name, body);
    let sketch = e.timeline().unwrap().into_iter().find(|i| i.kind == "Sketch").unwrap();
    run(&e, "timeline.rename", json!({"feature": sketch.id, "name": "Perfil"}));
    assert!(e.timeline().unwrap().iter().any(|i| i.id == sketch.id && i.name == "Perfil"));
}

/// Alinear apoyando: the moving body's face comes onto the target face, touching it and centred
/// on it (face_center snaps), in one undo step.
#[test]
fn align_rests_a_face_centred_on_another() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let _cube = cube(&e);
    let cyl = run(&e, "solid.cylinder", json!({"radius": 2, "height": 4, "base": [40, 20, 0], "operation": "new"}))["created_bodies"][0]
        .as_str()
        .unwrap()
        .to_string();
    let d0 = e.undo_depth();
    let r = run(
        &e,
        "solid.align",
        json!({"bodies": [cyl],
        "from": {"snap": "face_center", "at": [41, 20, 0]},
        "to": {"snap": "face_center", "at": [3, 7, 10]}}),
    );
    assert!(r.is_object(), "{r}");
    assert_eq!(e.undo_depth() - d0, 1);
    let c = run(&e, "inspect.center_of_mass", json!({"bodies": [cyl]}));
    println!("{c}");
    let s = c.to_string();
    let nums: Vec<f64> = s.split(|ch: char| !(ch.is_ascii_digit() || ch == '.' || ch == '-')).filter_map(|t| t.parse().ok()).collect();
    assert!(nums.windows(3).any(|w| (w[0] - 5.0).abs() < 1e-3 && (w[1] - 5.0).abs() < 1e-3 && (w[2] - 12.0).abs() < 1e-3), "{c}");
}

/// Mover con el manipulador: each drag is one step; with Copia the original stays and the copy
/// is named in the reply (bodies and sketch curves), so it can be the new pick.
#[test]
fn gizmo_moves_turns_and_copies() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    let d0 = e.undo_depth();
    run(&e, "solid.move", json!({"bodies": [body], "translate": [25, 0, 0]}));
    assert_eq!(e.undo_depth() - d0, 1);
    let c = run(&e, "inspect.center_of_mass", json!({"bodies": [body]}));
    assert!((c["center"][0].as_f64().unwrap() - 30.0).abs() < 1e-6, "{c}");
    run(
        &e,
        "solid.move",
        json!({"bodies": [body], "translate": [0, 0, 0], "angle": "90 deg", "axis": [0, 0, 1], "origin": [30, 5, 5]}),
    );
    let r = run(&e, "solid.move", json!({"bodies": [body], "translate": [0, 20, 0], "copy": true}));
    println!("COPY {r}");
    let copy = r["created_bodies"][0].as_str().expect("copy named").to_string();
    let r2 = run(&e, "solid.move", json!({"bodies": [copy], "translate": [0, 20, 0], "copy": true}));
    assert!(r2["created_bodies"][0].is_string(), "{r2}");
    assert_eq!(e.body_list().unwrap().len(), 3);
    // A sketch's line: moved, turned and copied, the copy named.
    run(&e, "sketch.create", json!({"plane": "XY"}));
    let l = run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0]]}));
    println!("LINE {l}");
    let id = l["curves"][0].as_str().unwrap().to_string();
    run(&e, "sketch.move", json!({"entities": [id], "translate": [5, 0]}));
    run(&e, "sketch.move", json!({"entities": [id], "angle": 90, "center": [10, 0]}));
    let d1 = e.undo_depth();
    let r = run(&e, "sketch.move", json!({"entities": [id], "translate": [0, 5], "copy": true}));
    println!("SKCOPY {r}");
    let made = r["created"]["curves"].as_array().expect("copy's curves");
    assert_eq!(made.len(), 1, "{r}");
    assert_ne!(made[0].as_str().unwrap(), id);
    assert_eq!(e.undo_depth() - d1, 1);
}

/// Mover's «Copia» on a whole sketch: copied and pasted moved, as one undo step, the copy named
/// in the reply so it can be picked; turning it after is one more engine step.
#[test]
fn gizmo_copies_a_whole_sketch() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[30, 0], [40, 0], [40, 5]]}));
    let s = run(&e, "sketch.finish", json!({}))["sketch"].as_u64().unwrap();
    let d0 = e.undo_depth();
    run(&e, "timeline.copy", json!({"features": [s]}));
    assert_eq!(e.undo_depth(), d0, "copy records nothing");
    let p = run(&e, "timeline.paste", json!({"translate": [0, 20, 0]}));
    assert_eq!(e.undo_depth() - d0, 1);
    let id = p["pasted"][0]["id"].as_u64().expect("pasted sketch id");
    assert_ne!(id, s);
    let w = e.sketch_wires(id).unwrap();
    let ys: Vec<f32> = w.iter().flat_map(|l| l.chunks(3).map(|c| c[1])).collect();
    assert!(ys.iter().all(|y| *y >= 19.9), "{ys:?}");
    let r = run(
        &e,
        "sketch.redefine",
        json!({"sketch": id, "plane": {"origin": [0, 0, 0], "x_dir": [0, 1, 0], "y_dir": [-1, 0, 0]}, "flip": false}),
    );
    assert_eq!(r["sketch"].as_u64(), Some(id));
}

/// The iPad names its fonts by file (a family name is looked up only in the folders the app
/// shares): a .ttf file and a .ttc collection both write text, in one undo step each.
#[test]
fn sketch_text_takes_a_font_file() {
    let ttf = concat!(env!("CARGO_MANIFEST_DIR"), "/../../solidcraft/crates/sketch/assets/fonts/liberation-sans/LiberationSans-Regular.ttf");
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    let d0 = e.undo_depth();
    let r = run(&e, "sketch.text", json!({"text": "Hola", "at": [0, 0], "height": 5, "font": ttf}));
    assert!(r.to_string().contains("curves") || r.is_object(), "{r}");
    assert_eq!(e.undo_depth() - d0, 1);
    let bad = e.execute("sketch.text".into(), json!({"text": "x", "at": [0, 0], "height": 5, "font": "Nope Sans"}).to_string());
    assert!(bad.is_err(), "an unknown family is refused");
    // A collection (.ttc) found by family in a shared folder, as the app does on the iPad.
    if let Some(dir) = std::env::var_os("SIM_FONTS_ROOT") {
        // SAFETY: set once, from this test only, before its own family lookups.
        unsafe { std::env::set_var("SOLIDCRAFT_FONT_DIRS", dir) };
        for family in ["Helvetica", "Helvetica Neue", "Avenir Next", "Futura", "Courier New", "Georgia", "Times New Roman"] {
            let r = e.execute("sketch.text".into(), json!({"text": "Ag", "at": [0, 20], "height": 5, "font": family}).to_string());
            assert!(r.is_ok(), "{family}: {r:?}");
            for (b, i) in [(true, false), (false, true)] {
                let r = e.execute(
                    "sketch.text".into(),
                    json!({"text": "Ag", "at": [0, 40], "height": 5, "font": family, "bold": b, "italic": i}).to_string(),
                );
                println!("{family} bold={b} italic={i}: {}", if r.is_ok() { "ok".into() } else { format!("{:?}", r.err()) });
            }
        }
    }
}

/// Editing an operation of the history: its numbers are named inputs (timeline.inspect),
/// a change is one undo step that rebuilds what follows, and the kind of result is set with
/// timeline.edit.
#[test]
fn history_edit_changes_an_operation_and_rebuilds() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    let extrude = e.timeline().unwrap().iter().find(|i| i.kind == "ExtrudeFeature").unwrap().id;
    run(&e, "solid.fillet", json!({"body": body, "edges": [[10, 5, 10]], "radius": 1}));
    let fillet = e.timeline().unwrap().iter().find(|i| i.kind == "FilletFeature").unwrap().id;
    let r = run(&e, "timeline.inspect", json!({"feature": extrude}));
    let input = &r["inputs"][0];
    assert_eq!(input["label"], "Distance", "{r}");
    assert_eq!(r["definition"]["operation"], "new_body");
    let param = input["param"].as_str().unwrap().to_string();
    let d0 = e.undo_depth();
    let c = run(&e, "parameters.change", json!({"name": param, "expression": "25 mm"}));
    assert!(c.is_object());
    assert_eq!(e.undo_depth() - d0, 1);
    let r = run(&e, "timeline.inspect", json!({"feature": extrude}));
    assert_eq!(r["inputs"][0]["expression"], "25 mm");
    // The fillet after it was rebuilt on the taller cube.
    assert!(run(&e, "timeline.inspect", json!({"feature": fillet}))["error"].is_null());
    let (_, max) = bounds(&e);
    assert!((max[2] - 25.0).abs() < 1e-3, "{max:?}");
    // A formula with a variable.
    run(&e, "parameters.change", json!({"name": "alto", "expression": "12 mm"}));
    run(&e, "parameters.change", json!({"name": param, "expression": "alto * 2"}));
    assert!((bounds(&e).1[2] - 24.0).abs() < 1e-3);
    e.execute("edit.undo".into(), "{}".into()).unwrap();
    assert!((bounds(&e).1[2] - 25.0).abs() < 1e-3);
    // The kind of result.
    let d0 = e.undo_depth();
    run(&e, "timeline.edit", json!({"feature": extrude, "set": {"operation": "new_body"}}));
    assert!(e.undo_depth() - d0 <= 1);
}

fn bounds(e: &CraftEngine) -> ([f32; 3], [f32; 3]) {
    let mut lo = [f32::MAX; 3];
    let mut hi = [f32::MIN; 3];
    for m in e.display_meshes().unwrap() {
        for p in m.positions.chunks(3) {
            for k in 0..3 {
                lo[k] = lo[k].min(p[k]);
                hi[k] = hi[k].max(p[k]);
            }
        }
    }
    (lo, hi)
}

/// Folders of the history: made from contiguous features, listed with their features,
/// renamed and removed (the features stay), each one undo step.
#[test]
fn history_folders_group_rename_and_ungroup() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    let body = cube(&e);
    run(&e, "solid.fillet", json!({"body": body, "edges": [[10, 5, 10]], "radius": 1}));
    let ids: Vec<u64> = e.timeline().unwrap().iter().map(|i| i.id).collect();
    let d0 = e.undo_depth();
    let g = run(&e, "timeline.group", json!({"name": "Base", "features": [ids[0], ids[1]]}));
    assert_eq!(e.undo_depth() - d0, 1, "{g}");
    let groups = e.timeline_groups().unwrap();
    assert_eq!(groups.len(), 1);
    assert_eq!(groups[0].name, "Base");
    assert_eq!(groups[0].features, vec![ids[0], ids[1]]);
    let id: Value = groups[0].id.parse::<u64>().map(Value::from).unwrap_or_else(|_| Value::from(groups[0].id.clone()));
    run(&e, "timeline.rename_group", json!({"group": id, "name": "Cubo"}));
    assert_eq!(e.timeline_groups().unwrap()[0].name, "Cubo");
    run(&e, "timeline.suppress", json!({"groups": [id], "suppressed": true}));
    assert!(e.timeline().unwrap().iter().take(2).all(|i| i.suppressed));
    run(&e, "timeline.suppress", json!({"groups": [id], "suppressed": false}));
    run(&e, "timeline.ungroup", json!({"group": id}));
    assert!(e.timeline_groups().unwrap().is_empty());
    assert_eq!(e.timeline().unwrap().len(), ids.len());
    // Not contiguous: refused.
    assert!(e.execute("timeline.group".into(), json!({"features": [ids[0], ids[2]]}).to_string()).is_err());
}

/// User variables: added, used in a feature, renamed (the feature follows), and refused
/// for deletion while used.
#[test]
fn variables_add_use_rename_and_delete() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "parameters.add", json!({"name": "ancho", "expression": "8 mm"}));
    run(&e, "solid.box", json!({"length": "ancho", "width": "ancho * 2", "height": 3}));
    let list = run(&e, "parameters.list", json!({}));
    let user: Vec<&Value> = list["parameters"].as_array().unwrap().iter().filter(|p| p["source"] != "feature").collect();
    assert_eq!(user.len(), 1, "{list}");
    assert_eq!(user[0]["name"], "ancho");
    run(&e, "parameters.rename", json!({"name": "ancho", "new_name": "lado"}));
    run(&e, "parameters.change", json!({"name": "lado", "expression": "10 mm"}));
    let (_, max) = bounds(&e);
    assert!((max[0] - 10.0).abs() < 1e-3 || (max[1] - 20.0).abs() < 1e-3, "{max:?}");
    assert!(e.execute("parameters.delete".into(), json!({"name": "lado"}).to_string()).is_err());
}

/// The Elementos list's bodies: grouped, renamed, ordered and ungrouped through the browser
/// commands, read back with body_browser; isolating one hides the rest until Salir.
#[test]
fn elements_group_order_and_isolate_bodies() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "solid.box", json!({"length": 5, "width": 5, "height": 5}));
    run(&e, "solid.box", json!({"length": 5, "width": 5, "height": 5, "position": [20, 0, 0]}));
    run(&e, "solid.box", json!({"length": 5, "width": 5, "height": 5, "position": [40, 0, 0]}));
    let names: Vec<String> = e.body_list().unwrap().iter().map(|b| b.name.clone()).collect();
    assert_eq!(names.len(), 3, "{names:?}");
    let g = run(&e, "browser.group", json!({"folder": "bodies", "items": [names[0], names[1]], "name": "Pareja"}));
    let tree = e.body_browser().unwrap();
    assert_eq!(tree.groups.len(), 1, "{g}");
    assert_eq!(tree.groups[0].name, "Pareja");
    assert_eq!(tree.groups[0].entries, vec![names[0].clone(), names[1].clone()]);
    let id: Value = tree.groups[0].id.parse::<u64>().map(Value::from).unwrap_or_else(|_| Value::from(tree.groups[0].id.clone()));
    run(&e, "browser.rename_group", json!({"group": id, "name": "Dos"}));
    assert_eq!(e.body_browser().unwrap().groups[0].name, "Dos");
    // The lone body first, then the group.
    run(&e, "browser.order", json!({"folder": "bodies", "order": [names[2], id]}));
    let order = e.body_browser().unwrap().order;
    assert_eq!(order, vec![names[2].clone(), format!("#{}", tree.groups[0].id)]);
    // Inside the group: the second body before the first.
    run(&e, "browser.move", json!({"folder": "bodies", "items": [names[1]], "group": id, "before": names[0]}));
    assert_eq!(e.body_browser().unwrap().groups[0].entries, vec![names[1].clone(), names[0].clone()]);
    run(&e, "browser.ungroup", json!({"group": id}));
    assert!(e.body_browser().unwrap().groups.is_empty());
    // Aislar: only the picked body stays shown; Salir puts the others back.
    run(&e, "browser.visibility", json!({"visible": true, "items": [names[2]], "isolate": true}));
    let shown: Vec<bool> = e.body_list().unwrap().iter().map(|b| b.visible).collect();
    assert_eq!(shown.iter().filter(|v| **v).count(), 1, "{shown:?}");
    run(&e, "browser.unisolate", json!({}));
    assert!(e.body_list().unwrap().iter().all(|b| b.visible));
}

/// Medir: what the app reads from inspect.measure for one item (face, round edge, vertex),
/// a whole body (volume, mass, centre, box), and two items (shortest distance with its ends,
/// deltas, angle, and centre to centre for two circles).
#[test]
fn measure_items_bodies_and_pairs() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "solid.box", json!({"length": 10, "width": 20, "height": 30}));
    let b = e.body_list().unwrap()[0].name.clone();
    let face = run(&e, "inspect.measure", json!({"items": [{"type": "face", "body": b, "point": [5, 10, 30]}]}));
    assert_eq!(face["items"][0]["area_mm2"], 200.0, "{face}");
    assert_eq!(face["items"][0]["planar"], true);
    let edge = run(&e, "inspect.measure", json!({"items": [{"type": "edge", "body": b, "point": [5, 0, 30]}]}));
    assert_eq!(edge["items"][0]["length_mm"], 10.0, "{edge}");
    let vertex = run(&e, "inspect.measure", json!({"items": [{"type": "vertex", "body": b, "point": [10, 20, 30]}]}));
    assert_eq!(vertex["items"][0]["position"], json!([10.0, 20.0, 30.0]), "{vertex}");
    let body = run(&e, "inspect.measure", json!({"bodies": [b]}));
    let row = &body["bodies"][0];
    assert_eq!(row["volume_mm3"], 6000.0, "{body}");
    assert!(row["density_g_cm3"].as_f64().unwrap() > 0.0);
    assert!(row["mass_g"].as_f64().unwrap() > 0.0);
    assert_eq!(row["center_of_mass"], json!([5.0, 10.0, 15.0]));
    assert_eq!(row["bbox"]["max"], json!([10.0, 20.0, 30.0]));
    // Two faces at right angles, touching: no distance, 90°.
    let pair = run(
        &e,
        "inspect.measure",
        json!({"items": [
        {"type": "face", "body": b, "point": [5, 10, 30]}, {"type": "face", "body": b, "point": [10, 10, 15]}]}),
    );
    assert_eq!(pair["angle_deg"], 90.0, "{pair}");
    assert!(pair["distance_mm"].as_f64().unwrap().abs() < 1e-9);
    assert!(pair["from"].is_array() && pair["to"].is_array() && pair["delta"].is_array());

    // A cylinder: its face's radius, and its two circles 10 mm apart centre to centre.
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "solid.cylinder", json!({"radius": 5, "height": 10}));
    let c = e.body_list().unwrap()[0].name.clone();
    let side = run(&e, "inspect.measure", json!({"items": [{"type": "face", "body": c, "point": [5, 0, 5]}]}));
    assert_eq!(side["items"][0]["round"], "cylinder", "{side}");
    assert!((side["items"][0]["radius"].as_f64().unwrap() - 5.0).abs() < 1e-6);
    let circles = run(
        &e,
        "inspect.measure",
        json!({"items": [
        {"type": "edge", "body": c, "point": [5, 0, 10]}, {"type": "edge", "body": c, "point": [5, 0, 0]}]}),
    );
    assert!((circles["center_distance"].as_f64().unwrap() - 10.0).abs() < 1e-6, "{circles}");
    assert!((circles["distance_mm"].as_f64().unwrap() - 10.0).abs() < 1e-6);
    assert!(circles["center_from"].is_array() && circles["center_to"].is_array());
}

/// Planos 2D: what the drawing screen relies on. A drawing with the standard views on an A4,
/// a line under a tap named by body and edge, dimensions from it (length, and radial for a
/// circle), the paper changed to Letter and the title block typed over, a view moved and a
/// dimension deleted, the sheet exported as PDF, SVG and DXF, and the drawing kept in the file
/// and redrawn from a changed model.
#[test]
fn drawing_views_dimensions_paper_export_and_file() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "solid.box", json!({"length": 40, "width": 20, "height": 10}));
    let made = run(&e, "drawing.create", json!({"template": "iso-a4-part", "standard_views": true, "reply": "short"}));
    let drawing = made["id"].as_str().unwrap().to_string();
    assert_eq!(made["sheets"][0]["views"], 4, "{made}");
    let sheet = made["sheets"][0]["id"].clone();
    let ins = run(&e, "drawing.inspect", json!({}));
    assert_eq!(ins["sheets"][0]["size_mm"], json!([297.0, 210.0]));
    let scene = run(&e, "drawing.scene", json!({"sheet": sheet}));
    let objects = scene["objects"].as_array().unwrap();
    let front = &ins["sheets"][0]["views"][0];
    assert_eq!(front["kind"], "base");
    let front_box = objects.iter().find(|o| o["object"] == front["id"]).expect("the front view's box");
    // Hidden lines on the base view: the projected ones follow it.
    let style = run(&e, "drawing.view.edit", json!({"view": front["id"], "set": {"visual_style": "visible_hidden"}}));
    assert!(style["followers"].as_array().is_some_and(|f| !f.is_empty()), "{style}");
    let seen = run(&e, "drawing.view.inspect", json!({"view": front["id"]}));
    assert_eq!(seen["settings"]["visual_style"]["value"], "visible_hidden", "{}", seen["settings"]);
    let (min, max) = (&front_box["bounds_mm"]["min"], &front_box["bounds_mm"]["max"]);
    let left = min[0].as_f64().unwrap();
    let mid_y = (min[1].as_f64().unwrap() + max[1].as_f64().unwrap()) / 2.0;

    // The view's left side, under a tap.
    let line = run(&e, "drawing.scene.line", json!({"sheet": sheet, "point_mm": [left, mid_y], "band_mm": 2}))["line"].clone();
    assert_eq!(line["view"], front["id"], "{line}");
    assert_eq!(line["source"]["kind"], "edge");
    let edge = json!({"body": line["body"], "index": line["source"]["edge"]});
    assert!(
        e.execute("drawing.dimension.add".into(), json!({"view": front["id"], "kind": {"radial": {"edge": edge}}}).to_string())
            .is_err(),
        "a straight edge has no radius: the app falls back to its length"
    );
    let dim = run(&e, "drawing.dimension.add", json!({"view": front["id"], "kind": {"length": {"edge": edge}}}));
    assert_eq!(dim["status"], "ok", "{dim}");
    assert!((dim["value"].as_f64().unwrap() - 10.0).abs() < 1e-6, "the box is 10 high: {dim}");
    let dimension = dim["dimension"].clone();

    // Letter, landscape, and the title block typed over.
    run(
        &e,
        "drawing.sheet.set",
        json!({"sheet": sheet, "size": {"custom": {"sides_mm": [279.4, 215.9]}}, "orientation": "landscape",
                                        "title_block_overrides": {"title": "Soporte", "created_by": "N. L."}}),
    );
    let ins = run(&e, "drawing.inspect", json!({}));
    assert_eq!(ins["sheets"][0]["size_mm"], json!([279.4, 215.9]), "{}", ins["sheets"][0]);
    let cells = ins["sheets"][0]["title_block_cells"].as_array().unwrap();
    assert!(cells.iter().any(|c| c["name"] == "title" && c["text"] == "Soporte"), "{cells:?}");

    // Moving a view, deleting the dimension.
    let moved = run(&e, "drawing.view.move", json!({"view": front["id"], "to_mm": [90, 70]}));
    assert!(moved["centre_mm"].is_array(), "{moved}");
    let gone = run(&e, "selection.delete", json!({"items": [{"type": "drawing", "drawing": drawing, "object": dimension}]}));
    assert_eq!(gone["dimensions"], json!([dimension]), "{gone}");

    // The sheet as files.
    let pdf = std::env::temp_dir().join("craftpad-contract-drawing.pdf");
    let r = run(&e, "drawing.export", json!({"sheet": sheet, "format": "pdf", "path": pdf.to_str().unwrap(), "stamp": false}));
    assert!(r["bytes"].as_u64().unwrap() > 1000);
    assert!(std::fs::read(&pdf).unwrap().starts_with(b"%PDF"));
    let svg = run(&e, "drawing.export", json!({"sheet": sheet, "format": "svg"}));
    assert!(svg["svg"].as_str().unwrap().contains("<svg"));
    let dxf = run(&e, "drawing.export", json!({"sheet": sheet, "format": "dxf"}));
    assert!(dxf["dxf"].as_str().unwrap().contains("ENTITIES"));

    // Kept in the design's file; drawn again from the model as it is.
    run(&e, "drawing.close", json!({}));
    let e = CraftEngine::open_design(e.save_design().unwrap()).unwrap();
    let list = run(&e, "drawing.list", json!({}));
    assert_eq!(list["drawings"][0]["id"], json!(drawing), "{list}");
    run(&e, "solid.box", json!({"length": 5, "width": 5, "height": 30}));
    run(&e, "drawing.open", json!({"drawing": drawing, "reply": "short"}));
    let again = run(&e, "drawing.export", json!({"sheet": sheet, "format": "svg"}));
    let views = again["views"].as_array().unwrap();
    assert!(views.iter().all(|v| v["status"] == "drawn"), "{views:?}");
}

/// Bocetos a DXF y SVG, y DXF a boceto: what Exportar and Insertar use.
#[test]
fn sketch_dxf_and_svg_round_trip() {
    let e = CraftEngine::new_design(String::new()).unwrap();
    run(&e, "sketch.create", json!({"plane": "XY"}));
    run(&e, "sketch.line", json!({"points": [[0, 0], [10, 0], [10, 10]]}));
    let sketch = run(&e, "sketch.finish", json!({}))["sketch"].clone();
    let dxf = run(&e, "sketch.export_dxf", json!({"sketch": sketch}));
    let text = dxf["dxf"].as_str().unwrap().to_string();
    assert!(text.contains("ENTITIES"), "{dxf}");
    let svg = run(&e, "sketch.export_svg", json!({"sketch": sketch}));
    assert!(svg["svg"].as_str().unwrap().contains("<svg"));
    let back = run(&e, "sketch.insert_dxf", json!({"text": text, "plane": "XZ"}));
    assert_eq!(back["curves"], 2, "{back}");
    assert!(back["created_sketch"].as_u64().is_some());
}

/// Imágenes de referencia: a PNG on a plane at a width and opacity, read back with its corners
/// in the world and its picture, then moved, turned, faded and calibrated as the app does it.
#[test]
fn reference_image_canvas_place_edit_and_read() {
    // A 4×2 PNG, red: written out so the engine reads it from a file, as the app gives it.
    let png = {
        let mut bytes = Vec::new();
        {
            let mut enc = png::Encoder::new(&mut bytes, 4, 2);
            enc.set_color(png::ColorType::Rgba);
            let mut w = enc.write_header().unwrap();
            w.write_image_data(&[255, 0, 0, 255].repeat(8)).unwrap();
        }
        bytes
    };
    let path = std::env::temp_dir().join("craftpad-contract-canvas.png");
    std::fs::write(&path, &png).unwrap();
    let e = CraftEngine::new_design(String::new()).unwrap();
    let placed = run(&e, "canvas.insert", json!({"path": path.to_str().unwrap(), "plane": "XZ", "width": 80, "opacity": 0.4, "name": "Foto"}));
    assert_eq!(placed["pixels"], json!([4, 2]), "{placed}");
    let canvases = e.canvases().unwrap();
    assert_eq!(canvases.len(), 1);
    let c = &canvases[0];
    assert_eq!((c.name.as_str(), c.width, c.visible), ("Foto", 80.0, true));
    assert!((c.opacity - 0.4).abs() < 1e-6);
    // On XZ, 80 wide and 40 high round the origin: y is 0 at every corner.
    assert_eq!(c.corners.len(), 12);
    assert!(c.corners.chunks(3).all(|p| p[1].abs() < 1e-4), "{:?}", c.corners);
    let xs: Vec<f32> = c.corners.chunks(3).map(|p| p[0]).collect();
    let zs: Vec<f32> = c.corners.chunks(3).map(|p| p[2]).collect();
    let span = |v: &[f32]| v.iter().cloned().fold(f32::MIN, f32::max) - v.iter().cloned().fold(f32::MAX, f32::min);
    assert!((span(&xs) - 80.0).abs() < 1e-3 && (span(&zs) - 40.0).abs() < 1e-3, "{:?}", c.corners);
    assert_eq!(e.canvas_image(c.id.clone()).unwrap(), png);
    let key = c.image_key;
    // Saved in the design file, with its picture.
    let reopened = CraftEngine::open_design(e.save_design().unwrap()).unwrap();
    let again = reopened.canvases().unwrap();
    assert_eq!(again.len(), 1, "the canvas is saved");
    assert_eq!(reopened.canvas_image(again[0].id.clone()).unwrap(), png);

    run(&e, "canvas.edit", json!({"canvas": c.id, "center": [10, 5], "width": 120, "angle": 90, "opacity": 0.8}));
    let c = &e.canvases().unwrap()[0];
    assert_eq!((c.width, c.angle.round()), (120.0, 90.0));
    assert_eq!(c.center, vec![10.0, 5.0]);
    assert!((c.opacity - 0.8).abs() < 1e-6);
    assert_eq!(c.image_key, key, "the same picture");
    // Two points 120 mm apart along its width said to be 60 apart: half the size.
    run(&e, "canvas.edit", json!({"canvas": c.id, "angle": 0}));
    run(&e, "canvas.calibrate", json!({"canvas": c.id, "a": [-50, 5], "b": [70, 5], "distance": 60}));
    assert!((e.canvases().unwrap()[0].width - 60.0).abs() < 1e-6);
    run(&e, "canvas.edit", json!({"canvas": c.id, "visible": false}));
    assert!(!e.canvases().unwrap()[0].visible);
    run(&e, "canvas.delete", json!({"canvas": c.id}));
    assert!(e.canvases().unwrap().is_empty());
}

/// Importar DXF: a file with a line, an arc, a circle, a polyline and a spline becomes one
/// sketch on the plane asked for, centred where the app puts it.
#[test]
fn dxf_file_into_a_sketch() {
    let dxf = "0\nSECTION\n2\nENTITIES\n\
0\nLINE\n8\n0\n10\n0\n20\n0\n30\n0\n11\n50\n21\n0\n31\n0\n\
0\nARC\n8\n0\n10\n25\n20\n20\n30\n0\n40\n10\n50\n0\n51\n180\n\
0\nCIRCLE\n8\n0\n10\n25\n20\n-20\n30\n0\n40\n5\n\
0\nLWPOLYLINE\n8\n0\n90\n3\n70\n0\n10\n60\n20\n0\n10\n70\n20\n10\n10\n80\n20\n0\n\
0\nSPLINE\n8\n0\n70\n8\n71\n3\n72\n8\n73\n4\n40\n0\n40\n0\n40\n0\n40\n0\n40\n1\n40\n1\n40\n1\n40\n1\n\
10\n0\n20\n30\n30\n0\n10\n10\n20\n40\n30\n0\n10\n20\n20\n30\n30\n0\n10\n30\n20\n40\n30\n0\n\
0\nENDSEC\n0\nEOF\n";
    let path = std::env::temp_dir().join("craftpad-contract-import.dxf");
    std::fs::write(&path, dxf).unwrap();
    let e = CraftEngine::new_design(String::new()).unwrap();
    let made = run(&e, "sketch.insert_dxf", json!({"path": path.to_str().unwrap(), "plane": "XY", "align": "center", "at": [0, 0]}));
    let sketch = made["created_sketch"].as_u64().expect("a new sketch");
    let curves = made["created"]["curves"].as_array().map_or(0, Vec::len);
    // A line, an arc, a circle, two polyline segments and a spline.
    assert_eq!(curves, 6, "{made}");
    let ins = run(&e, "sketch.inspect", json!({"sketch": sketch}));
    let curves = ins["curves"].as_array().unwrap();
    let kinds: Vec<&str> = curves.iter().filter_map(|c| c["type"].as_str()).collect();
    for k in ["line", "arc", "circle", "spline"] {
        assert!(kinds.contains(&k), "{kinds:?}");
    }
    // Centred: the line and polyline run from x = -40 to 40 (the drawing is 0 to 80 wide).
    let xs: Vec<f64> = curves.iter().flat_map(|c| [&c["start_at"], &c["end_at"]]).filter_map(|p| p[0].as_f64()).collect();
    let (lo, hi) = xs.iter().fold((f64::MAX, f64::MIN), |(a, b), &x| (a.min(x), b.max(x)));
    assert!((lo + 40.0).abs() < 1e-6 && (hi - 40.0).abs() < 1e-6, "{xs:?}");
}
