"""1 h max-load DC SCED solve helpers."""

function _system_load_time_start(sys::System)
    for load in get_components(get_available, PowerLoad, sys)
        for ts_type in (PSY.DeterministicSingleTimeSeries, PSY.Deterministic, SingleTimeSeries)
            try
                arr = IS.get_time_series_array(
                    ts_type,
                    load,
                    "max_active_power";
                    ignore_scaling_factors = false,
                )
                stamps = TimeSeries.timestamp(arr)
                !isempty(stamps) && return first(stamps)
            catch
            end
        end
    end
    for load in get_components(get_available, StandardLoad, sys)
        for ts_type in (PSY.DeterministicSingleTimeSeries, PSY.Deterministic, SingleTimeSeries)
            try
                arr = IS.get_time_series_array(
                    ts_type,
                    load,
                    "max_active_power";
                    ignore_scaling_factors = false,
                )
                stamps = TimeSeries.timestamp(arr)
                !isempty(stamps) && return first(stamps)
            catch
            end
        end
    end
    error("Could not determine load time series start for system $(get_name(sys))")
end

function _available_time_series_hours(sys::System)
    for load in get_components(get_available, PowerLoad, sys)
        for ts_type in (PSY.DeterministicSingleTimeSeries, PSY.Deterministic, SingleTimeSeries)
            try
                arr = IS.get_time_series_array(
                    ts_type,
                    load,
                    "max_active_power";
                    ignore_scaling_factors = false,
                )
                n = length(TimeSeries.values(arr))
                n > 0 && return min(n, 8760)
            catch
            end
        end
    end
    return 8760
end

"""
Align hourly `SingleTimeSeries` lengths so `transform_single_time_series!` succeeds.
Truncates series longer than the load-profile target (cap 8760) and removes shorter
hourly STS that would conflict (e.g. 48 h reserve stubs on RTS DA-with-forecast cases).
"""
function prepare_system_time_series!(sys::System)
    n_target = _available_time_series_hours(sys)
    for comp in IS.iterate_components_with_time_series(sys.data; time_series_type = SingleTimeSeries)
        for meta in collect(IS.get_time_series_metadata(comp; time_series_type = SingleTimeSeries))
            meta.resolution == Hour(1) || continue
            feat_kw = (; pairs(meta.features)...)
            if meta.length > n_target
                ts = IS.get_time_series(
                    SingleTimeSeries,
                    comp,
                    meta.name;
                    resolution = meta.resolution,
                    feat_kw...,
                )
                ta_new = ts.data[1:n_target]
                new_ts = SingleTimeSeries(;
                    name = ts.name,
                    data = ta_new,
                    resolution = ts.resolution,
                    scaling_factor_multiplier = ts.scaling_factor_multiplier,
                )
                PSY.remove_time_series!(
                    sys,
                    SingleTimeSeries,
                    comp,
                    ts.name;
                    resolution = ts.resolution,
                    feat_kw...,
                )
                add_time_series!(sys, comp, new_ts)
            elseif meta.length < n_target
                PSY.remove_time_series!(
                    sys,
                    SingleTimeSeries,
                    comp,
                    meta.name;
                    resolution = meta.resolution,
                    feat_kw...,
                )
            end
        end
    end
    return sys
end

function _zero_start_market_bid_cost()
    return MarketBidCost(;
        no_load_cost = 0.0,
        start_up = (hot = 0.0, warm = 0.0, cold = 0.0),
        shut_down = 0.0,
    )
end

