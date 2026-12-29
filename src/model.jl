# ---- model description ---------------------------------------------------------------------

"""
    ShellPart(name, conn; thickness, fy = Inf, normals = nothing, toggle = false, visible = true, through = false)

A group of shell elements (triangles or quadrilaterals) drawn with one checkbox and one yield stress.

  * `conn`: element connectivities, each 3 or 4 global node ids (tuples or vectors).
  * `thickness`: one value or one per element.
  * `fy`: yield stress; with `FieldDef(...; yield = true)` values at or above it are drawn gray. `Inf` disables it.
  * `normals`: optional unit normal per element (the `+normal` side is the "top" surface). Computed from the element
    geometry (right-hand rule of the node order) when not given.
  * `through`: an embedded body (an anchor, a bar) that stays fully drawn when the opacity slider makes the other
    parts translucent, so it shows through them.
  * `toggle`: give the part a visibility checkbox on the page.
"""
struct ShellPart
    name::String
    conn::Vector{Vector{Int32}}
    thickness::Vector{Float64}
    fy::Float64
    normals::Union{Nothing,Vector{NTuple{3,Float64}}}
    toggle::Bool
    visible::Bool
    through::Bool
end
function ShellPart(name::AbstractString, conn; thickness, fy::Real = Inf, normals = nothing, toggle::Bool = false, visible::Bool = true, through::Bool = false)
    cv = [Int32.(collect(c)) for c in conn]
    all(c -> length(c) in (3, 4), cv) || throw(ArgumentError("elements must have 3 or 4 nodes"))
    tv = thickness isa Real ? fill(Float64(thickness), length(cv)) : Float64.(collect(thickness))
    length(tv) == length(cv) || throw(ArgumentError("one thickness per element expected ($(length(cv)) elements, $(length(tv)) thicknesses)"))
    nv = normals === nothing ? nothing : [NTuple{3,Float64}(Tuple(Float64.(collect(n)))) for n in normals]
    nv === nothing || length(nv) == length(cv) || throw(ArgumentError("one normal per element expected"))
    return ShellPart(String(name), cv, tv, Float64(fy), nv, toggle, visible, through)
end

"""
    ShellModel(x, parts; up = :z)

Node coordinates `x` (an `nn × 3` matrix or a vector of 3-component points) and the [`ShellPart`](@ref)s. `up` (`:y`
or `:z`) is the vertical axis of the camera. With Ferrite loaded, `ShellModel(grid::Ferrite.Grid; thickness, ...)`
builds the model from a grid of `Triangle`/`Quadrilateral` cells.
"""
struct ShellModel
    x::Matrix{Float64}
    parts::Vector{ShellPart}
    up::Symbol
end
function ShellModel(x, parts; up::Symbol = :z)
    X = x isa AbstractMatrix ? Matrix{Float64}(x) : Matrix{Float64}(reduce(vcat, [permutedims(Float64.(collect(p))) for p in x]))
    size(X, 2) == 3 || throw(ArgumentError("node coordinates must be nn × 3"))
    up in (:y, :z) || throw(ArgumentError("up must be :y or :z"))
    ps = collect(ShellPart, parts)
    for p in ps, c in p.conn
        all(1 .<= c .<= size(X, 1)) || throw(ArgumentError("part $(p.name): node id out of range"))
    end
    return ShellModel(X, ps, up)
end
nnodes(m::ShellModel) = size(m.x, 1)
nelements(m::ShellModel) = sum(length(p.conn) for p in m.parts)

"""
    FieldDef(key, label; unit = "", kind = :seq, top = key, bot = top, max = NaN, yield = false, categories = String[], colors = nothing)

A contour field of the page. `top`/`bot` name the frame field arrays drawn on the `+normal` and `−normal` surfaces
(the same array for both by default; e.g. `top = :vm_top, bot = :vm_bot` for the two surfaces of a shell). `kind` is
`:seq` (0 … max, magnitudes) or `:div` (−max … max, signed). `max` is the default contour limit (automatic when
`NaN`: the yield stress of the model for `yield = true` fields, else a round number above the largest value).
`kind = :cat` is a categorical field: the values are category numbers 1 … n, `categories` their n names, each drawn
in its own colour with the names in the legend (e.g. one colour per part).
`kind = :plain` needs no frame data: the model is drawn in one gray (`FieldDef(:plain, "Concrete"; kind = :plain)`).
With `categories` it also reads the frame data `top` as category numbers: category 1 is drawn in the gray, the
others in the colors of the sequential palette (`FieldDef(:part, "Parts"; kind = :plain, categories = ["Concrete", "Steel"])`). `colors` (one per category, any Makie color) replaces the palette for a `:cat` or `:plain` field, for example wood
and steel tones for a materials view.
"""
struct FieldDef
    key::Symbol
    label::String
    unit::String
    kind::Symbol
    top::Symbol
    bot::Symbol
    max::Float64
    yield::Bool
    categories::Vector{String}
    colors::Vector{RGBf}
