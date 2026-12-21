"""Minimal PSI device-model registration for N-1 DC SCED."""

function _energy_storage_device_model(; reservation::Bool = true)
    return DeviceModel(
        EnergyReservoirStorage,
        SSS.StorageDispatchWithReserves;
        attributes = Dict{String, Any}(
            "reservation" => reservation,
            "cycling_limits" => false,
            "energy_target" => false,
            "complete_coverage" => false,
            "regularization" => false,
        ),
    )
end

function _hydro_pump_device_model(; reservation::Bool = true)
    return DeviceModel(
        HydroPumpTurbine,
        HPS.HydroPumpEnergyDispatch;
        attributes = Dict{String, Any}("reservation" => reservation),
    )
end

"""
    register_injection_models!(template, sys; thermal_uc=false, sced=true,
        hydro_dispatch_run_of_river=true)

Register injection device models present in `sys` for SCED (thermal LP,
hydro RoR, interruptible load, renewables, storage when present).
"""
function register_injection_models!(
    template::ProblemTemplate,
    sys::System;
    thermal_uc::Bool = false,
    sced::Bool = true,
    hydro_dispatch_run_of_river::Bool = true,
)
    thermal_model = if sced && !thermal_uc
        ThermalBasicDispatch
    elseif thermal_uc
        ThermalBasicUnitCommitment
    else
        ThermalBasicDispatch
    end
    set_device_model!(template, ThermalStandard, thermal_model)
    if !isempty(collect(get_components(ThermalMultiStart, sys)))
        set_device_model!(template, ThermalMultiStart, thermal_model)
    end
    set_device_model!(template, RenewableDispatch, RenewableFullDispatch)
    set_device_model!(template, PowerLoad, StaticPowerLoad)
    if !isempty(collect(get_components(StandardLoad, sys)))
        set_device_model!(template, StandardLoad, StaticPowerLoad)
    end
    sced && set_device_model!(template, InterruptiblePowerLoad, PowerLoadDispatch)
    if !isempty(collect(get_components(AreaInterchange, sys)))
        set_device_model!(template, AreaInterchange, StaticBranch)
    end
    if !isempty(collect(get_components(RenewableNonDispatch, sys)))
        set_device_model!(template, RenewableNonDispatch, FixedOutput)
    end
    if !isempty(collect(get_components(SynchronousCondenser, sys)))
        set_device_model!(template, SynchronousCondenser, SynchronousCondenserBasicDispatch)
    end
    if !isempty(collect(get_components(EnergyReservoirStorage, sys)))
        set_device_model!(template, _energy_storage_device_model(; reservation = !sced))
    end
    if !isempty(collect(get_components(HydroDispatch, sys)))
        hydro_form =
            hydro_dispatch_run_of_river ? HPS.HydroDispatchRunOfRiver :
            HPS.HydroDispatchRunOfRiverBudget
        set_device_model!(template, HydroDispatch, hydro_form)
    end
    if !isempty(collect(get_components(HydroTurbine, sys)))
        set_device_model!(
            template,
            HydroTurbine,
            sced ? HPS.HydroTurbineEnergyDispatch : HPS.HydroTurbineEnergyCommitment,
        )
    end
    if !isempty(collect(get_components(HydroReservoir, sys)))
        set_device_model!(template, HydroReservoir, HPS.HydroEnergyModelReservoir)
    end
    if !isempty(collect(get_components(HydroPumpTurbine, sys)))
        if sced
            set_device_model!(template, _hydro_pump_device_model(; reservation = false))
        else
            set_device_model!(template, HydroPumpTurbine, HPS.HydroPumpEnergyCommitment)
        end
    end
    return template
end

function _modeled_line_name_predicate(modeled_line_names)
    modeled_line_names === nothing && return _ -> true
    names = Set(string.(modeled_line_names))
    isempty(names) && return _ -> true
    return x -> get_name(x) in names
end

function _branch_endpoint_min_kv(branch::ACTransmission)
    arc = get_arc(branch)
    return min(get_base_voltage(get_from(arc)), get_base_voltage(get_to(arc)))
end

"""
    register_branch_models!(template, sys; sced=true, line_min_kv=nothing,
        monitored_line_min_kv=nothing, modeled_line_names=nothing)

Register `Line` / `MonitoredLine` with `SecurityConstrainedStaticBranch` when `sced=true`,
plus HVDC lossless models when present. Transformers remain unregistered (NF).
"""
function register_branch_models!(
    template::ProblemTemplate,
    sys::System;
    sced::Bool = true,
    line_min_kv::Union{Nothing, Real} = nothing,
    monitored_line_min_kv::Union{Nothing, Real} = nothing,
    modeled_line_names = nothing,
)
    branch_model = sced ? SecurityConstrainedStaticBranch : StaticBranch
    name_ok = _modeled_line_name_predicate(modeled_line_names)
    filtering = !(
        line_min_kv === nothing &&
        monitored_line_min_kv === nothing &&
        modeled_line_names === nothing
    )
    function _branch_kv_filter(kv)
        return x ->
            get_available(x) &&
            (kv === nothing || _branch_endpoint_min_kv(x) >= Float64(kv)) &&
            name_ok(x)
    end
    type_kv = Dict(Line => line_min_kv, MonitoredLine => monitored_line_min_kv)
    for T in (Line, MonitoredLine)
        isempty(collect(get_components(T, sys))) && continue
        if !filtering
            set_device_model!(template, T, branch_model)
        else
            set_device_model!(
                template,
                DeviceModel(
                    T,
                    branch_model;
                    attributes = Dict("filter_function" => _branch_kv_filter(type_kv[T])),
                ),
            )
        end
    end
    for T in (TwoTerminalGenericHVDCLine, TwoTerminalVSCLine, TwoTerminalLCCLine)
        isempty(collect(get_components(T, sys))) && continue
        set_device_model!(template, T, HVDCTwoTerminalLossless)
    end
    return template
end

function register_transmission_interface_models!(
    template::ProblemTemplate,
    sys::System;
    use_slacks::Bool = true,
)
    isempty(collect(get_components(get_available, TransmissionInterface, sys))) &&
        return template
    set_service_model!(
        template,
        ServiceModel(TransmissionInterface, ConstantMaxInterfaceFlow; use_slacks = use_slacks),
    )
    return template
end

function _add_reserve_service_models!(template::ProblemTemplate, sys::System)
    for reserve in get_components(Reserve, sys)
        get_available(reserve) || continue
        svc_type = typeof(reserve)
        svc_type.name.name in (:VariableReserve, :ConstantReserve) || continue
        set_service_model!(
            template,
            ServiceModel(svc_type, RangeReserve, get_name(reserve); use_slacks = false),
        )
    end
    return template
end
