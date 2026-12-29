# ---- per-frame arrays (the JavaScript in `viewer_app` mirrors these) --------------------------

"surface vertex positions of frame `k` (or of mode `mode`) at deformation `scale`"
function surface_positions(v::VizData, k::Int, scale::Real; mode::Int = 0)
    out = Vector{Point3f}(undef, length(v.sv_pv))
    U = mode > 0 ? v.modes[mode].disp : view(v.disp, :, :, k)
    for i in eachindex(v.sv_pv)
        s = v.sv_pv[i]; n = v.pv_node[s]; sg = v.sv_side[i]
        out[i] = Point3f(v.x[n, 1] + scale * U[1, n] + sg * v.pv_off[s, 1],
                         v.x[n, 2] + scale * U[2, n] + sg * v.pv_off[s, 2],
                         v.x[n, 3] + scale * U[3, n] + sg * v.pv_off[s, 3])
    end
    return out
end

# band coordinate in [0, 2 NBANDS + 2): sequential fields use the first NBANDS colors, then one gray band
# (yielded), diverging fields the next NBANDS, and the last band (NAN_BAND) marks points without a value
"band (0 … NBANDS-1 of the sequential palette) of category `i` of `n`, spread over the palette"
category_band(i::Integer, n::Integer) = n <= 1 ? 0 : round(Int, (clamp(i, 1, n) - 1) * (NBANDS - 1) / (n - 1))

function surface_colors(v::VizData, k::Int, fd::FieldDef, cmax::Real; mode::Int = 0)
    out = Vector{Float32}(undef, length(v.sv_pv))
    if mode > 0
        U = v.modes[mode].disp
        for i in eachindex(v.sv_pv)
            n = v.pv_node[v.sv_pv[i]]
            out[i] = NBANDS * clamp(hypot(U[1, n], U[2, n], U[3, n]), 0.0, 1 - 1e-6)
        end
        return out
    end
    if fd.kind == :plain
        isempty(fd.categories) && return fill!(out, NAN_BAND)
        n = length(fd.categories); off = color_offset(v.fields, fd)
        for i in eachindex(v.sv_pv)
            q = v.stored[fd.top][v.sv_pv[i], k]
            r = v.range[fd.top]
            c = q == QNAN ? 0 : round(Int, r[1] + q / 65534 * (r[2] - r[1]))
            out[i] = off >= 0 ? (c < 1 ? NAN_BAND : off + clamp(c, 1, n) - 1 + 0.5f0) : c <= 1 ? NAN_BAND : category_band(c - 1, n - 1) + 0.5f0
        end
        return out
    end
    if fd.kind == :cat
        n = length(fd.categories); off = color_offset(v.fields, fd)
        for i in eachindex(v.sv_pv)
            key = v.sv_side[i] > 0 ? fd.top : fd.bot
            q = v.stored[key][v.sv_pv[i], k]
            r = v.range[key]
            c = q == QNAN ? 0 : round(Int, r[1] + q / 65534 * (r[2] - r[1]))
            out[i] = c < 1 ? NAN_BAND : off >= 0 ? off + clamp(c, 1, n) - 1 + 0.5f0 : category_band(c, n) + 0.5f0
        end
        return out
    end
    lo, hi = fd.kind == :seq ? (0.0, float(cmax)) : (-float(cmax), float(cmax))
    base = fd.kind == :seq ? 0.0 : float(NBANDS + 1)
    for i in eachindex(v.sv_pv)
        key = v.sv_side[i] > 0 ? fd.top : fd.bot
        q = v.stored[key][v.sv_pv[i], k]
        if q == QNAN
            out[i] = NAN_BAND
        else
            r = v.range[key]
            val = r[1] + q / 65534 * (r[2] - r[1])
            out[i] = fd.yield && val >= YIELD_TOL * v.pv_fy[v.sv_pv[i]] ? NBANDS + 0.5f0 :
                     base + NBANDS * clamp((val - lo) / (hi - lo), 0.0, 1 - 1e-6)
        end
    end
    return out
end

segment_points(pos, segs) = Point3f[pos[i] for s in segs for i in s]

"points of an overlay for frame `k` at deformation `scale`: anchored node position plus the frame offset"
function overlay_points(v::VizData, o::Overlay, k::Int, scale::Real)
    kk = size(o.offset, 3) == 1 ? 1 : k
    return [begin
                a = o.anchor[i]
                a == 0 ? Point3f(o.offset[1, i, kk], o.offset[2, i, kk], o.offset[3, i, kk]) :
                         Point3f(v.x[a, 1] + scale * v.disp[1, a, k] + o.offset[1, i, kk],
                                 v.x[a, 2] + scale * v.disp[2, a, k] + o.offset[2, i, kk],
                                 v.x[a, 3] + scale * v.disp[3, a, k] + o.offset[3, i, kk])
            end for i in 1:npoints(o)]
end

"indices of the faces/edges of the visible parts"
_select(parts_vis::AbstractVector{Bool}, part::Vector{Int32}) = findall(i -> parts_vis[part[i]], eachindex(part))