end
function FieldDef(key::Symbol, label::AbstractString; unit::AbstractString = "", kind::Symbol = :seq, top::Symbol = key, bot::Symbol = top,
                  max::Real = NaN, yield::Bool = false, categories = String[], colors = nothing)
    kind in (:seq, :div, :cat, :plain) || throw(ArgumentError("kind must be :seq, :div, :cat or :plain"))
    kind == :cat && isempty(categories) && throw(ArgumentError("a :cat field needs its category names"))
    cols = colors === nothing ? RGBf[] : RGBf[RGBf(to_color(c)) for c in colors]
    isempty(cols) || kind in (:cat, :plain) || throw(ArgumentError("colors are for :cat and :plain fields"))
    isempty(cols) || length(cols) == length(categories) || throw(ArgumentError("one color per category"))
    return FieldDef(key, String(label), String(unit), kind, top, bot, Float64(max), yield, String.(collect(categories)), cols)
end

"the custom category colors of all fields, in field order: extra bands after the no-value band of `band_colormap`"
extra_colors(fields) = reduce(vcat, [f.colors for f in fields]; init = RGBf[])
"band coordinate of the first custom color of `fd` in `band_colormap(palette, extra_colors(fields))`, or -1 when it has none"
function color_offset(fields, fd::FieldDef)
    isempty(fd.colors) && return -1
    off = 2NBANDS + 2
    for f in fields
        f.key == fd.key && return off
        off += length(f.colors)
    end
    return -1
end

"""
    Frame(disp; fields = Dict(), label = "", info = "")

One load step: `disp` the nodal translations (`3 × nn` or `nn × 3`), `fields` the named value arrays (one value
per element over all parts in order, or one per node; `NaN` = no value), `label` the short step name shown next to
the slider and `info` an HTML line shown under the model (e.g. the load level).
"""
struct Frame
    disp::Matrix{Float32}
    fields::Dict{Symbol,Vector{Float64}}
    label::String
    info::String
end
function Frame(disp; fields = Dict{Symbol,Any}(), label::AbstractString = "", info::AbstractString = "")
    d = disp isa AbstractMatrix ? disp : reduce(hcat, [Float32.(collect(p)) for p in disp])
    D = size(d, 1) == 3 ? Matrix{Float32}(d) : size(d, 2) == 3 ? Matrix{Float32}(permutedims(d)) : throw(ArgumentError("disp must be 3 × nn or nn × 3"))
    return Frame(D, Dict{Symbol,Vector{Float64}}(Symbol(k) => Float64.(collect(v)) for (k, v) in fields), String(label), String(info))
end

"""
    Overlay(name, kind, anchor, offset; color, linewidth = 3, marker = (0.3, 0.18), toggle = true, visible = true,
            requires = 0, notes = String[], in_modes = false)

Line segments (`kind = :segments`, consecutive point pairs), cylinder markers (`kind = :markers`) or a filled, shaded
surface (`kind = :triangles`, consecutive point triples, one color) drawn with the model. Point `i` is at `x[anchor[i]] + scale * disp[anchor[i]] + offset[:, i, frame]` (`anchor[i] = 0`: the offset
alone, a fixed point), so loads follow the deformed model and arrow lengths can change per frame. `offset` is
`3 × npts × nframes`, or `3 × npts` for the same geometry in every frame. `color` is one color or one per point
(segments). `requires` is the index of a part that must be visible for the overlay to show, `notes` optional
HTML lines per frame listed in the legend while the overlay is shown, `in_modes` whether it is drawn with
buckling modes. Helpers: [`arrow_points`](@ref), [`arc_points`](@ref).
"""
struct Overlay
    name::String
    kind::Symbol
    anchor::Vector{Int32}
    offset::Array{Float32,3}
    color::Vector{RGBAf}
    linewidth::Float64
    marker::NTuple{2,Float64}
    toggle::Bool
    visible::Bool
    requires::Int
    notes::Vector{String}
    in_modes::Bool
    overdraw::Bool                   # segments drawn over everything (true, loads) or depth-tested like the model (false, fasteners inside it)
