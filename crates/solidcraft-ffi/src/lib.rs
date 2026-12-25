//! SolidCraft's engine for Swift.
//!
//! The iPad app talks to the same thing the desktop app, the CLI and the MCP server talk to:
//! one [`Session`] and its command registry ("everything is a command"). This crate adds only
//! what a native front end needs on top of that:
//!
//! - commands in and results out as JSON text ([`CraftEngine::execute`]), so a new command in
//!   SolidCraft needs no change here;
//! - design files as bytes ([`CraftEngine::open_design`], [`CraftEngine::save_design`]), since
//!   an iPad app reads and writes through the document picker, not paths it chooses;
//! - flat `f32`/`u32` buffers for the viewport ([`CraftEngine::display_meshes`]), one copy per
//!   body, with the B-rep face of every triangle so a Pencil tap can name the face it hit.
//!
//! Every call locks the session, so Swift may call from any thread, but should call from one
//! background actor: commands can take a long time and the main thread must stay free for
//! touch and Pencil input.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use serde_json::Value;
use solidcraft_engine::Session;
use solidcraft_engine::doc::Document;

uniffi::setup_scaffolding!();

/// Most triangles handed to the viewport in one call. A design past it is refused rather than
/// sent, so a huge import can't exhaust the iPad's memory in one copy. Every triangle crosses
/// Rust → UniFFI → Swift → Metal (and stays in Swift for picking), so a few million triangles is
/// hundreds of MB and risks jetsam on iPad; 1.5 M keeps a comfortable margin.
const MAX_TRIANGLES: usize = 1_500_000;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CraftError {
    /// The engine refused or failed the command; the message is SolidCraft's own.
    #[error("{message}")]
    Engine { message: String },
    /// The parameters or script were not valid JSON.
    #[error("invalid JSON: {message}")]
    Json { message: String },
    /// The design file could not be read or written.
    #[error("{message}")]
    File { message: String },
    /// The design is too large to draw in one piece.
    #[error("{message}")]
    TooLarge { message: String },
    /// A previous call panicked while holding the session; the engine must be recreated.
    #[error("the engine stopped after an internal error; reopen the design")]
    Poisoned,
}

impl From<solidcraft_engine::EngineError> for CraftError {
    fn from(e: solidcraft_engine::EngineError) -> Self {
        CraftError::Engine { message: e.to_string() }
    }
}

/// One body's triangles, ready for a Metal vertex buffer.
#[derive(Debug, Clone, uniffi::Record)]
pub struct BodyMesh {
    pub name: String,
    /// x, y, z per vertex, in millimetres, in the design's frame (Z up).
    pub positions: Vec<f32>,
    /// x, y, z per vertex.
    pub normals: Vec<f32>,
    /// Three vertex indices per triangle, counter-clockwise seen from outside.
    pub indices: Vec<u32>,
    /// The B-rep face index of each triangle (what a pick names).
    pub triangle_faces: Vec<u32>,
    /// Edge polylines, flattened: x, y, z per point.
    pub edge_points: Vec<f32>,
    /// Where each edge starts in `edge_points`, in points (not floats); one entry per edge.
    pub edge_starts: Vec<u32>,
    /// sRGB colour, 0…1.
    pub color: Vec<f32>,
    /// 1 solid, less see-through.
    pub opacity: f32,
    /// A mesh body (an imported STL, OBJ…): no B-rep, so no fillets or shells until converted.
    pub is_mesh: bool,
    /// Axis-aligned bounds of `positions` (x, y, z per corner), so the app can centre a
    /// selection without copying the vertex buffer.
    pub bounds_min: Vec<f32>,
    pub bounds_max: Vec<f32>,
    /// Identity of this body's geometry and appearance, stable across undo/redo and rebuilds.
    pub fingerprint: u64,
}

/// Only the bodies whose geometry or appearance changed since the app's last set.
#[derive(Debug, Clone, uniffi::Record)]
pub struct MeshDelta {
    pub upserts: Vec<BodyMesh>,
    pub removed: Vec<String>,
    /// Names of every visible body, in the model's order.
    pub order: Vec<String>,
    /// Fingerprint of the whole visible set (ordered name and body fingerprint pairs).
    pub fingerprint: u64,
}

/// One closed region of a sketch, as the solver found it: the outlines a tap is tested against
/// and the region is drawn with. Sketch-plane coordinates.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ProfileOutline {
    /// The region's index, as `sketch.inspect` numbers it and `profiles: [index]` takes it.
    pub index: u32,
    /// The outer loop first, then each hole: x, y, x, y… per loop, closed (last point = first).
    pub loops: Vec<Vec<f32>>,
}