function _zero_operation_cost!(comp)
    hasfield(typeof(comp), :operation_cost) || return
    oc = get_operation_cost(comp)
    cost = if oc isa ThermalGenerationCost
        ThermalGenerationCost(;
            variable = zero(CostCurve),
            fixed = 0.0,
            start_up = 0.0,
            shut_down = 0.0,
        )
    elseif oc isa HydroGenerationCost
        HydroGenerationCost(; variable = zero(CostCurve), fixed = 0.0)
    elseif oc isa HydroReservoirCost
        HydroReservoirCost(;
            level_shortage_cost = 0.0,
            level_surplus_cost = 0.0,
            spillage_cost = 0.0,
        )
    elseif oc isa RenewableGenerationCost
        RenewableGenerationCost(;
            variable = zero(CostCurve),
            curtailment_cost = zero(CostCurve),
            fixed = 0.0,
        )
    elseif oc isa StorageCost
        StorageCost(;
            charge_variable_cost = zero(CostCurve),
            discharge_variable_cost = zero(CostCurve),
            fixed = 0.0,
            start_up = 0.0,
            shut_down = 0.0,
            energy_shortage_cost = 0.0,
            energy_surplus_cost = 0.0,
        )
    elseif oc isa LoadCost
        LoadCost(; variable = zero(CostCurve), fixed = 0.0)
    elseif oc isa MarketBidCost
        _zero_start_market_bid_cost()
    elseif oc isa ImportExportCost
        ImportExportCost(nothing)
    else
        @warn "Generator cost type not zeroed" component = get_name(comp) cost_type = typeof(oc)
        return
    end
    set_operation_cost!(comp, cost)
    return
end

function zero_generator_costs!(system::System)
    for comp in get_components(StaticInjection, system)
        _zero_operation_cost!(comp)
    end
    for comp in get_components(HydroReservoir, system)
        _zero_operation_cost!(comp)
    end
    return system
end

function _prepare_thermal_for_sced!(sys::System)
    for gen in get_components(get_available, ThermalStandard, sys)
        lim = get_active_power_limits(gen)
        set_active_power_limits!(gen, (min = 0.0, max = lim.max))
    end
    return sys
end

function _prepare_hydro_for_sced!(sys::System)
    for pump in get_components(get_available, HydroPumpTurbine, sys)
        lim = get_active_power_limits(pump)
        set_active_power_limits!(pump, (min = 0.0, max = lim.max))
        plim = get_active_power_limits_pump(pump)
        set_active_power_limits_pump!(pump, (min = 0.0, max = plim.max))
    end
    for turb in get_components(get_available, HydroTurbine, sys)
        lim = get_active_power_limits(turb)
        set_active_power_limits!(turb, (min = 0.0, max = lim.max))
    end
    return sys
end

function _default_l_max_pu(sys::System)
    total = 0.0
    for gen in get_components(Generator, sys)
        get_available(gen) || continue
        total += Float64(get_max_active_power(gen))
    end
    total > 0 || error("L_max: no available generator max_active_power in system")
    return total
end

"""
    add_interruptible_load!(sys, bus, L_max; time_start, name, time_array_length)

Attach `InterruptiblePowerLoad` with hourly `max_active_power` time series.
`L_max` is in system per-unit (same units as generator max_active_power before base conversion).
"""
function add_interruptible_load!(
    sys::System,
    bus::ACBus,
    L_max::Real;
    time_start::Union{DateTime, Nothing} = nothing,
    name::String = SCED_LOAD_NAME,
    time_array_length::Union{Int, Nothing} = nothing,
)
    resolution = Hour(1)
    time_start = something(time_start, _system_load_time_start(sys))
    time_array_length = something(time_array_length, _available_time_series_hours(sys))
    added_load = InterruptiblePowerLoad(;
        name = name,
        available = true,
        bus = bus,
        active_power = 0.0,
        reactive_power = 0.0,
        max_active_power = Float64(L_max),
        max_reactive_power = 0.0,
        base_power = get_base_power(sys),
        operation_cost = LoadCost(;
            variable = CostCurve(; value_curve = LinearCurve(1.0, 0.0)),
            fixed = 0.0,
        ),
    )
    add_component!(sys, added_load)
    ta = TimeArray(
        range(time_start; step = resolution, length = time_array_length),
        Float64(L_max) .* ones(time_array_length),
    )
    ts = SingleTimeSeries(; name = "max_active_power", data = ta)
    add_time_series!(sys, added_load, ts)
    return added_load
end

