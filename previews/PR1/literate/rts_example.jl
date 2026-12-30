# # RTS multi-bus nodal load headroom
#
# This example loads the RTS-GMLC day-ahead system, picks a single hour, and
# evaluates nodal load headroom on a **subset** of buses so the docs
# CI stay cheap. Results are collected into a `DataFrame`.

using Dates
using DataFrames
using HiGHS
using JuMP
using NodalHeadroom
using PowerSystemCaseBuilder
using PowerSystems

sys = build_system(PSISystems, "RTS_GMLC_DA_sys_noForecast")
optimizer = optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false)

# Choose an hour covered by the RTS SingleTimeSeries year
initial_time = DateTime(2020, 1, 2, 12)

# Contingencies: RTS-style non-radial N-1, pruned for speed
cont = build_contingency_set(sys; mode = :full_n1)
cont = rank_and_prune_contingencies(cont; K = 20);

# Subset of buses for the published example (docs CI)
bus_names = ["Chuhsi", "Abel", "Adams"]
buses = ACBus[]
for name in bus_names
    b = get_component(ACBus, sys, name)
    b !== nothing && push!(buses, b)
end
isempty(buses) && (buses = collect(get_components(ACBus, sys))[1:min(3, end)])

df = find_load_headroom(
    sys,
    buses,
    initial_time;
    optimizer = optimizer,
    contingencies = cont,
    include_reserve_requirements = false,
)

df

# ## Full-system sweep
#
# To evaluate every bus (not run in docs CI):
#
# ```julia
# all_buses = collect(get_components(ACBus, sys))
# df_full = find_load_headroom(
#     sys, all_buses, initial_time;
#     optimizer, contingencies = cont,
#     include_reserve_requirements = false,
# )
# ```