/// Points along one loop of a region, each piece sampled finely enough to draw and hit-test.
fn sample_loop(l: &cad_values::Loop2) -> Vec<f32> {
    use cad_values::Seg2;
    fn push(out: &mut Vec<f32>, x: f64, y: f64) {
        out.push(x as f32);
        out.push(y as f32);
    }
    fn bezier(ctrl: &[cad_values::Vec2], t: f64) -> (f64, f64) {
        let mut pts: Vec<(f64, f64)> = ctrl.iter().map(|p| (p.x, p.y)).collect();
        while pts.len() > 1 {
            pts = pts.windows(2).map(|w| (w[0].0 + (w[1].0 - w[0].0) * t, w[0].1 + (w[1].1 - w[0].1) * t)).collect();
        }
        pts.first().copied().unwrap_or((0.0, 0.0))
    }
    const STEPS: usize = 24;
    let mut out = Vec::new();
    for seg in &l.segs {
        match seg {
            Seg2::Line { a, b } => {
                push(&mut out, a.x, a.y);
                push(&mut out, b.x, b.y);
            }
            Seg2::Arc { center, radius, start, sweep } => {
                let n = if sweep.is_finite() {
                    ((sweep.abs() / std::f64::consts::TAU) * 96.0).ceil().clamp(8.0, 4096.0) as usize
                } else {
                    8
                };
                for i in 0..=n {
                    let a = start + sweep * i as f64 / n as f64;
                    push(&mut out, center.x + radius * a.cos(), center.y + radius * a.sin());
                }
            }
            Seg2::Cubic { p0, p1, p2, p3 } => {
                for i in 0..=STEPS {
                    let (x, y) = bezier(&[*p0, *p1, *p2, *p3], i as f64 / STEPS as f64);
                    push(&mut out, x, y);
                }
            }
            Seg2::Conic { a, apex, b, w } => {
                for i in 0..=STEPS {
                    let t = i as f64 / STEPS as f64;
                    let (u0, u1, u2) = ((1.0 - t) * (1.0 - t), 2.0 * t * (1.0 - t) * w, t * t);
                    let d = u0 + u1 + u2;
                    push(&mut out, (u0 * a.x + u1 * apex.x + u2 * b.x) / d, (u0 * a.y + u1 * apex.y + u2 * b.y) / d);
                }
            }
            Seg2::Bezier { n, p } => {
                let end = (*n as usize).saturating_add(1).min(p.len());
                let ctrl = &p[..end];
                for i in 0..=STEPS {
                    let (x, y) = bezier(ctrl, i as f64 / STEPS as f64);
                    push(&mut out, x, y);
                }
            }
        }
    }
    out
}

/// One planar curve of a sketch, sampled as the engine draws it: lines, arcs, circles,
/// ellipses, splines and conics alike.
#[derive(Debug, Clone, uniffi::Record)]
pub struct SketchCurveLine {
    /// The curve's id, as `sketch.inspect` names it.
    pub id: String,
    /// A construction curve (drawn dashed, not part of any region).
    pub construction: bool,
    /// Sketch-plane points along it: x, y, x, y…
    pub points: Vec<f32>,
}

/// A body for the elements list: its name and whether it is drawn.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct BodyItem {
    pub name: String,
    pub visible: bool,
}

/// A reference image (canvas) as the viewport draws it.
#[derive(Debug, Clone, uniffi::Record)]
pub struct CanvasItem {
    /// Its id as the `canvas.*` commands take it.
    pub id: String,
    pub name: String,
    /// The image's corners in the world, mm: bottom-left, bottom-right, top-right and top-left
    /// of the picture as it shows (upright, mirrored when flipped), 12 numbers.
    pub corners: Vec<f32>,
    pub opacity: f32,
    pub visible: bool,
    pub locked: bool,
    /// Width on its plane, mm; the height follows the picture.
    pub width: f64,
    /// Turn on its plane, degrees.
    pub angle: f64,
    /// Centre on its plane, mm.
    pub center: Vec<f64>,
    /// The picture's size in pixels as it shows.
    pub pixels: Vec<u32>,
    /// Changes when the picture's bytes change, so the app reloads its texture only then.
    pub image_key: u64,
}

/// A construction plane, axis or point, as evaluated, for the viewport to draw and pick.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ConstructionItem {
    /// The feature's id in the timeline.
    pub id: u64,
    pub name: String,
    /// `plane`, `axis` or `point`.
    pub kind: String,
    /// A plane's origin, a point on an axis, or the point itself: x, y, z.
    pub origin: Vec<f32>,
    /// A plane's x direction, or an axis's unit direction; empty for a point.
    pub dir_x: Vec<f32>,
    /// A plane's y direction; empty for an axis or a point.
    pub dir_y: Vec<f32>,
    /// Shown in the viewport (not hidden by its eye, folder or component).
    pub visible: bool,
}

/// A feature in the timeline, as the sidebar lists it.
#[derive(Debug, Clone, uniffi::Record)]
pub struct TimelineItem {
    pub id: u64,
    pub name: String,
    /// SolidCraft's short type name (`Extrude`, `Fillet`, `Sketch`…), for the icon.
    pub kind: String,
    pub suppressed: bool,
}

/// A folder of the feature history: its id as text (a number, or the 26 characters of a
/// newer id, as the timeline commands take it), its name, the folder it sits in, and its
/// features in timeline order.
#[derive(Debug, Clone, uniffi::Record)]
pub struct TimelineGroupItem {
    pub id: String,
    pub name: String,
    pub parent: Option<String>,
    pub features: Vec<u64>,
}

/// A group of the Elementos list's bodies: its bodies (and child groups, as "#<id>") in
/// display order.
#[derive(Debug, Clone, uniffi::Record)]
pub struct BodyGroupItem {
    pub id: String,
    pub name: String,
    pub parent: Option<String>,
    pub entries: Vec<String>,
}

