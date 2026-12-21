using Documenter
using Documenter: Remotes
using Literate
using NodalHeadroom

const LITERATE_DIR = joinpath(@__DIR__, "src", "literate")
const OUT_DIR = joinpath(@__DIR__, "src")

# Set NH_DOCS_EXECUTE=false to reuse a previously generated rts_example.md (faster local builds).
const EXECUTE_LITERATE = get(ENV, "NH_DOCS_EXECUTE", "true") != "false"

Literate.markdown(
    joinpath(LITERATE_DIR, "rts_example.jl"),
    OUT_DIR;
    documenter = true,
    execute = EXECUTE_LITERATE,
    name = "rts_example",
)

makedocs(;
    modules = [NodalHeadroom],
    authors = "NLR-Sienna contributors",
    sitename = "NodalHeadroom.jl",
    repo = Remotes.GitHub("NLR-Sienna", "NodalHeadroom.jl"),
    remotes = nothing,
    format = Documenter.HTML(;
        prettyurls = get(ENV, "CI", "false") == "true",
        canonical = "https://NLR-Sienna.github.io/NodalHeadroom.jl",
        edit_link = "main",
        repolink = "https://github.com/NLR-Sienna/NodalHeadroom.jl",
    ),
    pages = [
        "Home" => "index.md",
        "RTS example" => "rts_example.md",
        "Public API" => "api.md",
    ],
    checkdocs = :exports,
    warnonly = [:missing_docs, :cross_references, :docs_block],
)

if get(ENV, "CI", "false") == "true" &&
   (haskey(ENV, "DOCUMENTER_KEY") || haskey(ENV, "GITHUB_TOKEN"))
    deploydocs(;
        repo = "github.com/NLR-Sienna/NodalHeadroom.jl",
        target = "build",
        branch = "gh-pages",
        devbranch = "main",
        push_preview = true,
    )
end