function assert_registered_outages!(model::DecisionModel, cont_set::ContingencySet)
    template = PSI.get_template(model)
    network = PSI.get_network_model(template)
    modf = PSI.get_MODF_matrix(network)
    n_outages = length(cont_set.outage_branches)
    if modf === nothing
        n_outages > 0 && error(
            "MODF matrix is nothing but n_contingency_outages=$n_outages " *
            "(n_registered_contingencies=0); check branch models",
        )
        return 0
    end
    registered = Set(string.(keys(PNM.get_registered_contingencies(modf))))
    n_registered = length(registered)
    if n_outages > 0 && n_registered == 0
        error(
            "n_registered_contingencies=0 with n_contingency_outages=$n_outages " *
            "(no SecurityConstrainedStaticBranch models?)",
        )
    end
    missing_uuids = String[]
    for (_, uuid) in cont_set.branch_outage_to_UUID
        string(uuid) in registered && continue
        push!(missing_uuids, string(uuid))
    end
    isempty(missing_uuids) ||
        error("MODF missing registered contingencies: $(join(missing_uuids, ", "))")
    return n_registered
end

function _sced_solve_status_from_model(model::DecisionModel)
    run_status = PSI.get_run_status(model)
    stats = get_optimizer_stats(model)
    if run_status != RunStatus.SUCCESSFULLY_FINALIZED
        try
            ts = stats.termination_status
            ts != 0 && return string(MathOptInterface.TerminationStatusCode(ts))
        catch
        end
        try
            jump = get_jump_model(get_optimization_container(model))
            return string(
                MathOptInterface.TerminationStatusCode(Int(JuMP.termination_status(jump))),
            )
        catch
            return "INFEASIBLE"
        end
    end
    try
        return string(MathOptInterface.TerminationStatusCode(stats.termination_status))
    catch
        return "UNKNOWN"
    end
end

function _read_interruptible_load_mw(
    results::OptimizationProblemResults,
    name::String = SCED_LOAD_NAME,
)
    vars = read_variables(results)
    key = "ActivePowerVariable__InterruptiblePowerLoad"
    haskey(vars, key) || return NaN
    df = vars[key]
    name_col = :name in propertynames(df) ? :name : :component_name
    rows = df[df[!, name_col] .== name, :]
    isempty(rows) && return NaN
    return Float64(first(rows.value))
end

function _transmission_endpoint_min_kv(branch::ACTransmission)
    arc = get_arc(branch)
    return min(get_base_voltage(get_from(arc)), get_base_voltage(get_to(arc)))
end
_transmission_endpoint_min_kv(::Component) = NaN

_component_label(x::Component) = get_name(x)
_component_label(x::Base.UUID) = string(x)
_component_label(x::JuMP.Containers.DenseAxisArrayKey) = _component_label(first(x.I))
_component_label(x) = string(x)

_constraint_index_slots(idx) = begin
    idx isa JuMP.Containers.DenseAxisArrayKey && return idx.I
    idx isa Tuple && return idx
    return (idx,)
end

function _base_case_branch_name(idx)
    return _component_label(first(_constraint_index_slots(idx)))
end

function _post_ctg_outage_and_branch(idx)
    slots = _constraint_index_slots(idx)
    length(slots) >= 2 && return slots[1], slots[2]
    return slots[1], slots[1]
end

function _dual_record_status(d, dual_tol::Real)
    isfinite(d) || return :nonfinite
    abs(d) > dual_tol || return :below_tol
    return :binding
end

function _each_constraint_dual(cons)
    if cons isa JuMP.Containers.SparseAxisArray
        return ((idx, JuMP.dual(cref)) for (idx, cref) in cons.data)
    end
    duals = JuMP.dual.(cons)
    return ((idx, duals[idx]) for idx in keys(duals))
end

const _BindingHit = Tuple{String, String, String, Float64, Float64, String}

function _empty_binding_summary(; n_nonfinite_duals::Int = 0, duals_available::Bool = false)
    return Dict{String, Any}(
        "n_binding_constraints" => 0,
        "top_binding_line" => "none",
        "top_binding_contingency" => "none",
        "n_base_case_binds" => 0,
        "n_post_ctg_binds" => 0,
        "n_nonfinite_duals" => n_nonfinite_duals,
        "duals_available" => duals_available,
    )
end