/// The bodies' order and groups in the Elementos list: top-level entries are body names, or
/// "#<id>" for a group.
#[derive(Debug, Clone, uniffi::Record)]
pub struct BodyBrowser {
    pub order: Vec<String>,
    pub groups: Vec<BodyGroupItem>,
}

/// A command the engine offers, for the toolbar and the command search.
#[derive(Debug, Clone, uniffi::Record)]
pub struct CommandEntry {
    pub id: String,
    pub label: String,
    pub tab: String,
    pub panel: String,
    pub icon: String,
    pub undoable: bool,
}

#[derive(uniffi::Object)]
pub struct CraftEngine {
    session: Mutex<Session>,
    /// Bumped after every call that may have changed the model, so the app redraws only then.
    revision: AtomicU64,
    /// Net undo steps the calls so far added (steps pushed minus steps taken off the end), so
    /// the app can register exactly as many as a sequence of commands left (see
    /// [`CraftEngine::undo_depth`]).
    undo_depth: std::sync::atomic::AtomicI64,
}

/// The undo stack as identities: each step's document, which no other step shares while both
/// are alive (each step keeps the document from before its command).
fn undo_marks(session: &Session) -> Vec<usize> {
    session.undo.iter().map(|step| Arc::as_ptr(&step.doc) as usize).collect()
}

/// How many steps `after` added at the end of `before` (negative when steps were taken off
/// the end), allowing for old steps the engine drops from the front past its limit.
fn undo_delta(before: &[usize], after: &[usize]) -> i64 {
    // Steps are dropped from the front only when one is pushed: an empty history lost them all.
    if after.is_empty() {
        return -(before.len() as i64);
    }
    // Where `after` starts in `before`: past the dropped steps.
    let start = after.first().and_then(|first| before.iter().position(|m| m == first)).unwrap_or(before.len());
    let kept = before[start..].iter().zip(after).take_while(|(a, b)| a == b).count();
    let removed = before.len() - start - kept;
    (after.len() - kept) as i64 - removed as i64
}

/// Hands the engine its command families once, before the first session or command lookup.
///
/// SolidCraft's programs call `solidcraft_engine_app::install()` first thing in `main`, and the
/// engine panics at its first command lookup without it. That crate is not a dependency here:
/// it brings Lift Cam (`solidcraft-engine-cam`), whose dependency on the engine turns the
/// `plugins` feature back on, and with it wasmtime's JIT, which iOS doesn't allow. So the one
/// separate family, `cam`, is installed empty: every command but `solid.cam` is there.
/// Revisit if upstream adds families: `install` asserts the keys match, so it panics. The panic
/// is caught here and returned as an error (instead of trapping through UniFFI's `try!`).
fn ensure_installed() -> Result<(), CraftError> {
    const NO_CAM: &[solidcraft_engine::CommandSpec] = &[];
    static INSTALL: std::sync::OnceLock<Result<(), String>> = std::sync::OnceLock::new();
    match INSTALL.get_or_init(|| {
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            solidcraft_engine::cmd::install(&[("cam", NO_CAM)]);
        }))
        .map_err(|payload| {
            let detail = payload
                .downcast_ref::<&str>()
                .map(|s| (*s).to_owned())
                .or_else(|| payload.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "error interno instalando los comandos".to_owned());
            detail
        })
    }) {
        Ok(()) => Ok(()),
        Err(message) => Err(CraftError::Engine {
            message: format!("el motor SolidCraft no es compatible con este puente: {message}"),
        }),
    }
}

impl CraftEngine {
    fn wrap(session: Session) -> Result<Arc<Self>, CraftError> {
        ensure_installed()?;
        Ok(Arc::new(Self {
            session: Mutex::new(session),
            revision: AtomicU64::new(1),
            undo_depth: Default::default(),
        }))
    }

    fn lock(&self) -> Result<MutexGuard<'_, Session>, CraftError> {
        self.session.lock().map_err(|_| CraftError::Poisoned)
    }

    /// The undo history's labels, oldest first (tests).
    #[doc(hidden)]
    pub fn undo_labels(&self) -> Vec<String> {
        self.lock().map(|s| s.undo.iter().map(|step| step.label.clone()).collect()).unwrap_or_default()
    }

    fn changed(&self) {
        self.revision.fetch_add(1, Ordering::Relaxed);
    }
}

fn parse_json(text: &str) -> Result<Value, CraftError> {
    if text.trim().is_empty() {
        return Ok(Value::Object(Default::default()));
    }
    serde_json::from_str(text).map_err(|e| CraftError::Json { message: e.to_string() })
}

fn to_text(value: &Value) -> Result<String, CraftError> {
    serde_json::to_string(value).map_err(|e| CraftError::Json { message: e.to_string() })
}

fn push3(out: &mut Vec<f32>, x: f64, y: f64, z: f64) {
    out.push(x as f32);
    out.push(y as f32);
    out.push(z as f32);
}

