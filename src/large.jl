# ---- large-model viewer --------------------------------------------------------------------------
#
# An addition in its own file: `export_viewer` puts all data inside one HTML page as text, which a
# browser cannot open beyond a few hundred MB (one JavaScript string is limited to ~537 M characters).
# `export_large_viewer` writes instead a small page (`index.html`, the same file for every model) and a
# `data/` folder of raw little-endian binary arrays: the geometry once, and one file per frame for the
# displacements and per field. The page draws with plain WebGL2 (no libraries, no internet): node
# coordinates, displacements and field values sit in GPU textures, so a new step uploads one array
# instead of rebuilding the mesh, and only the step on screen is in memory. Open it by
#   * `serve_large_viewer(dir)` (a local web server started from Julia; the page loads its data), or
#   * double-clicking `index.html` and dropping the model folder (or `data/`) on the page.
# The folder can be zipped and sent: it needs only a browser.
# -----------------------------------------------------------------------------------------------

const LARGE_TEMPLATE = joinpath(@__DIR__, "large_viewer.html")
const NO_ANCHOR = typemax(UInt32)

# ---- minimal JSON writer (the manifest) --------------------------------------------------------
_json(io, x::Nothing) = print(io, "null")
_json(io, x::Bool) = print(io, x ? "true" : "false")
_json(io, x::Integer) = print(io, x)
_json(io, x::Real) = isfinite(x) ? print(io, repr(Float64(x))) : print(io, "null")
_json(io, x::Symbol) = _json(io, String(x))
function _json(io, s::AbstractString)
    print(io, '"')
    for c in s
        c == '"' ? print(io, "\\\"") : c == '\\' ? print(io, "\\\\") : c == '\n' ? print(io, "\\n") :
        c < ' ' ? print(io, "\\u", string(UInt16(c), base = 16, pad = 4)) : print(io, c)
    end
    print(io, '"')
end
function _json(io, v::Union{AbstractVector,Tuple})
    print(io, '[')
    for (i, x) in enumerate(v)
        i > 1 && print(io, ',')
        _json(io, x)
    end
    print(io, ']')
end
function _json(io, d::Union{AbstractDict,NamedTuple})
    print(io, '{')
    for (i, (k, x)) in enumerate(pairs(d))
        i > 1 && print(io, ',')
        _json(io, String(k)); print(io, ':'); _json(io, x)
    end
    print(io, '}')
end

_writebin(path, a::AbstractArray) = open(io -> write(io, htol.(vec(collect(a)))), path, "w")

# ---- model tree (Abaqus-style: parts, materials, sections, steps, loads, BCs, constraints, fasteners) ------------

"""
    TreeItem(name; props = Pair[], curve = nothing, parts = String[], color = nothing)

One entry of the model tree (a material, section, step, load or connector behavior): `props` are `label => value`
pairs listed when the entry is selected, `curve = (x = ..., y = ..., xlabel = "", ylabel = "")` an optional chart
(e.g. a plastic stress-strain table or a fastener backbone), `parts` the names of the parts it applies to
(highlighted when it is selected), `color` its colour in the colour codes (default: a CAE-style palette).
"""
struct TreeItem
    name::String
    props::Vector{Pair{String,String}}
    curve::Any
    parts::Vector{String}
    color::Any
end
TreeItem(name::AbstractString; props = Pair[], curve = nothing, parts = String[], color = nothing) =
    TreeItem(String(name), Pair{String,String}[String(k) => (v isa AbstractString ? String(v) : _fmtval(v)) for (k, v) in props],
             curve === nothing ? nothing : (x = Float64.(collect(curve.x)), y = Float64.(collect(curve.y)),
                                           xlabel = String(get(curve, :xlabel, "")), ylabel = String(get(curve, :ylabel, ""))),
             String.(collect(parts)), color)
_fmtval(v::Real) = isinteger(v) && abs(v) < 1e15 ? string(Int(v)) : string(round(v; sigdigits = 5))
_fmtval(v) = string(v)