function _flow_dual_hit(
    idx,
    d,
    dual_tol::Real,
    type::Type,
    sys::System,
    constraint_class::AbstractString,
    uuid_to_name::AbstractDict,
)::Tuple{Symbol, Union{Nothing, _BindingHit}}
    status = _dual_record_status(d, dual_tol)
    status === :binding || return status, nothing
    if constraint_class == "post_contingency"
        uuid, b = _post_ctg_outage_and_branch(idx)
        cont_name = get(uuid_to_name, string(uuid), _component_label(uuid))
        branch_name = _component_label(b)
    else
        branch_name = _base_case_branch_name(idx)
        cont_name = "base"
    end
    branch = get_component(type, sys, branch_name)
    branch_label = branch === nothing ? branch_name : get_name(branch)
    endpoint_kv = branch === nothing ? NaN : _transmission_endpoint_min_kv(branch)
    hit = (
        _component_label(branch_label),
        _component_label(cont_name),
        string(constraint_class),
        abs(Float64(d)),
        Float64(endpoint_kv),
        string(nameof(type)),
    )
    return :binding, hit
end

function _binding_constraint_summary(model::DecisionModel, sys::System, cont_set::ContingencySet)
    try
        container = PSI.get_optimization_container(model)
        cons = container.constraints
        dual_tol = 1e-6
        binding_hits = _BindingHit[]
        n_nonfinite = 0
        n_finite = 0
        uuid_to_name =
            Dict(string(v) => get_name(k) for (k, v) in cont_set.branch_outage_to_UUID)
        constraint_specs = (
            (FlowRateConstraint, "base_case"),
            (PostContingencyFlowRateConstraint, "post_contingency"),
            (FlowLimitConstraint, "base_case"),
        )
        for type in unique(typeof.(collect(get_components(Branch, sys))))
            for (constraint_type, constraint_class) in constraint_specs
                for meta in ("lb", "ub")
                    key = PSI.ConstraintKey(constraint_type, type, meta)
                    haskey(cons, key) || continue
                    try
                        for (idx, d) in _each_constraint_dual(cons[key])
                            status, hit = _flow_dual_hit(
                                idx,
                                d,
                                dual_tol,
                                type,
                                sys,
                                constraint_class,
                                uuid_to_name,
                            )
                            if status === :nonfinite
                                n_nonfinite += 1
                                continue
                            elseif status === :below_tol
                                n_finite += 1
                                continue
                            end
                            n_finite += 1
                            push!(binding_hits, hit)
                        end
                    catch err
                        @warn "Could not summarize binding constraints" exception = err
                    end
                end
            end
        end
        duals_available = n_finite > 0
        if isempty(binding_hits)
            return _empty_binding_summary(;
                n_nonfinite_duals = n_nonfinite,
                duals_available = duals_available,
            )
        end
        sort!(binding_hits; by = x -> -x[4])
        top_line, top_cont, _, _, _, _ = binding_hits[1]
        n_base = count(h -> h[3] == "base_case", binding_hits)
        n_post = length(binding_hits) - n_base
        return Dict{String, Any}(
            "n_binding_constraints" => length(binding_hits),
            "top_binding_line" => top_line,
            "top_binding_contingency" => top_cont,
            "n_base_case_binds" => n_base,
            "n_post_ctg_binds" => n_post,
            "n_nonfinite_duals" => n_nonfinite,
            "duals_available" => duals_available,
        )
    catch err
        @warn "Could not summarize binding constraints" exception = err
        return _empty_binding_summary()
    end
end