/// Identity and appearance of one visible body. The evaluation key plus placement is stable
/// across undo/redo and rebuilds; the allocation address is only a fallback for unkeyed bodies.
fn body_fingerprint(doc: &Document, body: &solidcraft_engine::doc::ModelBody, shown: f32) -> (u64, [f32; 3], f32) {
    use std::hash::{Hash, Hasher};
    let mesh = body.mesh();
    let mut h = std::collections::hash_map::DefaultHasher::new();
    if let Some(key) = body.geometry_key() {
        key.hash(&mut h);
    } else {
        (Arc::as_ptr(&mesh) as usize).hash(&mut h);
    }
    body.support_frame().iter().flatten().for_each(|v| v.to_bits().hash(&mut h));
    body.name.hash(&mut h);
    body.body.is_mesh().hash(&mut h);
    let opacity = (doc.model_body_opacity(body) as f32 * shown).clamp(0.0, 1.0);
    opacity.to_bits().hash(&mut h);
    let color = doc.body_color(body).unwrap_or(DEFAULT_BODY_COLOR);
    for c in color {
        c.to_bits().hash(&mut h);
    }
    mesh.triangles.len().hash(&mut h);
    (h.finish(), color, opacity)
}

/// Fingerprint of an ordered set of `(name, body fingerprint)` pairs.
fn set_fingerprint(pairs: &[(String, u64)]) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    for (name, fp) in pairs {
        name.hash(&mut h);
        fp.hash(&mut h);
    }
    h.finish()
}

/// Adds one body's triangles to a call's total, refusing the design past `limit`.
fn count_triangles(total: &mut usize, triangles: usize, limit: usize) -> Result<(), CraftError> {
    *total = total.saturating_add(triangles);
    if *total > limit {
        return Err(CraftError::TooLarge {
            message: format!("the design has more than {limit} triangles to draw"),
        });
    }
    Ok(())
}

/// One body's display buffers.
fn body_mesh(body: &solidcraft_engine::doc::ModelBody, color: [f32; 3], opacity: f32, fingerprint: u64) -> BodyMesh {
    let mesh = body.mesh();
    let mut positions = Vec::with_capacity(mesh.positions.len() * 3);
    let mut lo = [f64::INFINITY; 3];
    let mut hi = [f64::NEG_INFINITY; 3];
    for p in &mesh.positions {
        push3(&mut positions, p.x, p.y, p.z);
        let q = [p.x, p.y, p.z];
        for axis in 0..3 {
            lo[axis] = lo[axis].min(q[axis]);
            hi[axis] = hi[axis].max(q[axis]);
        }
    }
    let bounds_min = if lo[0].is_finite() { lo.map(|v| v as f32).to_vec() } else { vec![0.0; 3] };
    let bounds_max = if hi[0].is_finite() { hi.map(|v| v as f32).to_vec() } else { vec![0.0; 3] };
    let mut normals = Vec::with_capacity(mesh.normals.len() * 3);
    for n in &mesh.normals {
        push3(&mut normals, n.x, n.y, n.z);
    }
    let vertex_count = mesh.positions.len() as u32;
    let mut indices = Vec::with_capacity(mesh.triangles.len() * 3);
    let mut triangle_faces = Vec::with_capacity(mesh.triangles.len());
    for (i, t) in mesh.triangles.iter().enumerate() {
        // Hostile or broken meshes must not reach the GPU with out-of-range indices.
        if t.iter().any(|&v| v >= vertex_count) {
            continue;
        }
        indices.extend_from_slice(t);
        triangle_faces.push(mesh.tri_face.get(i).copied().unwrap_or(u32::MAX));
    }
    let mut edge_points = Vec::new();
    let mut edge_starts = Vec::with_capacity(mesh.edges.len());
    for (i, edge) in mesh.edges.iter().enumerate() {
        if !mesh.shaded_edge_visible(i) {
            continue;
        }
        edge_starts.push((edge_points.len() / 3) as u32);
        for p in edge {
            push3(&mut edge_points, p.x, p.y, p.z);
        }
    }
    BodyMesh {
        name: body.name.clone(),
        positions,
        normals,
        indices,
        triangle_faces,
        edge_points,
        edge_starts,
        color: color.to_vec(),
        opacity,
        is_mesh: body.body.is_mesh(),
        bounds_min,
        bounds_max,
        fingerprint,
    }
}

/// [`CraftEngine::display_meshes_delta`] against a triangle limit.
fn meshes_delta(session: &Session, known: &std::collections::HashMap<String, u64>, limit: usize) -> Result<MeshDelta, CraftError> {
    let world = session.world_state()?;
    let mut upserts = Vec::new();
    let mut order = Vec::new();
    let mut pairs = Vec::new();
    let mut triangles = 0usize;
    for body in &world.bodies {
        if !session.body_visible(&body.name) {
            continue;
        }
        let shown = session.display_opacity(&body.name) as f32;
        if shown <= 0.0 {
            continue;
        }
        let (fp, color, opacity) = body_fingerprint(&session.doc, body, shown);
        pairs.push((body.name.clone(), fp));
        order.push(body.name.clone());
        // Counted whether it is sent or not: the app keeps the unchanged ones in memory too, and
        // the design must reach the limit here exactly when reopening it would.
        count_triangles(&mut triangles, body.mesh().triangles.len(), limit)?;
        if known.get(&body.name) == Some(&fp) {
            continue;
        }
        upserts.push(body_mesh(body, color, opacity, fp));
    }
    let present: std::collections::HashSet<&str> = order.iter().map(|s| s.as_str()).collect();
    let mut removed: Vec<String> = known.keys().filter(|k| !present.contains(k.as_str())).cloned().collect();
    removed.sort();
    Ok(MeshDelta {
        upserts,
        removed,
        order,
        fingerprint: set_fingerprint(&pairs),
    })
}

