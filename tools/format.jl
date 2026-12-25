using Runic: Runic

include(joinpath(@__DIR__, "check_style.jl"))

if !(ARGS in (String[], ["--check"]))
    error("usage: format.jl [--check]")
end

root = dirname(@__DIR__)
paths = joinpath.(root, ("src", "test", "bench", "bin", "site", "tools"))
options = isempty(ARGS) ? ["--inplace"] : ["--check", "--diff"]
status = Runic.main([options..., paths...])
if status != 0
    exit(status)
end
exit(StyleCheck.main(String[]))
