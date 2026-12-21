# NodalHeadroom.jl

Evaluate nodal load headroom (thermal + generation re-dispatch margin) at a chosen
bus and timestep on a caller-owned
[`PowerSystems.System`](https://sienna-platform.github.io/PowerSystems.jl/stable/)
using a 1-hour PTDF + N-1 DC SCED.

```@contents
Pages = ["api.md", "rts_example.md"]
Depth = 2
```

## Quick start

```julia
using Dates, HiGHS, JuMP, NodalHeadroom, PowerSystems

df = find_load_headroom(sys, bus, initial_time; optimizer)
```

See [RTS example](rts_example.md) for a multi-bus DataFrame workflow and
[Public API](api.md) for function reference.