end
function Overlay(name::AbstractString, kind::Symbol, anchor, offset; color = RGBAf(0.75, 0.05, 0.55, 1), linewidth::Real = 3.0,
                 marker = (0.3, 0.18), toggle::Bool = true, visible::Bool = true, requires::Int = 0, notes = String[], in_modes::Bool = false,
                 overdraw::Bool = true)
    kind in (:segments, :markers, :triangles) || throw(ArgumentError("kind must be :segments, :markers or :triangles"))
    a = Int32.(collect(anchor)); np = length(a)
    off = ndims(offset) == 2 ? reshape(Float32.(offset), 3, np, 1) : Array{Float32,3}(Float32.(offset))
    size(off, 1) == 3 && size(off, 2) == np || throw(ArgumentError("offset must be 3 × npts (× nframes)"))
    kind == :segments && isodd(np) && throw(ArgumentError("segments need an even number of points"))
    kind == :triangles && np % 3 != 0 && throw(ArgumentError("triangles need a multiple of three points"))
    cols = color isa AbstractVector ? RGBAf.(to_color.(color)) : [RGBAf(to_color(color))]
    length(cols) in (1, np) || throw(ArgumentError("one color, or one per point"))
    return Overlay(String(name), kind, a, off, cols, Float64(linewidth), (Float64(marker[1]), Float64(marker[2])), toggle, visible, requires,
                   String.(collect(notes)), in_modes, overdraw)
end
npoints(o::Overlay) = length(o.anchor)

"""
    arrow_points(tail, tip, a, b; show = true) -> 10 points (5 segments)

Segments of an arrow from `tail` to `tip` with a four-blade head in the directions `±a`, `±b` (unit vectors
normal to the shaft). With `show = false` all points collapse onto `tip` (hidden, same point count).
"""
function arrow_points(tail, tip, a, b; show::Bool = true)
    T = Vec3f(tip...); show || return fill(Point3f(T), 10)
    d = T - Vec3f(tail...); len = sqrt(sum(abs2, d)); hl = 0.28f0 * len; u = d / max(len, 1f-30)
    out = Point3f[Point3f(tail...), Point3f(T)]
    for w in (Vec3f(a...), -Vec3f(a...), Vec3f(b...), -Vec3f(b...))
        push!(out, Point3f(T), Point3f(T - hl * u + 0.35f0 * hl * w))
    end
    return out
end

"""
    arc_points(center, r, e1, e2, φ0, φ1; n = 18, head = true, show = true) -> 2n (+4) points

Segments of a circular arc `center + r (cos φ e1 + sin φ e2)` from `φ0` to `φ1` with an arrow head at `φ1`
(moment symbol). With `show = false` all points collapse onto `center`.
"""
function arc_points(center, r, e1, e2, φ0, φ1; n::Int = 18, head::Bool = true, show::Bool = true)
    c = Vec3f(center...); u = Vec3f(e1...); v = Vec3f(e2...); R = Float32(r)
    p(φ) = Point3f(c + R * (cos(Float32(φ)) * u + sin(Float32(φ)) * v))
    out = Point3f[]
    for i in 0:n-1
        φa = φ0 + (φ1 - φ0) * i / n; φb = φ0 + (φ1 - φ0) * (i + 1) / n
        append!(out, show ? (p(φa), p(φb)) : (Point3f(c), Point3f(c)))
    end
    if head
        tip = p(φ1); sg = sign(φ1 - φ0)
        t = Vec3f(sg * (-sin(Float32(φ1)) * u + cos(Float32(φ1)) * v)); rr = Vec3f(cos(Float32(φ1)) * u + sin(Float32(φ1)) * v); hl = 0.45f0 * R
        for w in (rr, -rr)
            append!(out, show ? (tip, Point3f(tip - hl * t + 0.4f0 * hl * w)) : (Point3f(c), Point3f(c)))
        end
    end
    return out
end

