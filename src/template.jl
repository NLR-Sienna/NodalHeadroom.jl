"""SCED problem template (PTDF + N-1 SecurityConstrainedStaticBranch)."""

_has_area_interchange(sys::System) = !isempty(collect(get_components(AreaInterchange, sys)))

network_model_type(sys::System) =
    _has_area_interchange(sys) ? AreaPTDFPowerModel : PTDFPowerModel

function fresh_ptdf_network_model(;
    network_type = PTDFPowerModel,
    use_slacks::Bool = false,
    reduce_radial_branches::Bool = false,
    reduce_degree_two_branches::Bool = false,
)
    return NetworkModel(
        network_type;
        use_slacks = use_slacks,
        reduce_radial_branches = reduce_radial_branches,
        reduce_degree_two_branches = reduce_degree_two_branches,
    )
end

function scrub_ptdf_template_network_state!(template::ProblemTemplate)
    empty!(PSI.get_network_model(template).modeled_ac_branch_types)
    return template
end

function _set_sced_device_models!(
    template::ProblemTemplate,
    sys::System;
    thermal_uc::Bool = false,
    skip_branch_registration::Bool = false,
    line_min_kv = nothing,
    monitored_line_min_kv = nothing,
    modeled_line_names = nothing,
    hydro_dispatch_run_of_river::Bool = true,
)
    register_injection_models!(
        template,
        sys;
        thermal_uc = thermal_uc,
        sced = true,
        hydro_dispatch_run_of_river = hydro_dispatch_run_of_river,
    )
    if !skip_branch_registration
        register_branch_models!(
            template,
            sys;
            sced = true,
            line_min_kv = line_min_kv,
            monitored_line_min_kv = monitored_line_min_kv,
            modeled_line_names = modeled_line_names,
        )
        register_transmission_interface_models!(template, sys)
    end
    return template
end

"""
    build_sced_template(contingencies, sys; ptdf=nothing, thermal_uc=false, ...) -> ProblemTemplate

DC PTDF-family network with `SecurityConstrainedStaticBranch` on `Line`/`MonitoredLine`.
Branch outages come from supplemental attributes on `sys` (see [`add_branch_outages!`](@ref)).
`modf` is never embedded — PSI builds `VirtualMODF` during instantiate.
"""
function build_sced_template(
    contingencies::ContingencySet,
    sys::System;
    ptdf = nothing,
    modf = nothing,
    include_reserve_requirements::Bool = true,
    thermal_uc::Bool = false,
    skip_branch_registration::Bool = false,
    line_min_kv = nothing,
    monitored_line_min_kv = nothing,
    modeled_line_names = nothing,
    hydro_dispatch_run_of_river::Bool = true,
)
    modf === nothing ||
        @debug "build_sced_template: MODF always rebuilt from sys (ignoring provided matrix)"
    network_type = network_model_type(sys)
    network_model = if ptdf === nothing
        fresh_ptdf_network_model(; network_type = network_type)
    else
        NetworkModel(
            network_type;
            PTDF_matrix = ptdf,
            use_slacks = false,
            reduce_radial_branches = false,
            reduce_degree_two_branches = false,
        )
    end
    template = ProblemTemplate(network_model)
    _set_sced_device_models!(
        template,
        sys;
        thermal_uc = thermal_uc,
        skip_branch_registration = skip_branch_registration,
        line_min_kv = line_min_kv,
        monitored_line_min_kv = monitored_line_min_kv,
        modeled_line_names = modeled_line_names,
        hydro_dispatch_run_of_river = hydro_dispatch_run_of_river,
    )
    include_reserve_requirements && _add_reserve_service_models!(template, sys)
    return template
end