/// Visible display meshes after running `commands` on one scratch copy (no document change).
fn preview_meshes_from(session: &Session, commands: &[(String, Value)]) -> Result<Vec<BodyMesh>, CraftError> {
    let preview = session.preview_visible_world(commands)?;
    let mut triangles = 0usize;
    let mut out = Vec::with_capacity(preview.after.bodies.len());
    for body in &preview.after.bodies {
        if !session.body_visible(&body.name) {
            continue;
        }
        let shown = session.display_opacity(&body.name) as f32;
        if shown <= 0.0 {
            continue;
        }
        let (fp, color, opacity) = body_fingerprint(&preview.doc, body, shown);
        count_triangles(&mut triangles, body.mesh().triangles.len(), MAX_TRIANGLES)?;
        out.push(body_mesh(body, color, opacity, fp));
    }
    Ok(out)
}

#[uniffi::export]
impl CraftEngine {
    /// A new, empty design. Throws if the engine can't be installed (e.g. upstream added a
    /// command family this bridge doesn't know about) instead of panicking.
    #[uniffi::constructor]
    pub fn new_design(name: String) -> Result<Arc<Self>, CraftError> {
        let name = if name.trim().is_empty() { "Untitled".to_owned() } else { name };
        Self::wrap(Session::new(Document::new(&name)))
    }

    /// A design from the bytes of a `.sc` file (or an older `.solidcraft` one).
    #[uniffi::constructor]
    pub fn open_design(bytes: Vec<u8>) -> Result<Arc<Self>, CraftError> {
        let doc = solidcraft_engine::io::read_design(&bytes).map_err(|e| CraftError::File { message: e.to_string() })?;
        Self::wrap(Session::new(doc))
    }

    /// The design as `.sc` file bytes, for the document picker to write. Plain JSON while it
    /// can be; a design holding pictures (reference images) or other binary data is written as a
    /// container, which JSON can't carry. Both open with `open_design`.
    pub fn save_design(&self) -> Result<Vec<u8>, CraftError> {
        let session = self.lock()?;
        let written = if session.doc.binary_data().is_empty() {
            solidcraft_engine::io::write_design(&session.doc)
        } else {
            solidcraft_engine::io::write_design_container(&session.doc)
        };
        written.map_err(|e| CraftError::File { message: e.to_string() })
    }

    /// Runs one command, e.g. `execute("solid.extrude", "{\"distance\": 10}")`, and returns its
    /// JSON result. Empty parameters mean `{}`.
    pub fn execute(&self, command: String, params_json: String) -> Result<String, CraftError> {
        let params = parse_json(&params_json)?;
        let mut session = self.lock()?;
        let marks = undo_marks(&session);
        let result = session.execute(&command, &params);
        self.undo_depth.fetch_add(undo_delta(&marks, &undo_marks(&session)), Ordering::Relaxed);
        // A failed command leaves the document as it was, but may still have moved the view or
        // the selection; redrawing once costs less than guessing.
        drop(session);
        self.changed();
        to_text(&result?)
    }

    /// Runs a script (`{"commands": [{"command": …, "params": …}, …]}`, as `solidcraft-cli run`
    /// takes) and returns the results as a JSON array.
    pub fn run_script(&self, script_json: String) -> Result<String, CraftError> {
        let script = parse_json(&script_json)?;
        let mut session = self.lock()?;
        let marks = undo_marks(&session);
        let results = session.run_script(&script);
        self.undo_depth.fetch_add(undo_delta(&marks, &undo_marks(&session)), Ordering::Relaxed);
        drop(session);
        self.changed();
        to_text(&Value::Array(results?))
    }

    pub fn undo(&self) -> Result<(), CraftError> {
        self.execute("edit.undo".into(), String::new()).map(|_| ())
    }

    pub fn redo(&self) -> Result<(), CraftError> {
        self.execute("edit.redo".into(), String::new()).map(|_| ())
    }

    /// A running count of undo steps: read it before and after a sequence of commands, and the
    /// difference is how many `undo` calls take that sequence back (0 or less: none to take).
    /// A command that fails and one that cancels a sketch change it as they really did.
    pub fn undo_depth(&self) -> i64 {
        self.undo_depth.load(Ordering::Relaxed)
    }

    /// Changes whenever the model may have changed; compare it with the last one drawn.
    pub fn revision(&self) -> u64 {
        self.revision.load(Ordering::Relaxed)
    }

    /// The design's name.
    pub fn design_name(&self) -> Result<String, CraftError> {
        Ok(self.lock()?.doc.name.clone())
    }

    /// The visible bodies, meshed for display.
    pub fn display_meshes(&self) -> Result<Vec<BodyMesh>, CraftError> {
        let session = self.lock()?;
        let world = session.world_state()?;
        let mut out = Vec::new();
        let mut triangles = 0usize;
        for body in &world.bodies {
            if !session.body_visible(&body.name) {
                continue;
            }
            let shown = session.display_opacity(&body.name) as f32;
            if shown <= 0.0 {
                continue;
            }
            let (fp, color, opacity) = body_fingerprint(&session.doc, body, shown);
            count_triangles(&mut triangles, body.mesh().triangles.len(), MAX_TRIANGLES)?;
            out.push(body_mesh(body, color, opacity, fp));
        }
        Ok(out)
    }