"""
    BCSet(name, nodes, dofs)

A boundary condition: the model nodes `nodes` (1-based) are restrained in the degrees of freedom `dofs` (1–3
translations U1–U3, 4–6 rotations UR1–UR3). Drawn as Abaqus-style symbols: a cone along each restrained
translation, a double cone along each restrained rotation axis.
"""
struct BCSet
    name::String
    nodes::Vector{Int32}
    dofs::Vector{Int}
end
BCSet(name::AbstractString, nodes, dofs) = BCSet(String(name), Int32.(collect(nodes)), sort!(unique(Int.(collect(dofs)))))

"""
    ConstraintSet(name, kind, a, b)

A constraint (tie, rigid link, coupling, ply tie, ...): drawn as a line from node `a[i]` to node `b[i]` (a dot when
`a[i] == b[i]`, e.g. the tied slave nodes).
"""
struct ConstraintSet
    name::String
    kind::String
    a::Vector{Int32}
    b::Vector{Int32}
end
ConstraintSet(name::AbstractString, kind::AbstractString, a, b) = ConstraintSet(String(name), String(kind), Int32.(collect(a)), Int32.(collect(b)))

"""
    ConnectorSet(name, behavior, a, b; ids = 1:length(a), color = nothing)

Fasteners (connector elements) from node `a[i]` to node `b[i]`, with the connector behavior named `behavior` (a
`TreeItem` in `ModelTree(...).behaviors`). Each fastener can be clicked in the page; `ids` are the labels shown.
"""
struct ConnectorSet
    name::String
    behavior::String
    a::Vector{Int32}
    b::Vector{Int32}
    ids::Vector{Int32}
    color::Any
end
ConnectorSet(name::AbstractString, behavior::AbstractString, a, b; ids = 1:length(a), color = nothing) =
    ConnectorSet(String(name), String(behavior), Int32.(collect(a)), Int32.(collect(b)), Int32.(collect(ids)), color)

"""
    ModelTree(; info = Pair[], parts, materials, sections, steps, loads, behaviors, bcs, constraints, connectors)

The model tree of the large-model viewer (`export_large_viewer(...; tree)`), as in Abaqus/CAE: `info` general
`label => value` lines of the model; `parts` (the parts the instances are made from, as Abaqus parts), `materials`,
`sections`, `steps`, `loads`, `behaviors` are [`TreeItem`](@ref)s (their `parts` field names the drawn parts, i.e. the
instances, they apply to: the page can colour the model by part, material, section or load, like Abaqus' colour codes);
`bcs` [`BCSet`](@ref)s; `constraints` [`ConstraintSet`](@ref)s; `connectors` [`ConnectorSet`](@ref)s (fasteners).
"""
Base.@kwdef struct ModelTree
    info::Vector{Pair{String,String}} = Pair{String,String}[]
    parts::Vector{TreeItem} = TreeItem[]
    materials::Vector{TreeItem} = TreeItem[]
    sections::Vector{TreeItem} = TreeItem[]
    steps::Vector{TreeItem} = TreeItem[]
    loads::Vector{TreeItem} = TreeItem[]
    behaviors::Vector{TreeItem} = TreeItem[]
    bcs::Vector{BCSet} = BCSet[]
    constraints::Vector{ConstraintSet} = ConstraintSet[]
    connectors::Vector{ConnectorSet} = ConnectorSet[]
end

_item_json(t::TreeItem) = (name = t.name, props = [[k, v] for (k, v) in t.props], curve = t.curve, parts = t.parts,
                           color = t.color === nothing ? nothing : _rgba_hex(t.color))
_rgba_hex(c) = (q = RGBAf(to_color(c)); "#" * join(string(round(Int, 255 * clamp(v, 0, 1)), base = 16, pad = 2) for v in (q.r, q.g, q.b)))

