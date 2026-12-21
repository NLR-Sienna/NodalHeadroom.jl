using Test
using Dates
using DataFrames
using HiGHS
using JuMP
using NodalHeadroom
using PowerSystemCaseBuilder
using PowerSystems

const PSY = PowerSystems

@testset "NodalHeadroom RTS smoke" begin
    # noForecast: uniform SingleTimeSeries; DA-with-forecast mixes lengths
    sys = build_system(PSISystems, "RTS_GMLC_DA_sys_noForecast")
    optimizer = optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false)

    t0 = DateTime(2020, 1, 2, 12)
    bus = get_component(ACBus, sys, "Chuhsi")
    if bus === nothing
        bus = first(get_components(ACBus, sys))
    end

    cont = build_contingency_set(sys; mode = :full_n1)
    cont = rank_and_prune_contingencies(cont; K = 20)

    df = find_load_headroom(
        sys,
        bus,
        t0;
        optimizer = optimizer,
        contingencies = cont,
        include_reserve_requirements = false,
    )

    @test nrow(df) == 1
    @test df.solve_ok[1] == true
    @test df.solve_status[1] in ("OPTIMAL", "LOCALLY_SOLVED", "FEASIBLE_POINT")
    @test df.load_headroom_mw[1] > 0
    @test isfinite(df.load_headroom_mw[1])
    @test df.n_registered_contingencies[1] > 0

    # Caller system not mutated with interruptible load
    @test isnothing(get_component(InterruptiblePowerLoad, sys, "added_load"))
end
