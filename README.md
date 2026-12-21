# NodalHeadroom.jl

N-1 DC SCED nodal load headroom for [PowerSystems.jl](https://github.com/Sienna-Platform/PowerSystems.jl) systems: compute the maximum incremental load a user-chosen bus can serve at a given timestep under thermal limits, N-1 branch contingencies, and generation re-dispatch margin ([PowerSimulations.jl](https://github.com/Sienna-Platform/PowerSimulations.jl)). Internally, incremental load is modeled via a dispatchable `InterruptiblePowerLoad`.

## Installation

```julia
using Pkg
Pkg.add(url="https://github.com/NLR-Sienna/NodalHeadroom.jl")
```

Or develop from a local clone:

```julia
Pkg.develop(path="path/to/NodalHeadroom.jl")
```

## Usage

```julia
using Dates
using HiGHS
using JuMP
using NodalHeadroom
using PowerSystemCaseBuilder
using PowerSystems

sys = build_system(PSISystems, "RTS_GMLC_DA_sys_noForecast")
optimizer = optimizer_with_attributes(HiGHS.Optimizer, "output_flag" => false)
bus = first(get_components(ACBus, sys))
t = DateTime(2020, 1, 2, 12)  # must be covered by system time series

df = find_load_headroom(sys, bus, t; optimizer)
# df.load_headroom_mw, df.solve_status, ...

# Batch over a subset of buses (or all nodes)
buses = collect(get_components(ACBus, sys))[1:5]
df_all = find_load_headroom(sys, buses, t; optimizer)

# Full-system sweep
# buses = collect(get_components(ACBus, sys))
# df_full = find_load_headroom(sys, buses, t; optimizer)
```

Default contingencies are all available AC `Line` outages. Pass a custom
[`ContingencySet`](@ref) or use `contingency_K` to prune.

## Documentation

Build locally:

```bash
julia --project=docs -e 'using Pkg; Pkg.develop(PackageSpec(path=pwd())); Pkg.instantiate()'
julia --project=docs docs/make.jl
```

## Compatibility

Requires PowerSimulations with `SecurityConstrainedStaticBranch` (compat `0.37`–`0.38`).
Tests use HiGHS and RTS via PowerSystemCaseBuilder.

## License

BSD 3-Clause. See [LICENSE](LICENSE).
