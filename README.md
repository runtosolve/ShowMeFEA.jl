# ShowMeFEA.jl

Interactive 3D viewer for shell finite element results. One Julia call turns a mesh, the step-by-step
displacements and the element or nodal fields into

* a **standalone HTML page** (`export_viewer`) that runs without Julia or an internet connection: step slider and
  play, contour selector with banded legend, deformation scale, mesh edges, undeformed outline, part and overlay
  toggles, buckling modes, charts that follow the step, preset views, box zoom, orbit/tilt buttons,
  an X-Y-Z triad whose letters always face the reader,
  chart regions (e.g. the cells of small multiples) that enlarge on hover and mark their node on click,
  orthographic toggle and PNG export;
* a **live page** served by Bonito/WGLMakie (`serve_viewer`);
* **still images** rendered with GLMakie (`render_image`): ambient occlusion, anti-aliasing, colour bar, charts;
* a **large-model folder** (`export_large_viewer`, `serve_large_viewer`): a WebGL2 page and binary data files,
  for models too big for one HTML file (see [Large models](#large-models-srclargejl)).

Shells are drawn with their thickness (two surfaces offset by half the thickness along the nodal normals, free
edges closed), so the "top" and "bottom" surface values of a shell can be shown on their own faces. All per-step
data are precomputed and quantized once; the page is one file and every control runs in the browser.

## Install

```julia
] dev /path/to/ShowMeFEA        # or ] add https://github.com/runtosolve/ShowMeFEA.jl
```

## Use

```julia
using ShowMeFEA

# mesh: node coordinates (nn × 3) and one or more parts of triangles / quadrilaterals
plate = ShellPart("Plate", conn_plate; thickness = 0.5, fy = 50.0, toggle = true)
wall  = ShellPart("Wall",  conn_wall;  thickness = t_per_element, fy = 36.0, normals = n_per_element)
model = ShellModel(x, [plate, wall]; up = :z)         # up: vertical axis of the camera (:y or :z)

# results: one Frame per step, displacements 3 × nn, fields per element (all parts in order) or per node
frames = [Frame(disp[k]; fields = Dict(:vm_top => ..., :vm_bot => ..., :peeq => ...),
                label = "Step $k", info = "<b>M</b> $(M[k]) kip-in") for k in 1:nsteps]
fields = [FieldDef(:vm, "von Mises stress"; unit = "ksi", top = :vm_top, bot = :vm_bot, yield = true),
          FieldDef(:peeq, "Equivalent plastic strain"),
          FieldDef(:uz, "Vertical displacement"; unit = "in", kind = :div)]
# kind = :cat is a categorical field: values are category numbers 1 … n, drawn one colour each with the names in the legend,
# e.g. FieldDef(:part, "Part"; kind = :cat, categories = ["plate", "stiffener"]) or, with your own colors,
#      FieldDef(:mat, "Materials"; kind = :plain, categories = ["steel", "wood"], colors = ["#8d949b", "#dcb882"])

# optional: overlays anchored to nodes (loads, bolts), charts, buckling modes, legend notes
load  = Overlay("Load", :segments, anchors, offsets; notes = per_step_html)   # offsets 3 × npts (× nsteps)
# segments are drawn over the model (overdraw = true); overdraw = false hides them behind it, for fasteners inside a body
chart = Chart("Moment – rotation"; xlabel = "θ (rad)", ylabel = "M (kip-in)",
              curves = [curve(θ, M; label = "Model")], hlines = [hline(Mtest; label = "test")],
              marker = (x = θ, y = M))                                        # the current step's point
# marker = (x = X, y = Y) with X, Y of size points × steps and marker_style = :line draws, at each step, the
# points of that step joined in order: a curve that changes with the step (a stress profile, say)
modes = [Mode("Mode 1: Mcr = 70.4 kip-in", φ1; info = "<b>Mcr</b> 70.4 kip-in")]

v = VizData(model, frames; fields, overlays = [load], charts = [chart], modes, max_frames = 40, keep = [i_peak])
export_viewer("model.html", v; title = "My model", view_labels = Dict(:pz => "Top"))   # views = true: view/zoom/orbit buttons; info = false: no line under the figure
render_image("model_peak.png", v, 12; field = :vm, charts = true)
serve_viewer(v; port = 8642)
```

`arrow_points` and `arc_points` build the point lists of force arrows and moment arcs for overlays. The page
accepts an initial state in the URL hash (`#frame=12&field=peeq&scale=5&view=mz&persp=0`, `#model=m1` for a mode).

### Ferrite

With `using Ferrite`, `ShellModel(grid; thickness, fy, parts = ["Plate" => "plate_cells", ...])` builds the model
from a `Grid` of `Triangle`/`Quadrilateral` cells and `nodal_displacements(dh, u, :u)` extracts the translations of a
nodal vector field from a `DofHandler` solution.

## Large models (`src/large.jl`)

`export_viewer` puts all data inside one HTML file as text, and a browser cannot open a page beyond a few hundred
MB (one JavaScript string is limited to ~537 M characters). For models of millions of elements, or many steps,
`export_large_viewer` writes a folder instead: a small page (`index.html`, the same for every model) and `data/`
with raw binary arrays (geometry once, then one file per step for displacements and each field). The page draws
with plain WebGL2 (no libraries, no internet) and loads only the step on screen.

```julia
dir = export_large_viewer("my_model", model, frames; fields, overlays, title = "Plate", field = :vm)
server = serve_large_viewer(dir)        # local web server on 127.0.0.1:8650, opens the browser; close(server) stops it
```

Without Julia, double-click `index.html` and choose (or drop) the model folder; the files are read on that
computer only. The folder can be zipped and sent. It takes the same `ShellModel`, `Frame`s, `FieldDef`s and
`Overlay`s as `VizData`, and keeps every frame. The page has:
* steps (slider, play), the contour fields, "Part colours" and "Plain", min/max limits;
* the deformation scale, feature edges or all element edges, an opacity slider (see-through shells, to look at the
  beams, fasteners and constraints behind them, and at parts made with `through = true`, such as an anchor embedded
  in a solid body), shell thickness (plates of the element thickness, × a
  factor), views and perspective/parallel projection, a global X/Y/Z triad, a section plane;
* a part list with a filter, overlays (each can be drawn "on top", seen through the shells), a click on an element for
  its values, double-click to centre, the wheel zooms to the surface point under the cursor, and PNG export.

An optional model tree (`tree = ModelTree(...)`) adds an Abaqus/CAE-style panel: model summary, parts, materials (with a
curve such as the plastic table), sections, steps, loads, boundary conditions, constraints, fasteners and connector
behaviors (with their backbone). Boundary conditions are drawn as symbols (a cone per restrained translation, a
double cone per restrained rotation), constraints and fasteners as lines or dots; each set can be shown, hidden or
drawn on top. A click on a tree item, or on a fastener in the model, highlights it and lists its properties. The Contour
menu also has Abaqus-style colour codes: by part instance, part, material, section or load (from the `parts` named by
those tree items), with a legend of the groups (`#field=material`, `apart`, `section`, `load`, `instances`).

```julia
tree = ModelTree(; info = ["Units" => "kip, in"],
    materials  = [TreeItem("Steel"; props = ["E (ksi)" => 29000, "Fy (ksi)" => 50], curve = (x = εp, y = σ, xlabel = "εp", ylabel = "σ"), parts = ["plate"])],
    behaviors  = [TreeItem("Screw"; props = ["K (kip/in)" => 30], curve = (x = slip, y = force))],
    bcs        = [BCSet("Fixed base", base_nodes, 1:6)],                 # dofs 1–3 U1–U3, 4–6 UR1–UR3
    constraints = [ConstraintSet("Tie", "tie", slave_nodes, slave_nodes)],
    connectors = [ConnectorSet("Screws", "Screw", node_a, node_b; ids = labels)])
export_large_viewer("my_model", model, frames; fields, tree)
```

Charts, buckling modes and the top/bottom surface fields of `export_viewer` are not in this page. The URL
hash sets the start state: `#frame=3&field=vm&view=pz&scale=10&edges=mesh&persp=0&thick=1` (`field=parts` or `plain`;
`target=x,y,z&zoom=10` for a close-up; `yaw=-150&pitch=14` (degrees) for the view direction; `opacity=0.4` for see-through shells; `sel=bc:0`, `mat:1`, `part:3`, `fasset:0`, `fas:0:17` or `model` selects a tree
item, 0-based; `bc=1`, `con=1`, `fas=1` show all boundary conditions, constraints or fasteners, which start hidden; `=0` hides them).

## Notes

* Fields are quantized to 16 bits per value and step; `NaN` marks "no value" (drawn grey).
* `max_frames` thins the frames kept for the page (the charts use every step); pass the indices that must stay
  (peak, end of a load stage) in `keep`.
* The export writes to a temporary file first and then copies it, which avoids time-outs on cloud-synced folders.

## Checking an exported page without a browser window

`dev/devtools_shot.py` drives headless Chrome over the DevTools protocol (needs the `websockets` Python package): it
loads an exported page, waits until the model has rendered, optionally runs JavaScript against `window.__smf`
(the page's state: `el` controls, `D` data, `cam` camera helpers) and saves a screenshot.

```sh
python3 dev/devtools_shot.py model.html shot.png "window.__smf.cam.view(...window.__smf.cam.presets.mz)"
```