"""
    Chart(title; xlabel = "", ylabel = "", curves = [], hlines = [], vlines = [], marker = nothing, legend = :rb, limits = nothing,
          marker_style = :points)

A 2D chart next to the model: `curves` from [`curve`](@ref), reference lines from [`hline`](@ref)/[`vline`](@ref),
and `marker = (x = ..., y = ...)` the point of the current frame (one value per frame of the analysis; matrices
with one row per point and one column per frame move several points, e.g. one in each cell of small multiples).
`picks = [(x0, x1, y0, y1, node, label), ...]` makes regions of the chart clickable: a click highlights the region and
marks the model node `node` in the 3D view (e.g. the fastener of a cell of small multiples); a second click clears it.
Hovering over a region shows it enlarged in a pop-up beside the pointer, with the curves and the current point of the
region. A seventh entry `(xmin, xmax, ymin, ymax, xlabel, ylabel)` gives the values the region spans, so the pop-up
can label its axes: `(x0, x1, y0, y1, node, label, (0, 0.5, 0, 1800, "Slip (in)", "Force (lb)"))`.
`height` is the height of the chart relative to the other charts of the column.
`limits = (xmin, xmax, ymin, ymax)` fixes the axis ranges (e.g. to compare several pages at one scale); by default
they follow the data.
"""
struct Chart
    title::String
    xlabel::String
    ylabel::String
    curves::Vector{NamedTuple}
    hlines::Vector{NamedTuple}
    vlines::Vector{NamedTuple}
    marker::Union{Nothing,NamedTuple{(:x, :y),Tuple{Matrix{Float64},Matrix{Float64}}}}   # points × frames
    legend::Symbol
    limits::Union{Nothing,NTuple{4,Float64}}
    axes::Bool                       # false: no ticks, grid or spines (for small multiples drawn in one chart)
    texts::Vector{NamedTuple}        # annotations (x, y, text, size, align)
    picks::Vector{NamedTuple}        # clickable regions (x0, x1, y0, y1, node, label, axis, xlabel, ylabel)
    height::Float64                  # height of the chart relative to the others in the column
    marker_style::Symbol             # :points (dots at the current frame) or :line (the marker points of the frame joined, in order)
end
Chart(title::AbstractString; xlabel = "", ylabel = "", curves = [], hlines = [], vlines = [], marker = nothing, legend::Symbol = :rb,
      limits = nothing, axes::Bool = true, texts = [], picks = [], height::Real = 1, marker_style::Symbol = :points) =
    (marker_style in (:points, :line) || throw(ArgumentError("marker_style: :points or :line"));
    Chart(String(title), String(xlabel), String(ylabel), collect(NamedTuple, curves), collect(NamedTuple, hlines), collect(NamedTuple, vlines),
          marker === nothing ? nothing : (x = _marker_matrix(marker.x), y = _marker_matrix(marker.y)), legend,
          limits === nothing ? nothing : NTuple{4,Float64}(Float64.(Tuple(limits))), axes, collect(NamedTuple, texts),
          NamedTuple[_pick(p) for p in picks], Float64(height), marker_style))
# a pick region from (x0, x1, y0, y1, node, label[, (xmin, xmax, ymin, ymax, xlabel, ylabel)]); the optional last entry gives the
# values the region spans and its axis names, shown when the region is enlarged on hover
_pick(p::NamedTuple) = p
function _pick(p)
    a = length(p) >= 7 ? p[7] : nothing
    return (x0 = Float64(p[1]), x1 = Float64(p[2]), y0 = Float64(p[3]), y1 = Float64(p[4]), node = Int(p[5]), label = String(p[6]),
            axis = a === nothing ? nothing : NTuple{4,Float64}(Float64.((a[1], a[2], a[3], a[4]))),
            xlabel = a === nothing || length(a) < 5 ? "" : String(a[5]), ylabel = a === nothing || length(a) < 6 ? "" : String(a[6]))
end
"a chart annotation at (x, y)"
chart_text(x, y, text; size = 10, align = (:left, :center)) = (; x = Float64(x), y = Float64(y), text = String(text), size = Float64(size), align)
"marker coordinates as points × frames: a vector is one point per frame, a matrix several points (one row each)"
_marker_matrix(x) = x isa AbstractMatrix ? Matrix{Float64}(x) : reshape(Float64.(collect(x)), 1, :)
"a chart curve; `color = nothing` uses the model color (blue). `stamp` (one per point: the frame of the analysis at which the point is reached)\nlets the page draw the curve as the frames advance (\"Trace curves\"); NaN points separate pieces."
curve(x, y; color = nothing, linestyle = :solid, linewidth = 2.2, label = nothing, stamp = nothing) =
    (; x = Float64.(collect(x)), y = Float64.(collect(y)), color, linestyle, linewidth, label, stamp = stamp === nothing ? nothing : Int.(collect(stamp)))