function _write_tree(data, tree::ModelTree, nn)
    chk(v, what) = all(n -> 1 <= n <= nn, v) || throw(ArgumentError("$what: node id out of range"))
    bcs = []
    for (k, s) in enumerate(tree.bcs)
        chk(s.nodes, "BC $(s.name)"); all(d -> 1 <= d <= 6, s.dofs) || throw(ArgumentError("BC $(s.name): dofs must be 1–6"))
        _writebin(joinpath(data, "bc$(k).bin"), UInt32.(s.nodes .- 1))
        push!(bcs, (name = s.name, n = length(s.nodes), dofs = s.dofs))
    end
    cons = []
    for (k, s) in enumerate(tree.constraints)
        length(s.a) == length(s.b) || throw(ArgumentError("constraint $(s.name): a and b differ in length")); chk(s.a, s.name); chk(s.b, s.name)
        _writebin(joinpath(data, "con$(k).bin"), UInt32[v - 1 for i in eachindex(s.a) for v in (s.a[i], s.b[i])])
        push!(cons, (name = s.name, kind = s.kind, n = length(s.a)))
    end
    pal = ["#c0392b", "#1f77b4", "#2ca02c", "#9467bd", "#e377c2", "#8c564b", "#17becf", "#bcbd22", "#ff7f0e", "#7f7f7f"]
    fas = []
    for (k, s) in enumerate(tree.connectors)
        length(s.a) == length(s.b) == length(s.ids) || throw(ArgumentError("connectors $(s.name): a, b, ids differ in length")); chk(s.a, s.name); chk(s.b, s.name)
        _writebin(joinpath(data, "fas$(k).bin"), UInt32[v - 1 for i in eachindex(s.a) for v in (s.a[i], s.b[i])])
        _writebin(joinpath(data, "fas$(k)_id.bin"), s.ids)
        push!(fas, (name = s.name, behavior = s.behavior, n = length(s.a), color = s.color === nothing ? pal[mod1(k, length(pal))] : _rgba_hex(s.color)))
    end
    return (info = [[k, v] for (k, v) in tree.info], parts = _item_json.(tree.parts), materials = _item_json.(tree.materials), sections = _item_json.(tree.sections),
            steps = _item_json.(tree.steps), loads = _item_json.(tree.loads), behaviors = _item_json.(tree.behaviors),
            bcs = bcs, constraints = cons, connectors = fas)
end

