"""Contingency set construction for N-1 security-constrained SCED."""

"""
    ContingencySet

Outage and monitored branch sets for N-1 SCED, plus UUID map after
[`add_branch_outages!`](@ref).
"""
Base.@kwdef struct ContingencySet
    outage_branches::Vector{ACTransmission} = ACTransmission[]
    monitored_branches::Vector{ACTransmission} = ACTransmission[]
    branch_outage_to_UUID::Dict{ACTransmission, String} = Dict{ACTransmission, String}()
end

function _branch_min_endpoint_kv(branch::ACTransmission)
    arc = get_arc(branch)
    return min(get_base_voltage(get_from(arc)), get_base_voltage(get_to(arc)))
end

function _eligible_outage_branch(branch::ACTransmission; contingency_min_kv)
    get_available(branch) || return false
    if contingency_min_kv !== nothing
        return _branch_min_endpoint_kv(branch) >= Float64(contingency_min_kv)
    end
    return true
end

function _filter_lines_at_kv(sys::System; min_kv)
    lines = Line[]
    for line in get_components(Line, sys)
        _eligible_outage_branch(line; contingency_min_kv = min_kv) && push!(lines, line)
    end
    return lines
end

function _union_branches!(target::Vector{ACTransmission}, extra::AbstractVector{<:ACTransmission})
    seen = Set(target)
    for branch in extra
        branch in seen && continue
        push!(target, branch)
        push!(seen, branch)
    end
    return target
end

function _build_non_radial_outages(sys::System)
    non_radial = Line[]
    for bus in get_components(ACBus, sys)
        lines_at_bus = collect(
            get_components(
                x -> get_from(get_arc(x)) == bus || get_to(get_arc(x)) == bus,
                Line,
                sys,
            ),
        )
        if length(lines_at_bus) > 1
            append!(non_radial, lines_at_bus)
        end
    end
    arcs = unique(get_arc.(non_radial))
    outages = Line[]
    for arc in arcs
        lines_on_arc = collect(get_components(x -> get_arc(x) == arc, Line, sys))
        isempty(lines_on_arc) && continue
        push!(outages, first(lines_on_arc))
    end
    return unique(outages)
end

"""
    build_contingency_set(sys; contingency_min_kv=nothing, monitor_min_kv=...,
        mode=:all_available, attach_outages=false) -> ContingencySet

Build outage and monitored branch sets.

- `mode=:all_available` (default): every available `Line` at or above `contingency_min_kv`
  (when `nothing`, all available lines). Monitors match outages unless `monitor_min_kv` differs.
- `mode=:full_n1` / `:rts`: non-radial line N-1 outages; all lines monitored.
"""
function build_contingency_set(
    sys::System;
    contingency_min_kv = nothing,
    monitor_min_kv = contingency_min_kv,
    mode::Symbol = :all_available,
    attach_outages::Bool = false,
)
    mode = Symbol(mode)
    if mode in (:full_n1, :rts)
        outages = _build_non_radial_outages(sys)
        monitored = collect(get_components(Line, sys))
    else
        outages = _filter_lines_at_kv(sys; min_kv = contingency_min_kv)
        mon_kv = monitor_min_kv === nothing ? contingency_min_kv : monitor_min_kv
        monitored = _filter_lines_at_kv(sys; min_kv = mon_kv)
    end
    branch_outage_to_UUID = Dict{ACTransmission, String}()
    if attach_outages
        branch_outage_to_UUID = add_branch_outages!(sys, outages; monitored_components = monitored)
    end
    return ContingencySet(;
        outage_branches = collect(ACTransmission, outages),
        monitored_branches = collect(ACTransmission, monitored),
        branch_outage_to_UUID = branch_outage_to_UUID,
    )
end

"""
    default_contingency_set(sys; line_min_kv=nothing, kwargs...) -> ContingencySet

Pilot default: all available AC `Line` outages (optionally filtered by `line_min_kv`).
"""
function default_contingency_set(sys::System; line_min_kv = nothing, kwargs...)
    return build_contingency_set(
        sys;
        contingency_min_kv = line_min_kv,
        mode = :all_available,
        kwargs...,
    )
end

function _branch_on_system(sys::System, branch::ACTransmission)
    PSY.is_attached(branch, sys) && return branch
    T = typeof(branch)
    resolved = get_component(T, sys, get_name(branch))
    resolved === nothing &&
        error("$(T) $(get_name(branch)) is not attached to the system")
    return resolved
end

function _branches_on_system(sys::System, branches::AbstractVector{<:ACTransmission})
    return [_branch_on_system(sys, branch) for branch in branches]
end

"""
    add_branch_outages!(sys, outed_branches; monitored_components=nothing)

Attach `GeometricDistributionForcedOutage` supplemental attributes (PSI security pattern).
"""
function add_branch_outages!(
    sys::System,
    outed_branches::AbstractVector{<:ACTransmission};
    monitored_components = nothing,
)
    outed_branches = _branches_on_system(sys, outed_branches)
    if monitored_components !== nothing
        monitored_components = _branches_on_system(sys, collect(monitored_components))
    end
    branch_outage_to_UUID = Dict{ACTransmission, String}()
    for branch in outed_branches
        transition_data = GeometricDistributionForcedOutage(;
            mean_time_to_recovery = 10,
            outage_transition_probability = 0.9999,
        )
        if monitored_components !== nothing && isdefined(PSY, :set_monitored_components!)
            PSY.set_monitored_components!(transition_data, monitored_components)
        end
        add_supplemental_attribute!(sys, branch, transition_data)
        branch_outage_to_UUID[branch] = string(IS.get_uuid(transition_data))
    end
    return branch_outage_to_UUID
end

"""
    rank_and_prune_contingencies(cont_set; K, metric=:lodf_weighted_flow, scores=nothing)

Optional K-prune. Without flow scores, ranks by descending line rating.
"""
function rank_and_prune_contingencies(
    cont_set::ContingencySet;
    K::Int,
    metric::Symbol = :lodf_weighted_flow,
    scores::Union{AbstractDict{<:ACTransmission, <:Real}, Nothing} = nothing,
)
    outages = cont_set.outage_branches
    length(outages) <= K && return cont_set
    metric = Symbol(metric)
    if scores !== nothing
        ranked = sort(outages; by = l -> -Float64(get(scores, l, 0.0)))
    elseif metric == :lodf_weighted_flow
        ranked = sort(outages; by = l -> -Float64(get_rating(l)))
    else
        ranked = sort(outages; by = get_name)
    end
    pruned = ranked[1:K]
    new_uuids = Dict{ACTransmission, String}()
    for l in pruned
        haskey(cont_set.branch_outage_to_UUID, l) && (new_uuids[l] = cont_set.branch_outage_to_UUID[l])
    end
    return ContingencySet(;
        outage_branches = pruned,
        monitored_branches = cont_set.monitored_branches,
        branch_outage_to_UUID = new_uuids,
    )
end