hline(y; color = nothing, linestyle = :dash, linewidth = 1.6, label = nothing) = (; y = Float64(y), color, linestyle, linewidth, label)
vline(x; color = nothing, linestyle = :dot, linewidth = 1.0, label = nothing) = (; x = Float64(x), color, linestyle, linewidth, label)

"""
    Mode(label, disp; info = "")

An alternative displacement set, e.g. an elastic buckling mode (`3 × nn` or `nn × 3`), listed in the model
selector; drawn with the colour of its normalised translation magnitude.
"""
struct Mode
    label::String
    disp::Matrix{Float32}
    info::String
end
Mode(label::AbstractString, disp; info::AbstractString = "") = Mode(String(label), Frame(disp).disp, String(info))

# ---- precomputed data ----------------------------------------------------------------------

"""
    VizData(model, frames; fields, overlays = [], charts = [], modes = [], notes = [], max_frames = 40,
            keep = Int[], thickness_scale = 1, crease = 8)

Everything the viewer draws, precomputed once: thick-shell surfaces, quantized fields, thinned frames. At most
`max_frames` frames are kept (evenly spaced, plus the first, the last and the indices in `keep`); the charts use
every frame. `thickness_scale` exaggerates the drawn thickness; element edges whose normals differ by more than
`crease` degrees are drawn as feature lines (as are free edges and part boundaries).
`solid = true`: the parts are the outer surfaces of solid bodies (one-sided, no free-edge lines).
`line_from`: one frame number per element (all parts in order), the frame from which the feature lines of that element
are drawn, 0 = never. A line shows once both of its elements do, e.g. crack faces that get their outline when they open.
"""
struct VizData
    x::Matrix{Float32}                 # nn × 3
    pv_node::Vector{Int32}             # value slots: one per (part, node)
    pv_part::Vector{Int32}
    pv_off::Matrix{Float32}            # npv × 3 half-thickness offset (+normal)
    pv_fy::Vector{Float32}             # yield stress of the slot's part (1f30: none)
    sv_pv::Vector{Int32}               # surface vertices → slot
    sv_side::Vector{Int8}              # +1 top face, −1 bottom face
    faces::Vector{NTuple{3,Int32}}
    face_part::Vector{Int32}
    edges::Vector{NTuple{2,Int32}}
    edge_part::Vector{Int32}
    feature::Vector{NTuple{2,Int32}}
    feature_part::Vector{Int32}
    feature_from::Vector{Int32}        # kept frame from which the line is drawn (nframes + 1: never)
    disp::Array{Float32,3}             # 3 × nn × nframes
    stored::Dict{Symbol,Matrix{UInt16}}
    range::Dict{Symbol,NTuple{2,Float64}}
    fields::Vector{FieldDef}
    labels::Vector{String}
    info::Vector{String}
    keep::Vector{Int}                  # kept frame indices of the analysis
    overlays::Vector{Overlay}          # offsets thinned to the kept frames
    charts::Vector{Chart}              # markers thinned to the kept frames
    modes::Vector{Mode}
    notes::Vector{String}
    parts::Vector{ShellPart}
    up::Symbol
    center::Vector{Float64}; size::Float64; default_scale::Float64
end

nframes(v::VizData) = length(v.labels)
function fieldindex(v::VizData, key::Symbol)
    i = findfirst(f -> f.key == key, v.fields)
    i === nothing && throw(ArgumentError("no field $key"))
    return i
end

function _element_normals(x, p::ShellPart)
    p.normals === nothing || return p.normals
    out = NTuple{3,Float64}[]
    for c in p.conn
        a = x[c[1], :]; b = x[c[2], :]; cc = x[c[3], :]
        n = length(c) == 3 ? cross(b - a, cc - a) : cross(cc - a, x[c[4], :] - b)
        l = norm(n); push!(out, l > 0 ? Tuple(n ./ l) : (0.0, 0.0, 1.0))
    end
    return out
end

