"""Public API for N-1 DC SCED nodal load headroom."""

function _resolve_bus(sys::System, bus::ACBus)
    resolved = get_component(ACBus, sys, get_name(bus))
    resolved === nothing && error("Bus $(get_name(bus)) not found in system")
    return resolved
end

function _resolve_bus(sys::System, bus::AbstractString)
    resolved = get_component(ACBus, sys, string(bus))
    resolved === nothing && error("Bus $bus not found in system")
    return resolved
end

function _result_row(stats::AbstractDict)
    return (
        bus = string(stats["bus"]),
        initial_time = stats["initial_time"] isa DateTime ? stats["initial_time"] :
                       DateTime(string(stats["initial_time"])),
        load_headroom_mw = Float64(stats["load_headroom_mw"]),
        solve_status = string(stats["solve_status"]),
        solve_ok = Bool(stats["solve_ok"]),
        solve_time_s = Float64(get(stats, "solve_time_s", NaN)),
        n_contingency_outages = Int(get(stats, "n_contingency_outages", 0)),
        n_registered_contingencies = Int(get(stats, "n_registered_contingencies", 0)),
        n_binding_constraints = Int(get(stats, "n_binding_constraints", 0)),
        top_binding_line = string(get(stats, "top_binding_line", "none")),
        top_binding_contingency = string(get(stats, "top_binding_contingency", "none")),
    )
end

"""
    find_load_headroom(sys, bus, initial_time; optimizer, contingencies=nothing, kwargs...) -> DataFrame

Compute maximum incremental load (nodal load headroom) at one bus and timestep under a
1-hour PTDF + N-1 DC SCED.

The caller-owned `sys` is **not** mutated: each solve deepcopies the system. Returns a
one-row `DataFrame` with columns `bus`, `initial_time`, `load_headroom_mw`, `solve_status`, etc.

# Arguments
- `sys::System`: PowerSystems system (with time series covering `initial_time`)
- `bus`: `ACBus` or bus name (`AbstractString`)
- `initial_time::DateTime`: SCED hour
- `optimizer`: JuMP optimizer (e.g. `optimizer_with_attributes(HiGHS.Optimizer, ...)`)

# Keyword arguments
- `contingencies`: [`ContingencySet`](@ref); default [`default_contingency_set`](@ref)
  (all available AC lines)
- `ptdf`: optional prebuilt PTDF / `VirtualPTDF` embed
- `L_max`: upper bound (pu) on the `InterruptiblePowerLoad` used to model incremental load;
  default sum of available generator maxima
- `contingency_K`: optional prune of outage set to top-K by rating
- `include_reserve_requirements`, `thermal_uc`, `hydro_dispatch_run_of_river`,
  `line_min_kv`, `monitored_line_min_kv`, `modeled_line_names`: template options
"""
function find_load_headroom(
    sys::System,
    bus::Union{ACBus, AbstractString},
    initial_time::DateTime;
    optimizer,
    contingencies::Union{ContingencySet, Nothing} = nothing,
    kwargs...,
)
    sys_run = deepcopy(sys)
    bus_run = _resolve_bus(sys_run, bus)
    stats = solve_max_load_1h(
        sys_run,
        bus_run,
        initial_time;
        optimizer = optimizer,
        contingencies = contingencies,
        kwargs...,
    )
    return DataFrame([_result_row(stats)])
end

"""
    find_load_headroom(sys, buses, initial_time; optimizer, contingencies=nothing, kwargs...) -> DataFrame

Batch form: one row per bus. Each bus solve uses an independent `deepcopy` of `sys`.

For a full-system sweep:

```julia
buses = collect(get_components(ACBus, sys))
df = find_load_headroom(sys, buses, t; optimizer)
```
"""
function find_load_headroom(
    sys::System,
    buses::AbstractVector,
    initial_time::DateTime;
    optimizer,
    contingencies::Union{ContingencySet, Nothing} = nothing,
    kwargs...,
)
    rows = NamedTuple[]
    for bus in buses
        sys_run = deepcopy(sys)
        bus_run = _resolve_bus(sys_run, bus)
        # ContingencySet holds component refs from the original sys; rebuild per copy.
        cont_run = if contingencies === nothing
            nothing
        else
            ContingencySet(;
                outage_branches = _branches_on_system(sys_run, contingencies.outage_branches),
                monitored_branches =
                    _branches_on_system(sys_run, contingencies.monitored_branches),
            )
        end
        stats = solve_max_load_1h(
            sys_run,
            bus_run,
            initial_time;
            optimizer = optimizer,
            contingencies = cont_run,
            kwargs...,
        )
        push!(rows, _result_row(stats))
    end
    return DataFrame(rows)
end
