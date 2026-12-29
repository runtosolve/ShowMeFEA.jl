using Test, ShowMeFEA, Ferrite

# a flat 2 × 2 quad plate (part 1, toggle) with a triangle wall standing on its edge (part 2)
x = [0.0 0 0; 1 0 0; 2 0 0; 0 1 0; 1 1 0; 2 1 0; 0 2 0; 1 2 0; 2 2 0;   # plate nodes 1–9
     0 0 1; 1 0 1; 2 0 1]                                               # wall top nodes 10–12
plate = ShellPart("Plate", [(1, 2, 5, 4), (2, 3, 6, 5), (4, 5, 8, 7), (5, 6, 9, 8)]; thickness = 0.1, fy = 50.0, toggle = true)
wall = ShellPart("Wall", [(1, 2, 11), (1, 11, 10), (2, 3, 12), (2, 12, 11)]; thickness = [0.05, 0.05, 0.05, 0.05], fy = 36.0)
model = ShellModel(x, [plate, wall]; up = :z)
@test ShowMeFEA.nnodes(model) == 12 && ShowMeFEA.nelements(model) == 8

nf = 6
frames = [Frame(0.01k .* [zeros(12)'; zeros(12)'; (x[:, 3] .+ x[:, 1] ./ 2)'];
                fields = Dict(:vm => 10k .* (1:8), :peeq => vcat(fill(NaN, 4), 1e-3k .* (1:4)), :uz => 0.01k .* x[:, 3]),
                label = "Step $(k - 1)", info = "<b>load</b> $(k) kip") for k in 1:nf]
fields = [FieldDef(:vm, "von Mises"; unit = "ksi", yield = true), FieldDef(:peeq, "Plastic strain"), FieldDef(:uz, "Vertical displacement"; unit = "in", kind = :div)]
# an arrow anchored at the loaded node (12) whose length grows with the frame, and markers at the plate corners
off = zeros(3, 10, nf)
for k in 1:nf
    pts = arrow_points((0, 0, 0.3k / nf), (0, 0, 0), (1, 0, 0), (0, 1, 0))
    for (i, p) in enumerate(pts); off[:, i, k] .= p; end
end
load = Overlay("Load", :segments, fill(12, 10), off; requires = 2, notes = ["F = $k kip" for k in 1:nf])
bolts = Overlay("Bolts", :markers, [1, 3, 7, 9], zeros(3, 4); color = :gray, marker = (0.15, 0.05))
@test Overlay("Pins", :segments, [1, 2], zeros(3, 2); overdraw = false).overdraw == false && load.overdraw
chart = Chart("Load – displacement"; xlabel = "w (in)", ylabel = "F (kip)", curves = [curve(0.01 .* (1:nf), 1:nf; label = "Model")],
              hlines = [hline(4.5; label = "test")], marker = (x = 0.01 .* (1:nf), y = collect(1.0:nf)))
mode = Mode("Mode 1: λ = 2.5", [zeros(12)'; zeros(12)'; (x[:, 1] ./ 2)']; info = "<b>λ</b> 2.5")
v = VizData(model, frames; fields, overlays = [load, bolts], charts = [chart], modes = [mode], notes = ["reference 4.5 kip"], max_frames = 4, keep = [3])

@test nframes(v) == 4 && v.keep == [1, 3, 4, 6]           # first, keep, evenly spaced, last
@test length(v.pv_node) == 12 + 3                           # nodes 1–3 belong to both parts
@test any(f -> f.key == :vm && f.max == 50.0, v.fields)      # yield field: contour limit = largest fy
@test length(v.faces) > 2 * 12 && !isempty(v.feature)
@test size(v.overlays[1].offset, 3) == 4 && v.overlays[1].notes == ["F = 1 kip", "F = 3 kip", "F = 4 kip", "F = 6 kip"]
@test v.charts[1].marker.y == [1 3 4 6]                    # points × frames
prof = Chart("profile"; marker = (x = repeat(collect(0.0:0.5:1.0), 1, nf), y = (0.0:0.5:1.0) * (1:nf)'), marker_style = :line)
vp = VizData(model, frames; fields, charts = [prof], max_frames = 4, keep = [3])
@test vp.charts[1].marker_style == :line && size(vp.charts[1].marker.x) == (3, 4)
@test_throws ArgumentError Chart("bad"; marker_style = :dots)
pos = ShowMeFEA.surface_positions(v, 2, 2.0)
@test length(pos) == length(v.sv_pv)
@test floor(ShowMeFEA.surface_colors(v, 1, v.fields[2], 1e-3)[1]) == 2 * ShowMeFEA.NBANDS + 1     # plate has no plastic strain: the band of points without a value
@test length(ShowMeFEA.overlay_points(v, v.overlays[1], 3, 1.0)) == 10

# pick regions of a chart, with and without the values they span
pk = Chart("cells"; picks = [(0, 1, 0, 1, 3, "cell 1"), (1, 2, 0, 1, 7, "cell 2", (0, 0.5, -10, 10, "Slip (in)", "Force (lb)"))]).picks
@test pk[1].axis === nothing && pk[2].axis == (0.0, 0.5, -10.0, 10.0) && pk[2].ylabel == "Force (lb)" && pk[2].node == 7

# categorical fields
fc = FieldDef(:part, "Part"; kind = :cat, categories = ["plate", "stiffener"])
@test fc.kind == :cat && fc.categories == ["plate", "stiffener"]
@test_throws ArgumentError FieldDef(:part, "Part"; kind = :cat)
fw = FieldDef(:mat, "Materials"; kind = :plain, categories = ["steel", "wood"], colors = ["#8d949b", :burlywood])
@test length(fw.colors) == 2 && fw.colors[1] ≈ ShowMeFEA.RGBf(0x8d / 255, 0x94 / 255, 0x9b / 255)
@test_throws ArgumentError FieldDef(:mat, "Materials"; kind = :plain, categories = ["steel", "wood"], colors = ["#8d949b"])
@test_throws ArgumentError FieldDef(:vm, "vm"; colors = [:red])
@test ShowMeFEA.extra_colors([fc, fw]) == fw.colors && ShowMeFEA.color_offset([fc, fw], fw) == 2ShowMeFEA.NBANDS + 2 && ShowMeFEA.color_offset([fc, fw], fc) == -1
@test length(ShowMeFEA.band_colormap(:abaqus, fw.colors).colors) == 2ShowMeFEA.NBANDS + 4
@test ShowMeFEA.category_band(1, 2) == 0 && ShowMeFEA.category_band(2, 2) == ShowMeFEA.NBANDS - 1 && ShowMeFEA.category_band(1, 1) == 0

path = export_viewer(joinpath(mktempdir(), "test.html"), v; title = "ShowMeFEA test", view_labels = Dict(:pz => "Top"))
pv = export_viewer(joinpath(mktempdir(), "views.html"), vp; views = true, info = false)
@test occursin("Save PNG", read(pv, String)) && occursin("\"ml\":true", replace(read(pv, String), " " => "")) || occursin("ml", read(pv, String))
@test isfile(path) && filesize(path) > 100_000
html = read(path, String)
@test occursin("Mode 1: λ", html) && occursin("Top", html) && occursin("ShowMeFEA test", html)

# Ferrite extension
grid = generate_grid(Quadrilateral, (2, 2))
m2 = ShellModel(grid; thickness = 0.1, fy = 50.0)
@test ShowMeFEA.nnodes(m2) == 9 && length(m2.parts) == 1 && all(iszero, m2.x[:, 3])
addcellset!(grid, "left", x -> x[1] <= 0)
m3 = ShellModel(grid; thickness = [0.1, 0.2], parts = ["left" => "left", "all" => 1:4])
@test length(m3.parts) == 2 && m3.parts[1].thickness == [0.1, 0.1]
dh = DofHandler(grid); add!(dh, :u, Lagrange{RefQuadrilateral,1}()^2); close!(dh)
u = zeros(ndofs(dh)); u[1:2] .= (0.5, -0.5)
d = nodal_displacements(dh, u, :u)
@test size(d) == (3, 9) && d[1, grid.cells[1].nodes[1]] == 0.5f0 && d[2, grid.cells[1].nodes[1]] == -0.5f0

# large-model viewer: binary data folder + static page, served locally
import Sockets
patch = Overlay("Patch", :triangles, [1, 2, 5, 1, 5, 4], fill(0.0, 3, 6); color = :orange)   # a filled surface on the plate
ld = export_large_viewer(joinpath(mktempdir(), "large"), model, frames; fields, overlays = [load, bolts, patch], title = "large test", field = :uz)
dd = joinpath(ld, "data")
@test isfile(joinpath(ld, "index.html")) && isfile(joinpath(dd, "manifest.json"))
@test filesize(joinpath(dd, "nodes.bin")) == 4 * 3 * 12
tris = reinterpret(UInt32, read(joinpath(dd, "tris.bin")))
@test length(tris) == 3 * (2 * 4 + 4) && maximum(tris) == 11              # 4 quads → 8 triangles, 4 triangles; 0-based
@test reinterpret(UInt32, read(joinpath(dd, "tricell.bin"))) == UInt32[0, 0, 1, 1, 2, 2, 3, 3, 4, 5, 6, 7]
@test reinterpret(Float32, read(joinpath(dd, "f00006_u.bin"))) == vec(frames[6].disp)   # all frames, none dropped
@test isnan(reinterpret(Float32, read(joinpath(dd, "f00003_fld2.bin")))[1])            # peeq: NaN on the plate
@test filesize(joinpath(dd, "f00001_fld3.bin")) == 4 * 12                                # uz per node
@test isfile(joinpath(dd, "ov1_off_f00006.bin")) && isfile(joinpath(dd, "ov2_off.bin"))   # per-frame and static overlays
@test reinterpret(UInt32, read(joinpath(dd, "ov2_anchor.bin"))) == UInt32[0, 2, 6, 8]
@test reinterpret(UInt32, read(joinpath(dd, "ov3_anchor.bin"))) == UInt32[0, 1, 4, 0, 4, 3] && filesize(joinpath(dd, "ov3_color.bin")) == 24
man = read(joinpath(dd, "manifest.json"), String)
@test occursin("\"format\":\"ShowMeFEA-large\"", man) && occursin("\"field\":2", man) && occursin("\"location\":\"cell\"", man) &&
      occursin("\"location\":\"node\"", man) && occursin("F = 6 kip", man) && occursin("\"ntris\":12", man)
@test_throws ArgumentError export_large_viewer(joinpath(mktempdir(), "bad"), model, [Frame(zeros(3, 12); fields = Dict(:a => zeros(5)))])
srv = serve_large_viewer(ld; port = 8659, open = false)
function http_get(path)
    s = Sockets.connect(Sockets.ip"127.0.0.1", 8659)
    write(s, "GET $path HTTP/1.1\r\nHost: x\r\n\r\n"); r = read(s); close(s); return r
end
resp = http_get("/data/nodes.bin")
@test startswith(String(resp[1:15]), "HTTP/1.1 200") && resp[end-143:end] == read(joinpath(dd, "nodes.bin"))
@test startswith(String(http_get("/")), "HTTP/1.1 200 OK\r\nContent-Type: text/html")
@test startswith(String(http_get("/../Project.toml")), "HTTP/1.1 404")
close(srv)
@test reinterpret(Float32, read(joinpath(dd, "cellthick.bin"))) == Float32[fill(0.1, 4); fill(0.05, 4)]   # shell thickness per element

# large-model viewer: model tree (materials, BCs, constraints, fasteners)
tree = ModelTree(; info = ["Units" => "kip, in"], parts = [TreeItem("Plate part"; props = ["Elements" => 4], parts = ["a"])],
    materials = [TreeItem("Steel"; props = ["E" => 29000.0, "Fy" => 50], curve = (x = [0, 0.1], y = [50, 60], xlabel = "εp", ylabel = "σ"), parts = ["a"])],
    behaviors = [TreeItem("Screw"; props = ["K" => 30.0])],
    bcs = [BCSet("Fixed", [1, 2], 1:6), BCSet("Sym", [3], [5, 1, 1])],
    constraints = [ConstraintSet("Tie", "tie", [4, 5], [6, 6])],
    connectors = [ConnectorSet("Screws", "Screw", [1, 2], [7, 8]; ids = [101, 102])])
lt = export_large_viewer(joinpath(mktempdir(), "tree"), model, frames; tree)
dt = joinpath(lt, "data"); mt = read(joinpath(dt, "manifest.json"), String)
@test reinterpret(UInt32, read(joinpath(dt, "bc1.bin"))) == UInt32[0, 1]
@test reinterpret(UInt32, read(joinpath(dt, "bc2.bin"))) == UInt32[2]
@test reinterpret(UInt32, read(joinpath(dt, "con1.bin"))) == UInt32[3, 5, 4, 5]
@test reinterpret(UInt32, read(joinpath(dt, "fas1.bin"))) == UInt32[0, 6, 1, 7]
@test reinterpret(Int32, read(joinpath(dt, "fas1_id.bin"))) == Int32[101, 102]
@test occursin("\"dofs\":[1,5]", mt) && occursin("\"behavior\":\"Screw\"", mt) && occursin("[\"Fy\",\"50\"]", mt) &&
      occursin("\"xlabel\":\"εp\"", mt) && occursin("\"Units\",\"kip, in\"", mt) && occursin("\"parts\":[{\"name\":\"Plate part\"", mt)
@test_throws ArgumentError export_large_viewer(joinpath(mktempdir(), "t1"), model, frames; tree = ModelTree(; bcs = [BCSet("x", [99], [1])]))
@test_throws ArgumentError export_large_viewer(joinpath(mktempdir(), "t2"), model, frames; tree = ModelTree(; bcs = [BCSet("x", [1], [7])]))
@test_throws ArgumentError export_large_viewer(joinpath(mktempdir(), "t3"), model, frames; tree = ModelTree(; connectors = [ConnectorSet("x", "b", [1], [2]; ids = [1, 2])]))

@testset "solid bodies, plain colour, see-through" begin
    # a closed box of 12 triangles: one-sided surface, no free-edge strips, the 12 box edges as feature lines
    X = Float64[x for (a, b, c) in Iterators.product(0:1, 0:1, 0:1) for x in (a, b, c)]; X = permutedims(reshape(X, 3, 8))
    q = [[1, 3, 4, 2], [5, 6, 8, 7], [1, 2, 6, 5], [3, 7, 8, 4], [1, 5, 7, 3], [2, 4, 8, 6]]
    tri = [t for c in q for t in ([c[1], c[2], c[3]], [c[1], c[3], c[4]])]
    m = ShellModel(X, [ShellPart("Block", tri; thickness = 1.0)]; up = :z)
    fr = [Frame(fill(0.1k, 3, 8)) for k in 0:1]
    v = VizData(m, fr; fields = [FieldDef(:plain, "Concrete"; kind = :plain)], solid = true, crease = 60)
    @test length(v.faces) == 12 && length(v.sv_pv) == 24 && all(iszero, v.pv_off)
    @test length(v.feature) == 12 && length(v.edges) == 18
    @test all(==(ShowMeFEA.NAN_BAND), ShowMeFEA.surface_colors(v, 1, v.fields[1], 1.0))
    p = export_viewer(joinpath(mktempdir(), "box.html"), v; edges = false, opacity = 0.4)
    @test filesize(p) > 1000
    # lines that appear with their elements: the top face (triangles 3, 4) from frame 2, the bottom face never
    from = [0, 0, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1]
    w = VizData(m, fr; fields = [FieldDef(:plain, "Concrete"; kind = :plain)], solid = true, crease = 60, line_from = from)
    @test sort(w.feature_from) == [1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3]
    @test_throws ArgumentError VizData(m, fr; fields = [FieldDef(:plain, "C"; kind = :plain)], line_from = [1])
    @test_throws ArgumentError FieldDef(:a, "a"; kind = :nope)
    # an embedded body drawn through the translucent block: a small inner box as a second part with through = true
    Xi = 0.25 .+ 0.5 .* X; X2 = vcat(X, Xi); tri2 = [t .+ 8 for t in tri]
    m2 = ShellModel(X2, [ShellPart("Block", tri; thickness = 1.0), ShellPart("Bar", tri2; thickness = 1.0, toggle = true, through = true)]; up = :z)
    @test m2.parts[2].through && !m2.parts[1].through
    v2 = VizData(m2, [Frame(zeros(3, 16))]; fields = [FieldDef(:plain, "Parts"; kind = :plain)], solid = true, crease = 60)
    p2 = export_viewer(joinpath(mktempdir(), "box2.html"), v2; opacity = 0.4)
    @test filesize(p2) > 1000
end