function VizData(model::ShellModel, frames::AbstractVector{Frame}; fields, overlays = Overlay[], charts = Chart[], modes = Mode[],
                 notes = String[], max_frames::Int = 40, keep = Int[], thickness_scale::Real = 1.0, crease::Real = 8.0, solid::Bool = false,
                 line_from = nothing)
    nn = nnodes(model); nf_all = length(frames)
    nf_all >= 1 || throw(ArgumentError("at least one frame"))
    kp = sort!(unique(vcat(1, nf_all, Int.(keep), round.(Int, range(1, nf_all; length = min(nf_all, max_frames))))))
    filter!(i -> 1 <= i <= nf_all, kp); nf = length(kp)
    fr = frames[kp]
    all(f -> size(f.disp, 2) == nn, frames) || throw(ArgumentError("frame displacements must have $nn nodes"))

    # value slots: one per (part, node); half-thickness offsets along the nodal normal of the part
    slot = Dict{Tuple{Int,Int},Int32}(); pv_node = Int32[]; pv_part = Int32[]; pv_t = Float64[]
    nrm = zeros(3, 0); enorm = Vector{Vector{NTuple{3,Float64}}}(undef, length(model.parts))
    # solid bodies: a node gets one slot per smooth patch (element normals within `crease` of each other), so sharp edges are
    # shaded sharp; `slot` holds its first one, `eslot` the slots of each element
    eslot = [Vector{Vector{Int32}}(undef, length(p.conn)) for p in model.parts]
    patches = Dict{Tuple{Int,Int},Vector{Tuple{Int32,NTuple{3,Float64}}}}(); cosp = cosd(Float64(crease))
    for (ip, p) in enumerate(model.parts)
        enorm[ip] = _element_normals(model.x, p)
        for (e, c) in enumerate(p.conn)
            eslot[ip][e] = map(collect(c)) do i
                if solid
                    q = get!(() -> Tuple{Int32,NTuple{3,Float64}}[], patches, (ip, Int(i))); n = enorm[ip][e]
                    h = findfirst(t -> dot(t[2], n) >= cosp, q); h === nothing || return q[h][1]
                elseif haskey(slot, (ip, Int(i)))
                    return slot[(ip, Int(i))]
                end
                push!(pv_node, i); push!(pv_part, ip); push!(pv_t, p.thickness[e]); s = Int32(length(pv_node))
                solid && push!(q, (s, n))
                get!(slot, (ip, Int(i)), s)
                return s
            end
        end
    end
    npv = length(pv_node)
    nacc = zeros(npv, 3); cnt = zeros(Int, npv); tacc = zeros(npv)
    for (ip, p) in enumerate(model.parts), e in eachindex(p.conn), s in eslot[ip][e]
        nacc[s, :] .+= enorm[ip][e]; tacc[s] += p.thickness[e]; cnt[s] += 1
    end
    pv_off = zeros(Float32, npv, 3)
    for s in 1:npv
        l = norm(view(nacc, s, :)); n = l > 0 ? nacc[s, :] ./ l : [0.0, 0.0, 1.0]
        pv_off[s, :] .= thickness_scale * (tacc[s] / max(cnt[s], 1)) / 2 .* n
    end
    nparts_of = zeros(Int, nn)
    for s in 1:npv
        nparts_of[pv_node[s]] += 1
    end

    # surface vertices: top copy (1…npv), bottom copy (npv+1…2npv), then the closing strips of the free edges
    # solid = true: the parts are the outer surfaces of solid bodies, drawn once, without closing strips or free-edge lines
    sv_pv = solid ? Int32[1:npv;] : Int32[1:npv; 1:npv]; sv_side = solid ? fill(Int8(1), npv) : Int8[fill(Int8(1), npv); fill(Int8(-1), npv)]
    solid && fill!(pv_off, 0.0f0)
    faces = NTuple{3,Int32}[]; face_part = Int32[]
    epair = Dict{NTuple{2,Int32},Vector{Tuple{Int,Int}}}()    # slot edge → (part, element)
    for (ip, p) in enumerate(model.parts), (e, c) in enumerate(p.conn)
        s = eslot[ip][e]
        for k in (length(s) == 3 ? ((1, 2, 3),) : ((1, 2, 3), (1, 3, 4)))
            push!(faces, (s[k[1]], s[k[2]], s[k[3]])); push!(face_part, ip)
            solid && continue
            push!(faces, (s[k[1]] + npv, s[k[3]] + npv, s[k[2]] + npv)); push!(face_part, ip)
        end
        s = [slot[(ip, Int(i))] for i in c]                  # edges join the patches of a node
        for k in eachindex(s)
            a = s[k]; b = s[mod1(k + 1, length(s))]
            push!(get!(epair, a < b ? (a, b) : (b, a), Tuple{Int,Int}[]), (ip, e))
        end
    end
    cosc = cosd(Float64(crease))
    edges = NTuple{2,Int32}[]; edge_part = Int32[]; feature = NTuple{2,Int32}[]; feature_part = Int32[]; feature_from = Int32[]
    line_from === nothing || length(line_from) == nelements(model) || throw(ArgumentError("line_from needs one value per element ($(nelements(model)))"))
    e0 = cumsum([0; [length(p.conn) for p in model.parts]])
    from(ip, e) = line_from === nothing ? 1 : (q = line_from[e0[ip] + e]; q <= 0 ? nf + 1 : searchsortedfirst(kp, q))
    for (key, els) in epair
        a, b = key; ip = els[1][1]
        push!(edges, (a, b)); push!(edge_part, ip)
        solid || (push!(edges, (a + npv, b + npv)); push!(edge_part, ip))
        free = length(els) == 1
        isfeat = (free && !solid) || (length(els) == 2 && dot(enorm[els[1][1]][els[1][2]], enorm[els[2][1]][els[2][2]]) < cosc)
        isfeat || continue
        push!(feature, (a, b)); push!(feature_part, ip)
        kf = maximum(from(i, e) for (i, e) in els); push!(feature_from, kf)
        solid && continue
        push!(feature, (a + npv, b + npv)); push!(feature_part, ip); push!(feature_from, kf)
        free || continue
        (nparts_of[pv_node[a]] > 1 && nparts_of[pv_node[b]] > 1) && continue     # junction with another part: not a free edge
        n0 = Int32(length(sv_pv))
        append!(sv_pv, (a, b, b, a)); append!(sv_side, (1, 1, -1, -1))
        push!(faces, (n0 + 1, n0 + 2, n0 + 3)); push!(faces, (n0 + 1, n0 + 3, n0 + 4)); push!(face_part, ip); push!(face_part, ip)
    end

    # displacements and quantized fields (nodal averages per slot of element values; nodal values copied)
    disp = zeros(Float32, 3, nn, nf)
    for (k, f) in enumerate(fr)
        disp[:, :, k] .= f.disp
    end
    ne = nelements(model)
    keys_ = unique(vcat([collect(keys(f.fields)) for f in fr]...))
    raw = Dict{Symbol,Matrix{Float64}}(k => fill(NaN, npv, nf) for k in keys_)
    acc = zeros(npv); ecnt = zeros(Int, npv)
    for (k, f) in enumerate(fr), key in keys_
        haskey(f.fields, key) || continue
        v = f.fields[key]
        if length(v) == ne
            fill!(acc, 0.0); fill!(ecnt, 0); g = 0
            for (ip, p) in enumerate(model.parts), e in eachindex(p.conn)
                g += 1; isnan(v[g]) && continue
                for s in eslot[ip][e]
                    acc[s] += v[g]; ecnt[s] += 1
                end
            end
            for s in 1:npv
                ecnt[s] > 0 && (raw[key][s, k] = acc[s] / ecnt[s])
            end
        elseif length(v) == nn
            for s in 1:npv
                raw[key][s, k] = v[pv_node[s]]
            end
        else
            throw(ArgumentError("field $key of frame $(kp[k]) has $(length(v)) values; expected $ne (elements) or $nn (nodes)"))
        end
    end
    stored = Dict{Symbol,Matrix{UInt16}}(); rng = Dict{Symbol,NTuple{2,Float64}}()
    for (key, A) in raw
        fin = filter(isfinite, A)
        lo, hi = isempty(fin) ? (0.0, 1.0) : extrema(fin)
        hi > lo || (hi = lo + 1.0)
        rng[key] = (lo, hi)
        stored[key] = map(v -> isfinite(v) ? round(UInt16, (v - lo) / (hi - lo) * 65534) : QNAN, A)
    end
    pv_fy = Float32[isfinite(model.parts[p].fy) ? model.parts[p].fy : 1.0f30 for p in pv_part]
    fyl = filter(<(1.0f29), pv_fy)
    amax(ks...) = _nice(maximum(max(abs(rng[k][1]), abs(rng[k][2])) for k in ks; init = 0.0))
    fds = FieldDef[]
    for f in fields
        if f.kind == :plain
            isempty(f.categories) || haskey(stored, f.top) || throw(ArgumentError("field $(f.key): no frame data named $(f.top) for its categories"))
            push!(fds, FieldDef(f.key, f.label, f.unit, f.kind, f.top, f.bot, 1.0, false, f.categories, f.colors)); continue
        end
        haskey(stored, f.top) && haskey(stored, f.bot) || throw(ArgumentError("field $(f.key): no frame data named $(f.top)/$(f.bot)"))
        mx = isfinite(f.max) ? f.max : (f.yield && !isempty(fyl)) ? Float64(maximum(fyl)) : amax(f.top, f.bot)
        push!(fds, FieldDef(f.key, f.label, f.unit, f.kind, f.top, f.bot, f.kind == :cat ? Float64(length(f.categories)) : mx, f.yield, f.categories, f.colors))
    end
    isempty(fds) && throw(ArgumentError("at least one field"))

    lo = vec(minimum(model.x, dims = 1)); hi = vec(maximum(model.x, dims = 1))
    size_ = maximum(hi - lo)
    umax = maximum(abs, disp; init = 0.0f0)
    default_scale = umax > 0 ? clamp(round(0.04 * size_ / umax; sigdigits = 1), 1.0, 500.0) : 1.0
    labels = [isempty(f.label) ? "Step $(kp[k] - 1)" : f.label for (k, f) in enumerate(fr)]
    thin(o::Overlay) = Overlay(o.name, o.kind, o.anchor, size(o.offset, 3) == 1 ? o.offset : o.offset[:, :, kp], o.color, o.linewidth, o.marker,
                               o.toggle, o.visible, o.requires, isempty(o.notes) ? o.notes : o.notes[kp], o.in_modes, o.overdraw)
    for o in overlays
        size(o.offset, 3) in (1, nf_all) || throw(ArgumentError("overlay $(o.name): offsets for 1 or $nf_all frames expected"))
        isempty(o.notes) || length(o.notes) == nf_all || throw(ArgumentError("overlay $(o.name): one note per frame expected"))
        all(a -> 0 <= a <= nn, o.anchor) || throw(ArgumentError("overlay $(o.name): anchor out of range"))
        0 <= o.requires <= length(model.parts) || throw(ArgumentError("overlay $(o.name): requires out of range"))
    end
    # a curve's stamps become indices of the kept frames (the first kept frame at or after the frame of the point)
    restamp(cv) = (haskey(cv, :stamp) && cv.stamp !== nothing) ? merge(cv, (; stamp = [min(searchsortedfirst(kp, t), length(kp)) for t in cv.stamp])) : cv
    thinc(c::Chart) = c.marker === nothing ? Chart(c.title, c.xlabel, c.ylabel, NamedTuple[restamp(cv) for cv in c.curves], c.hlines, c.vlines, nothing, c.legend, c.limits, c.axes, c.texts, c.picks, c.height, c.marker_style) :
        (size(c.marker.x, 2) == nf_all && size(c.marker.y) == size(c.marker.x)) ? Chart(c.title, c.xlabel, c.ylabel, NamedTuple[restamp(cv) for cv in c.curves], c.hlines, c.vlines, (x = c.marker.x[:, kp], y = c.marker.y[:, kp]), c.legend, c.limits, c.axes, c.texts, c.picks, c.height, c.marker_style) :
        throw(ArgumentError("chart \"$(c.title)\": marker needs one value per frame ($nf_all)"))
    for m in modes
        size(m.disp, 2) == nn || throw(ArgumentError("mode \"$(m.label)\": $nn nodes expected"))
    end
    return VizData(Float32.(model.x), pv_node, pv_part, pv_off, pv_fy, sv_pv, sv_side, faces, face_part, edges, edge_part, feature, feature_part, feature_from,
                   disp, stored, rng, fds, labels, [f.info for f in fr], kp, thin.(collect(Overlay, overlays)), thinc.(collect(Chart, charts)),
                   collect(Mode, modes), String.(collect(notes)), model.parts, model.up, (lo + hi) / 2, size_, default_scale)
end
