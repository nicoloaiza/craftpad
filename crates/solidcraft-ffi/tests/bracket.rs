//! The bridge end to end, as the iPad app uses it: build a part with commands, draw it, list its
//! timeline, save it, open it again, undo.

use solidcraft_ffi::{CraftEngine, CraftError};

const BRACKET: &str = include_str!("../../../solidcraft/examples/bracket.json");

#[test]
fn bracket_builds_draws_saves_and_reopens() -> Result<(), CraftError> {
    let engine = CraftEngine::new_design("Bracket".into())?;
    let before = engine.revision();
    let results = engine.run_script(BRACKET.into())?;
    assert!(results.starts_with('['), "a script returns its results as an array: {results}");
    assert!(engine.revision() > before, "a script bumps the revision");

    let meshes = engine.display_meshes()?;
    assert_eq!(meshes.len(), 1, "one body: {:?}", meshes.iter().map(|m| &m.name).collect::<Vec<_>>());
    let body = &meshes[0];
    assert!(!body.indices.is_empty());
    assert_eq!(body.indices.len() % 3, 0);
    assert_eq!(body.indices.len() / 3, body.triangle_faces.len(), "one face per triangle");
    assert_eq!(body.positions.len(), body.normals.len());
    let vertices = (body.positions.len() / 3) as u32;
    assert!(body.indices.iter().all(|&i| i < vertices), "every index is in range");
    assert!(!body.edge_starts.is_empty(), "edges come with the body");
    assert_eq!(body.color.len(), 3);

    let timeline = engine.timeline()?;
    let kinds: Vec<_> = timeline.iter().map(|f| f.kind.as_str()).collect();
    assert!(timeline.len() >= 4, "sketches, extrudes and the fillet: {kinds:?}");

    let bytes = engine.save_design()?;
    let reopened = CraftEngine::open_design(bytes)?;
    assert_eq!(reopened.timeline()?.len(), timeline.len(), "the timeline survives a save");
    assert_eq!(reopened.display_meshes()?.len(), 1);

    // The cut is the last step; undoing it leaves the body without its holes.
    let triangles = body.triangle_faces.len();
    engine.undo()?;
    let undone = engine.display_meshes()?;
    assert_ne!(undone[0].triangle_faces.len(), triangles, "undo changed the body");
    engine.redo()?;
    assert_eq!(engine.display_meshes()?[0].triangle_faces.len(), triangles, "redo brought it back");
    Ok(())
}

#[test]
fn bad_input_is_an_error_not_a_crash() {
    let engine = CraftEngine::new_design(String::new()).expect("engine installs");
    assert!(matches!(engine.execute("solid.extrude".into(), "{not json".into()), Err(CraftError::Json { .. })));
    assert!(matches!(engine.execute("no.such.command".into(), String::new()), Err(CraftError::Engine { .. })));
    assert!(matches!(CraftEngine::open_design(b"garbage".to_vec()), Err(CraftError::File { .. })));
    assert!(engine.commands().expect("commands").iter().any(|c| c.id == "solid.extrude"));
}

#[test]
fn engine_version_is_the_upstream_kernel_version() {
    let version = solidcraft_ffi::engine_version();
    assert!(version.chars().next().is_some_and(|c| c.is_ascii_digit()), "a version number: {version}");
    assert_ne!(version, "0.1.0", "not the bridge crate's own version");
}

#[test]
fn engine_licences_carry_solidcrafts_notices() {
    let licences = solidcraft_ffi::engine_licences();
    assert!(licences.notice.contains("NVIDIA"), "solidcore's notice");
    assert!(licences.mit.contains("MIT License"));
    assert!(licences.apache.contains("Apache License"));
    assert!(licences.third_party.contains("Liberation"), "the bundled fonts");
}