"""
    solve_max_load_1h(sys, bus, timestamp; optimizer, contingencies, ptdf, L_max, ...) -> Dict

Single-hour LP maximizing incremental load headroom at `timestamp`. Mutates `sys` in place
(caller should pass a deepcopy). Returns a stats `Dict` with `load_headroom_mw`, `solve_status`, etc.
"""
function solve_max_load_1h(
    sys::System,
    bus::ACBus,
    timestamp::DateTime;
    optimizer,
    contingencies::Union{ContingencySet, Nothing} = nothing,
    ptdf = nothing,
    L_max::Union{Nothing, Real} = nothing,
    include_reserve_requirements::Bool = true,
    thermal_uc::Bool = false,
    hydro_dispatch_run_of_river::Bool = true,
    line_min_kv = nothing,
    monitored_line_min_kv = nothing,
    modeled_line_names = nothing,
    contingency_K::Union{Nothing, Int} = nothing,
)
    set_units_base_system!(sys, "SYSTEM_BASE")
    zero_generator_costs!(sys)
    _prepare_thermal_for_sced!(sys)
    _prepare_hydro_for_sced!(sys)
    prepare_system_time_series!(sys)

    if isnothing(contingencies)
        contingencies = default_contingency_set(sys; line_min_kv = line_min_kv)
    end
    if contingency_K !== nothing
        contingencies = rank_and_prune_contingencies(contingencies; K = contingency_K)
    end

    branch_outage_to_UUID = add_branch_outages!(
        sys,
        contingencies.outage_branches;
        monitored_components = contingencies.monitored_branches,
    )
    cont_set = ContingencySet(;
        outage_branches = contingencies.outage_branches,
        monitored_branches = contingencies.monitored_branches,
        branch_outage_to_UUID = branch_outage_to_UUID,
    )
    l_max = something(L_max, _default_l_max_pu(sys))
    add_interruptible_load!(sys, bus, l_max; time_array_length = _available_time_series_hours(sys))
    transform_single_time_series!(sys, Hour(1), Hour(1))

    template = build_sced_template(
        cont_set,
        sys;
        ptdf = ptdf,
        thermal_uc = thermal_uc,
        hydro_dispatch_run_of_river = hydro_dispatch_run_of_river,
        include_reserve_requirements = include_reserve_requirements,
        line_min_kv = line_min_kv,
        monitored_line_min_kv = monitored_line_min_kv,
        modeled_line_names = modeled_line_names,
    )
    scrub_ptdf_template_network_state!(template)

    t0 = time()
    work_dir = mktempdir(; cleanup = true)
    model = DecisionModel(
        template,
        sys;
        name = "SCED_MAXLOAD",
        optimizer = optimizer,
        horizon = Hour(1),
        check_numerical_bounds = false,
        optimizer_solve_log_print = false,
        store_variable_names = true,
        calculate_conflict = false,
        allow_fails = true,
        initial_time = timestamp,
    )
    build_status = build!(model; output_dir = work_dir)
    build_status == PSI.ModelBuildStatus.BUILT || error("SCED build failed: $build_status")
    n_registered = assert_registered_outages!(model, cont_set)

    solve_ok = true
    results = nothing
    try
        solve!(model; export_optimization_problem = false, export_problem_results = false)
        if PSI.get_run_status(model) == RunStatus.SUCCESSFULLY_FINALIZED
            results = OptimizationProblemResults(model)
        else
            solve_ok = false
        end
    catch err
        @warn "SCED solve failed" bus = get_name(bus) timestamp = timestamp exception = err
        solve_ok = false
    end

    solve_time_s = time() - t0
    status = _sced_solve_status_from_model(model)
    status_ok = status in ("OPTIMAL", "LOCALLY_SOLVED", "FEASIBLE_POINT")
    failed = !solve_ok || !status_ok
    if failed
        solve_ok = false
    end

    base_mw = Float64(get_base_power(sys))
    L_max_mw = Float64(l_max) * base_mw
    load_headroom_mw = results === nothing ? NaN : _read_interruptible_load_mw(results)
    if isfinite(load_headroom_mw)
        load_headroom_mw = min(load_headroom_mw, L_max_mw)
    end
    binding_summary = _binding_constraint_summary(model, sys, cont_set)

    return merge(
        Dict{String, Any}(
            "bus" => get_name(bus),
            "initial_time" => timestamp,
            "load_headroom_mw" => load_headroom_mw,
            "solve_status" => status,
            "solve_ok" => solve_ok,
            "solve_time_s" => solve_time_s,
            "n_contingency_outages" => length(cont_set.outage_branches),
            "n_registered_contingencies" => n_registered,
            "L_max_pu" => Float64(l_max),
        ),
        binding_summary,
    )
end