"""
    export_large_viewer(dir, model::ShellModel, frames; fields = FieldDef[], overlays = Overlay[],
                        title = "Shell model", subtitle = "", palette = :abaqus, crease = 30,
                        mesh_edges = true, field = nothing, tree = nothing) -> dir

Write the large-model viewer of `model` and its `frames` to the folder `dir`: `dir/index.html` and the
binary arrays in `dir/data/` (see the top of `src/large.jl`; `cellthick.bin` holds the element thicknesses for the page's "Shell thickness" view, 0 = drawn as a surface). `fields` are the contour fields (default: every
array of the first frame); a field is drawn per element (flat) when it has one value per element (all parts in
order) and smoothly when it has one value per node; `NaN` = no value. Only the `top` array of a `FieldDef` is
used (the page draws the mid-surface; there is no thick-shell rendering). `overlays` are drawn as screen-space
lines (`:segments`) or dots (`:markers`). Element edges whose normals differ by more than `crease` degrees, free
edges and part boundaries are the feature lines; `mesh_edges = true` also writes every element edge (drawn on
request). `field` is the field shown first (default: the first). `tree` is an optional [`ModelTree`](@ref) (materials, sections, steps, loads,
boundary conditions, constraints and fasteners) shown in the page's model tree.

All frames are written (none is dropped): each frame costs `12 nn` bytes of displacements plus `4 nn` or
`4 ne` bytes per field. Open with [`serve_large_viewer`](@ref), or double-click `index.html` and drop the folder
on the page.
"""
function export_large_viewer(dir::AbstractString, model::ShellModel, frames::AbstractVector{Frame}; fields = FieldDef[],
                             overlays = Overlay[], title::AbstractString = "Shell model", subtitle::AbstractString = "",
                             palette::Symbol = :abaqus, crease::Real = 30.0, mesh_edges::Bool = true, field = nothing,
                             tree::Union{Nothing,ModelTree} = nothing)
    nn = nnodes(model); ne = nelements(model); nf = length(frames)
    nf >= 1 || throw(ArgumentError("at least one frame"))
    all(f -> size(f.disp, 2) == nn, frames) || throw(ArgumentError("frame displacements must have $nn nodes"))
    data = joinpath(dir, "data"); mkpath(data)
    for f in readdir(data)                                  # stale arrays of an earlier export
        (endswith(f, ".bin") || f == "manifest.json") && rm(joinpath(data, f))
    end

    # ---- geometry: nodes, triangles (quads split), cell and part of each triangle, edges
    _writebin(joinpath(data, "nodes.bin"), Float32.(permutedims(model.x)))        # x1 y1 z1 x2 …
    tris = UInt32[]; tcell = UInt32[]
    enorm = NTuple{3,Float64}[]; cpart = Int32[]
    partinfo = []
    cell = 0
    for (ip, p) in enumerate(model.parts)
        c0 = cell; t0 = length(tcell)
        nrm = _element_normals(model.x, p)
        for (e, c) in enumerate(p.conn)
            for k in (length(c) == 3 ? ((1, 2, 3),) : ((1, 2, 3), (1, 3, 4)))
                push!(tris, c[k[1]] - 1, c[k[2]] - 1, c[k[3]] - 1); push!(tcell, cell)
            end
            push!(enorm, nrm[e]); push!(cpart, ip)
            cell += 1
        end
        push!(partinfo, (name = p.name, cell0 = c0, ncells = cell - c0, tri0 = t0, ntri = length(tcell) - t0,
                         fy = isfinite(p.fy) ? p.fy : nothing, visible = p.visible, toggle = p.toggle,
                         thickness = isempty(p.thickness) ? 0.0 : sum(p.thickness) / length(p.thickness)))
    end
    _writebin(joinpath(data, "tris.bin"), tris)
    _writebin(joinpath(data, "tricell.bin"), tcell)
    _writebin(joinpath(data, "cellthick.bin"), Float32[t for p in model.parts for t in p.thickness])   # per element: the page's "Shell thickness" view

    # edges: unique element edges; feature = free edge, part boundary or crease
    ekey(a, b) = a < b ? (UInt64(a) << 32) | b : (UInt64(b) << 32) | a
    first_el = Dict{UInt64,Int32}(); second_el = Dict{UInt64,Int32}(); nshare = Dict{UInt64,Int32}()
    sizehint!(first_el, 2ne)
    g = 0
    for p in model.parts, c in p.conn
        g += 1
        for k in eachindex(c)
            key = ekey(UInt32(c[k]), UInt32(c[mod1(k + 1, length(c))]))
            n = get(nshare, key, Int32(0))
            n == 0 ? (first_el[key] = g) : n == 1 && (second_el[key] = g)
            nshare[key] = n + 1
        end
    end
    cosc = cosd(Float64(crease))
    feat = UInt32[]; featpart = UInt32[]; allm = UInt32[]; allpart = UInt32[]
    for (key, n) in nshare
        a = UInt32(key >> 32) - 1; b = UInt32(key & 0xffffffff) - 1
        e1 = first_el[key]; ip = UInt32(cpart[e1] - 1)
        push!(allm, a, b); push!(allpart, ip)
        isf = n == 1 || n > 2
        if n == 2
            e2 = second_el[key]
            isf = cpart[e1] != cpart[e2] || sum(enorm[e1] .* enorm[e2]) < cosc
        end
        isf && (push!(feat, a, b); push!(featpart, ip))
    end
    _writebin(joinpath(data, "feature_edges.bin"), feat); _writebin(joinpath(data, "feature_edgepart.bin"), featpart)
    if mesh_edges
        _writebin(joinpath(data, "mesh_edges.bin"), allm); _writebin(joinpath(data, "mesh_edgepart.bin"), allpart)
    end

    # ---- fields
    fds = isempty(fields) ? [FieldDef(k, String(k)) for k in sort!(collect(keys(frames[1].fields)))] : filter(f -> f.kind != :plain, collect(FieldDef, fields))      # the page has its own "Plain"
    finfo = []
    for (i, fd) in enumerate(fds)
        lens = unique(length(f.fields[fd.top]) for f in frames if haskey(f.fields, fd.top))
        isempty(lens) && throw(ArgumentError("field $(fd.key): no frame has an array named $(fd.top)"))
        length(lens) == 1 && lens[1] in (ne, nn) ||
            throw(ArgumentError("field $(fd.key): $(lens) values per frame; expected $ne (elements) or $nn (nodes)"))
        loc = lens[1] == ne ? "cell" : "node"
        lo = Inf; hi = -Inf
        for f in frames
            haskey(f.fields, fd.top) || continue
            for v in f.fields[fd.top]
                isfinite(v) && (lo = min(lo, v); hi = max(hi, v))
            end
        end
        isfinite(lo) || (lo = 0.0; hi = 1.0)
        fyl = [p.fy for p in model.parts if isfinite(p.fy)]
        mx = isfinite(fd.max) ? fd.max : (fd.yield && !isempty(fyl)) ? maximum(fyl) : _nice(max(abs(lo), abs(hi)))
        push!(finfo, (key = String(fd.key), label = fd.label, unit = fd.unit, kind = String(fd.kind), location = loc,
                      max = mx, datamin = lo, datamax = hi, yield = fd.yield, file = "fld$(i)"))
    end

    # ---- frames: displacements and field arrays (NaN where a frame has no array)
    umax = 0.0f0
    finfo_frames = []
    for (j, f) in enumerate(frames)
        tag = lpad(j, 5, '0')
        _writebin(joinpath(data, "f$(tag)_u.bin"), f.disp)
        umax = max(umax, maximum(abs, f.disp; init = 0.0f0))
        for (i, fd) in enumerate(fds)
            n = finfo[i].location == "cell" ? ne : nn
            v = haskey(f.fields, fd.top) ? Float32.(f.fields[fd.top]) : fill(NaN32, n)
            _writebin(joinpath(data, "f$(tag)_fld$(i).bin"), v)
        end
        push!(finfo_frames, (label = isempty(f.label) ? "Step $(j - 1)" : f.label, info = f.info))
    end

    # ---- overlays
    oinfo = []
    for (k, o) in enumerate(overlays)
        all(a -> 0 <= a <= nn, o.anchor) || throw(ArgumentError("overlay $(o.name): anchor out of range"))
        size(o.offset, 3) in (1, nf) || throw(ArgumentError("overlay $(o.name): offsets for 1 or $nf frames expected"))
        np = npoints(o)
        _writebin(joinpath(data, "ov$(k)_anchor.bin"), UInt32[a == 0 ? NO_ANCHOR : UInt32(a - 1) for a in o.anchor])
        cols = length(o.color) == 1 ? fill(o.color[1], np) : o.color
        rgba = UInt8[]
        for c in cols
            push!(rgba, round(UInt8, 255clamp(c.r, 0, 1)), round(UInt8, 255clamp(c.g, 0, 1)), round(UInt8, 255clamp(c.b, 0, 1)),
                  round(UInt8, 255clamp(c.alpha, 0, 1)))
        end
        _writebin(joinpath(data, "ov$(k)_color.bin"), rgba)
        static = size(o.offset, 3) == 1
        if static
            _writebin(joinpath(data, "ov$(k)_off.bin"), o.offset[:, :, 1])
        else
            for j in 1:nf
                _writebin(joinpath(data, "ov$(k)_off_f$(lpad(j, 5, '0')).bin"), o.offset[:, :, j])
            end
        end
        push!(oinfo, (name = o.name, kind = String(o.kind), npoints = np, static = static, linewidth = o.linewidth,
                      marker = o.marker[1], toggle = o.toggle, visible = o.visible, requires = o.requires,
                      notes = length(o.notes) == nf ? o.notes : String[]))
    end

    # ---- manifest
    lo = vec(minimum(model.x, dims = 1)); hi = vec(maximum(model.x, dims = 1)); size_ = maximum(hi - lo)
    default_scale = umax > 0 ? clamp(round(0.04 * size_ / umax; sigdigits = 1), 1.0, 500.0) : 1.0
    f0 = field === nothing ? 1 : something(findfirst(fd -> fd.key == Symbol(field), fds), 1)
    man = (format = "ShowMeFEA-large", version = 1, title = String(title), subtitle = String(subtitle), up = String(model.up),
           nnodes = nn, ncells = ne, ntris = length(tcell), nfeature = length(featpart), nmesh = mesh_edges ? length(allpart) : 0,
           bbox = (lo, hi), center = (lo + hi) / 2, size = size_, default_scale = default_scale, field = f0 - 1,
           parts = partinfo, fields = finfo, frames = finfo_frames, overlays = oinfo,
           tree = tree === nothing ? nothing : _write_tree(data, tree, nn),
           palette = (seq = tohex.(sequential_bands(palette)), div = tohex.(diverging_bands(palette)),
                      yield = tohex(YIELD_GRAY), nan = tohex(NAN_GRAY)))
    open(io -> _json(io, man), joinpath(data, "manifest.json"), "w")
    cp(LARGE_TEMPLATE, joinpath(dir, "index.html"); force = true)
    return dir