    /// Only the visible bodies whose fingerprint differs from `known_json` (`{"name": u64}`),
    /// plus the names to remove, the full order and the set's fingerprint. Unchanged bodies
    /// never cross Rust → UniFFI → Swift again.
    pub fn display_meshes_delta(&self, known_json: String) -> Result<MeshDelta, CraftError> {
        let known: std::collections::HashMap<String, u64> = serde_json::from_str(&known_json).map_err(|e| CraftError::Json { message: e.to_string() })?;
        meshes_delta(&*self.lock()?, &known, MAX_TRIANGLES)
    }

    /// A cheap fingerprint of the visible bodies as drawn (identity of each cached mesh, its
    /// colour/opacity and whether it is a mesh body). Equal fingerprints mean `display_meshes`
    /// would return the same buffers, so the app can skip meshing, the FFI copy and GPU uploads
    /// after a sketch-only edit. Everything that changes the drawn model changes the fingerprint.
    pub fn display_fingerprint(&self) -> Result<u64, CraftError> {
        let session = self.lock()?;
        let world = session.world_state()?;
        let mut pairs = Vec::new();
        for body in &world.bodies {
            if !session.body_visible(&body.name) {
                continue;
            }
            let shown = session.display_opacity(&body.name) as f32;
            if shown <= 0.0 {
                continue;
            }
            let (fp, _, _) = body_fingerprint(&session.doc, body, shown);
            pairs.push((body.name.clone(), fp));
        }
        Ok(set_fingerprint(&pairs))
    }

    /// Every body in the design, shown or hidden, in the model's own order, so the elements list
    /// keeps each row in place when its eye is toggled and lists hidden bodies after reopening.
    pub fn body_list(&self) -> Result<Vec<BodyItem>, CraftError> {
        let session = self.lock()?;
        let world = session.world_state()?;
        Ok(world
            .bodies
            .iter()
            .map(|b| BodyItem {
                name: b.name.clone(),
                visible: session.body_visible(&b.name),
            })
            .collect())
    }

    /// The design's reference images (canvases), visible or not, with where each sits. Canvases
    /// placed by an undone feature are left out. Read-only.
    pub fn canvases(&self) -> Result<Vec<CanvasItem>, CraftError> {
        use std::hash::{Hash, Hasher};
        let session = self.lock()?;
        let state = session.world_state()?;
        let (vals, _) = session.doc.param_values();
        let mut out = Vec::new();
        for c in &session.doc.canvases {
            if session.doc.canvas_rolled_back(c) {
                continue;
            }
            let Ok(corners) = session.doc.canvas_corners(&vals, c, &state) else {
                continue;
            };
            let mut h = std::collections::hash_map::DefaultHasher::new();
            c.bytes().hash(&mut h);
            c.orientation.hash(&mut h);
            let shown = c.shown_pixels();
            out.push(CanvasItem {
                id: c.id.to_string(),
                name: c.name.clone(),
                corners: corners.iter().flat_map(|p| [p.x as f32, p.y as f32, p.z as f32]).collect(),
                opacity: c.opacity.clamp(0.0, 1.0) as f32,
                visible: c.visible,
                locked: c.locked,
                width: c.width,
                angle: c.angle.to_degrees(),
                center: vec![c.center.x, c.center.y],
                pixels: shown.to_vec(),
                image_key: h.finish(),
            });
        }
        Ok(out)
    }

    /// A canvas's picture file (PNG or JPEG, as inserted, with its own orientation tag).
    pub fn canvas_image(&self, id: String) -> Result<Vec<u8>, CraftError> {
        let session = self.lock()?;
        session
            .doc
            .canvases
            .iter()
            .find(|c| c.id.to_string() == id)
            .map(|c| c.bytes().to_vec())
            .ok_or_else(|| CraftError::Engine { message: format!("no canvas `{id}`") })
    }

    /// Every mesh body in the design (shown or hidden), so the app can offer «Convertir en
    /// sólido» after reopening a design or undoing a conversion.
    pub fn mesh_bodies(&self) -> Result<Vec<String>, CraftError> {
        let session = self.lock()?;
        let world = session.world_state()?;
        Ok(world.bodies.iter().filter(|b| b.body.is_mesh()).map(|b| b.name.clone()).collect())
    }

    /// What the model would look like after `command` with `params_json`, without changing
    /// anything: the session's own live preview, run on a scratch copy (no document change, no
    /// undo step, no selection change). Returns every visible body after the command, so the
    /// app can draw the result in place of the model while a tool panel is open.
    pub fn preview_meshes(&self, command: String, params_json: String) -> Result<Vec<BodyMesh>, CraftError> {
        let params = parse_json(&params_json)?;
        let session = self.lock()?;
        preview_meshes_from(&session, &[(command, params)])
    }