end

# ---- a minimal static file server (Sockets): GET only, the files of one folder --------------------
const _MIME = Dict(".html" => "text/html; charset=utf-8", ".json" => "application/json", ".bin" => "application/octet-stream",
                   ".js" => "text/javascript", ".css" => "text/css", ".png" => "image/png")

function _serve_client(sock, root)
    try
        line = readline(sock)
        while true                                  # skip the headers
            h = readline(sock)
            (isempty(h) || h == "\r") && break
        end
        parts_ = split(line)
        if length(parts_) < 2 || parts_[1] != "GET"
            write(sock, "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return
        end
        rel = split(split(parts_[2], '?')[1], '#')[1]
        rel = replace(rel, r"%([0-9A-Fa-f]{2})" => s -> string(Char(parse(UInt8, s[2:3], base = 16))))
        rel == "/" && (rel = "/index.html")
        path = normpath(joinpath(root, lstrip(rel, '/')))
        if !startswith(path, root) || !isfile(path)
            write(sock, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return
        end
        mime = get(_MIME, lowercase(splitext(path)[2]), "application/octet-stream")
        write(sock, "HTTP/1.1 200 OK\r\nContent-Type: $mime\r\nContent-Length: $(filesize(path))\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n")
        open(path) do io
            buf = Vector{UInt8}(undef, 1 << 20)
            while !eof(io)
                n = readbytes!(io, buf); write(sock, view(buf, 1:n))
            end
        end
    catch err
        err isa Base.IOError || @warn "serve_large_viewer" exception = err
    finally
        close(sock)
    end
end

"""
    serve_large_viewer(dir; port = 8650, open = true) -> server

Serve the viewer folder written by [`export_large_viewer`](@ref) at `http://127.0.0.1:port/` (local machine only)
and open it in the default browser. The page then loads its data itself. `close(server)` stops it.
"""
function serve_large_viewer(dir::AbstractString; port::Integer = 8650, open::Bool = true)
    root = normpath(abspath(dir)) * (Sys.iswindows() ? "\\" : "/")
    isfile(joinpath(root, "index.html")) || throw(ArgumentError("no index.html in $dir (run export_large_viewer first)"))
    server = Sockets.listen(Sockets.IPv4(127, 0, 0, 1), port)
    @async begin
        while isopen(server)
            sock = try
                Sockets.accept(server)
            catch err
                isopen(server) && @warn "serve_large_viewer stopped" exception = err
                break
            end
            @async _serve_client(sock, root)
        end
    end
    url = "http://127.0.0.1:$port/"
    @info "ShowMeFEA large-model viewer: $url  (close(server) to stop)"
    if open
        try
            Sys.iswindows() ? run(`cmd /c start "" $url`; wait = false) : Sys.isapple() ? run(`open $url`; wait = false) :
                              run(`xdg-open $url`; wait = false)
        catch
        end
    end
    return server
end