    /// The same live preview for a sequence of commands, run in order on one scratch copy.
    /// `commands_json` is a JSON array of `{"command": "...", "params": {...}}` objects, so a
    /// uniform circular pattern (several copy moves) previews exactly as it will commit.
    pub fn preview_meshes_batch(&self, commands_json: String) -> Result<Vec<BodyMesh>, CraftError> {
        let value = parse_json(&commands_json)?;
        let items = value.as_array().ok_or_else(|| CraftError::Json {
            message: "preview commands must be a JSON array".into(),
        })?;
        let mut commands = Vec::with_capacity(items.len());
        for item in items {
            let command = item
                .get("command")
                .and_then(Value::as_str)
                .ok_or_else(|| CraftError::Json {
                    message: "each preview command needs a string `command`".into(),
                })?
                .to_owned();
            let params = item.get("params").cloned().unwrap_or_else(|| Value::Object(Default::default()));
            commands.push((command, params));
        }
        let session = self.lock()?;
        preview_meshes_from(&session, &commands)
    }

    /// The closed regions of sketch `sketch` (a feature id), with their real outlines: where a
    /// circle crosses a rectangle, the pieces each region is made of, not the whole curves.
    pub fn sketch_profiles(&self, sketch: u64) -> Result<Vec<ProfileOutline>, CraftError> {
        let session = self.lock()?;
        let state = session.model.state();
        let Some(ss) = state.sketch(sketch) else {
            return Ok(Vec::new());
        };
        Ok(ss
            .profiles
            .iter()
            .enumerate()
            .map(|(i, p)| ProfileOutline {
                index: i as u32,
                loops: std::iter::once(&p.region.outer).chain(&p.region.holes).map(sample_loop).collect(),
            })
            .collect())
    }

    /// Every planar curve of sketch `sketch` (a feature id), sampled by the engine itself, so
    /// the app draws free-form curves exactly where the solver has them.
    pub fn sketch_curves(&self, sketch: u64) -> Result<Vec<SketchCurveLine>, CraftError> {
        let session = self.lock()?;
        let state = session.model.state();
        let Some(ss) = state.sketch(sketch) else {
            return Ok(Vec::new());
        };
        let sk = &ss.sketch;
        Ok(sk
            .curves
            .iter()
            .enumerate()
            .map(|(i, c)| {
                let pts = sk.polyline(i);
                let mut points = Vec::with_capacity(pts.len() * 2);
                for p in pts {
                    points.push(p.x as f32);
                    points.push(p.y as f32);
                }
                SketchCurveLine {
                    id: c.id.clone(),
                    construction: c.construction,
                    points,
                }
            })
            .collect())
    }

    /// The 3D curves of sketch `sketch` (a feature id): curves projected onto faces, included
    /// edges and drawn 3D curves, each as a flat [x, y, z, …] polyline in world millimetres.
    pub fn sketch_wires(&self, sketch: u64) -> Result<Vec<Vec<f32>>, CraftError> {
        let session = self.lock()?;
        let state = session.model.state();
        let Some(ss) = state.sketch(sketch) else {
            return Ok(Vec::new());
        };
        Ok(ss
            .sketch
            .wires
            .iter()
            .filter(|w| w.pts.len() >= 2)
            .map(|w| {
                let mut out = Vec::with_capacity(w.pts.len() * 3);
                for p in &w.pts {
                    push3(&mut out, p.x, p.y, p.z);
                }
                out
            })
            .collect())
    }

    /// The feature timeline, in order.
    pub fn timeline(&self) -> Result<Vec<TimelineItem>, CraftError> {
        let session = self.lock()?;
        Ok(session
            .doc
            .features
            .iter()
            .map(|f| TimelineItem {
                id: f.id,
                name: f.name.clone(),
                kind: f.kind.type_name().to_owned(),
                suppressed: f.suppressed,
            })
            .collect())
    }

    /// The folders of the feature history.
    pub fn timeline_groups(&self) -> Result<Vec<TimelineGroupItem>, CraftError> {
        let session = self.lock()?;
        Ok(session
            .doc
            .timeline_groups
            .iter()
            .map(|g| TimelineGroupItem {
                id: g.id.to_string(),
                name: g.name.clone(),
                parent: g.parent.map(|p| p.to_string()),
                features: g.features.clone(),
            })
            .collect())
    }

    /// The top component's body folder: its saved order and groups.
    pub fn body_browser(&self) -> Result<BodyBrowser, CraftError> {
        use solidcraft_engine::doc::BrowserEntry;
        let session = self.lock()?;
        let key = |e: &BrowserEntry| match e {
            BrowserEntry::Group(id) => format!("#{id}"),
            BrowserEntry::Item(k) => k.clone(),
        };
        let doc = &session.doc;
        Ok(BodyBrowser {
            order: doc.browser_order.get("0/bodies").into_iter().flatten().map(key).collect(),
            groups: doc
                .browser_groups
                .iter()
                .filter(|g| g.component == 0 && g.folder == "bodies")
                .map(|g| BodyGroupItem {
                    id: g.id.to_string(),
                    name: g.name.clone(),
                    parent: g.parent.map(|p| p.to_string()),
                    entries: g.items.iter().map(key).collect(),
                })
                .collect(),
        })
    }

    /// The construction planes, axes and points of the timeline, as evaluated now.
    pub fn construction_geometry(&self) -> Result<Vec<ConstructionItem>, CraftError> {
        let session = self.lock()?;
        let v = |p: cad_values::Vec3| vec![p.x as f32, p.y as f32, p.z as f32];
        let mut out = Vec::new();
        for (id, name, plane) in solidcraft_engine::view::construction_planes(&session) {
            let visible = session.construction_visible(&name);
            out.push(ConstructionItem {
                id,
                name,
                kind: "plane".into(),
                origin: v(plane.origin),
                dir_x: v(plane.x),
                dir_y: v(plane.y),
                visible,
            });
        }
        for (id, name, origin, dir) in solidcraft_engine::view::construction_axes(&session) {
            let visible = session.construction_visible(&name);
            out.push(ConstructionItem {
                id,
                name,
                kind: "axis".into(),
                origin: v(origin),
                dir_x: v(dir),
                dir_y: Vec::new(),
                visible,
            });
        }
        for (id, name, at) in solidcraft_engine::view::construction_points(&session) {
            let visible = session.construction_visible(&name);
            out.push(ConstructionItem {
                id,
                name,
                kind: "point".into(),
                origin: v(at),
                dir_x: Vec::new(),
                dir_y: Vec::new(),
                visible,
            });
        }
        Ok(out)
    }

    /// The construction geometry there would be after `command` with `params_json`, run on a
    /// scratch copy as the live preview runs (nothing changes): every plane, axis and point,
    /// the new ones included, so the app can draw what a construction tool will make.
    pub fn preview_construction(&self, command: String, params_json: String) -> Result<Vec<ConstructionItem>, CraftError> {
        let params = parse_json(&params_json)?;
        let session = self.lock()?;
        let preview = session.preview_visible_world(&[(command, params)])?;
        let v = |p: cad_values::Vec3| vec![p.x as f32, p.y as f32, p.z as f32];
        Ok(preview
            .after
            .construct
            .iter()
            .map(|c| {
                let (kind, origin, dir_x, dir_y) = match &c.geom {
                    solidcraft_engine::doc::construct::ConstructGeom::Plane(p) => ("plane", v(p.origin), v(p.x), v(p.y)),
                    solidcraft_engine::doc::construct::ConstructGeom::Axis { origin, dir } => ("axis", v(*origin), v(*dir), Vec::new()),
                    solidcraft_engine::doc::construct::ConstructGeom::Point(p) => ("point", v(*p), Vec::new(), Vec::new()),
                };
                ConstructionItem {
                    id: c.feature,
                    name: c.name.clone(),
                    kind: kind.into(),
                    origin,
                    dir_x,
                    dir_y,
                    visible: true,
                }
            })
            .collect())
    }

    /// Every registered command.
    pub fn commands(&self) -> Result<Vec<CommandEntry>, CraftError> {
        ensure_installed()?;
        Ok(solidcraft_engine::command_specs()
            .into_iter()
            .map(|c| CommandEntry {
                id: c.id.to_owned(),
                label: c.label.to_owned(),
                tab: c.tab.to_owned(),
                panel: c.panel.to_owned(),
                icon: c.icon.to_owned(),
                undoable: c.undoable,
            })
            .collect())
    }
}

/// SolidCraft's default body grey, for a body without a colour of its own.
const DEFAULT_BODY_COLOR: [f32; 3] = [0.72, 0.74, 0.77];

/// The upstream SolidCraft engine's version, shown in the app's About screen.
#[uniffi::export]
pub fn engine_version() -> String {
    env!("SOLIDCRAFT_ENGINE_VERSION").to_owned()
}

/// SolidCraft's licence texts, for the app's licences screen.
#[derive(uniffi::Record)]
pub struct EngineLicences {
    pub notice: String,
    pub mit: String,
    pub apache: String,
    /// Every crate and font SolidCraft lists, with their licences (about 1 MB).
    pub third_party: String,
}

/// The texts of the SolidCraft revision this library was built from.
#[uniffi::export]
pub fn engine_licences() -> EngineLicences {
    use solidcraft_engine::licences;
    EngineLicences {
        notice: licences::NOTICE.to_owned(),
        mit: licences::LICENSE_MIT.to_owned(),
        apache: licences::LICENSE_APACHE.to_owned(),
        third_party: licences::THIRD_PARTY.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// An unchanged body still counts: otherwise a design grows past the limit one body at a
    /// time, unnoticed, and then shows nothing when it is opened again.
    #[test]
    fn the_triangle_limit_counts_unchanged_bodies() {
        let e = CraftEngine::new_design(String::new()).unwrap();
        for x in [0, 50] {
            let p = json!({"length": 10, "width": 10, "height": 10, "center": [x, 0, 5], "operation": "new"});
            e.execute("solid.box".into(), p.to_string()).unwrap();
        }
        let meshes = e.display_meshes().unwrap();
        assert_eq!(meshes.len(), 2);
        let total: usize = meshes.iter().map(|m| m.triangle_faces.len()).sum();
        let first = std::collections::HashMap::from([(meshes[0].name.clone(), meshes[0].fingerprint)]);
        let session = e.lock().unwrap();
        assert_eq!(meshes_delta(&session, &first, total).unwrap().upserts.len(), 1);
        let none = std::collections::HashMap::new();
        for known in [&first, &none] {
            assert!(
                matches!(meshes_delta(&session, known, total - 1), Err(CraftError::TooLarge { .. })),
                "refused alike with a body already known and on reopening"
            );
        }
    }
}
