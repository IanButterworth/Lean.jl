# Generate the project site: julia --project=site site/build.jl DATA OUTPUT
# DATA holds measurements/*.json, pulls.json, and arena.json; see .github/workflows/pages.yml.
using Dates: Dates, @dateformat_str
using JSON: JSON

const REPOSITORY = "https://github.com/tani/Lean.jl"
const ARENA = "https://arena.lean-lang.org"
const OWNER = "tani"
const CHECKER = "lean-jl"
const THEME = "https://cdn.jsdelivr.net/npm/bootswatch@5.3.8/dist/united/bootstrap.min.css"
const THEME_HASH = "sha384-CtE18eQN6gdhF75AwSNgRfJDqd3YmE+cpu9NqHKEhsp4Xbh8MbPboXFaGaMjs4oE"

struct Standing
    name::String
    unsound::Int
    incomplete::Int
    failed::Int
    declined::Int
    mathlib::Union{Nothing, JSON.Object{String, Any}}
end

function escape(text)
    return replace(string(text), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")
end

function fixed(value, digits)
    whole, fraction = divrem(round(Int, value * 10^digits), 10^digits)
    return digits == 0 ? string(whole) : string(whole, '.', lpad(fraction, digits, '0'))
end

function billions(count)
    return isnothing(count) ? "—" : fixed(count / 1.0e9, 1)
end

function mean(values)
    return sum(values) / length(values)
end

function commitlink(revision)
    return """<a href="$REPOSITORY/commit/$(escape(revision))"><code>$(escape(first(revision, 8)))</code></a>"""
end

function table(headings, rows)
    cells = join("<th scope=\"col\">$heading</th>" for heading in headings)
    return """
    <div class="table-responsive"><table class="table table-hover align-middle">
    <thead><tr>$cells</tr></thead>
    <tbody>
    $(join(rows, '\n'))
    </tbody></table></div>
    """
end

function card(label, value)
    return """
    <div class="col-6 col-lg-3"><div class="card h-100"><div class="card-body">
    <div class="text-body-secondary small">$label</div><div class="fs-3 fw-semibold">$value</div>
    </div></div></div>
    """
end

function section(id, title, body)
    return """<section id="$id" class="mb-5"><h2 class="mb-3">$title</h2>\n$body</section>\n"""
end

function measurementrow(m)
    cells = [escape(m.cpu), billions(m.instructions), fixed(m.wall, 1), fixed(m.cpu_time, 1)]
    push!(cells, fixed(m.peak_kib / 2^20, 2))
    return "<tr>$(join("<td>$cell</td>" for cell in cells))</tr>"
end

# The checks of the published revision, one per hosted VM.
function benchmark(measurements)
    counts = [m.instructions for m in measurements if !isnothing(m.instructions)]
    cards = card("Instructions (billions)", isempty(counts) ? "—" : billions(mean(counts)))
    cards *= card("Wall time (s)", fixed(mean([m.wall for m in measurements]), 1))
    cards *= card("CPU time (s)", fixed(mean([m.cpu_time for m in measurements]), 1))
    cards *= card("Peak RSS (GiB)", fixed(maximum(m.peak_kib for m in measurements) / 2^20, 2))
    revision, julia = first(measurements).revision, escape(first(measurements).julia)
    headings = ("CPU", "Instructions (billions)", "Wall (s)", "CPU (s)", "Peak RSS (GiB)")
    return section(
        "benchmark", "Full Mathlib check", """
        <p>Revision $(commitlink(revision)) checked the complete Lean 4.38.0-rc1 Mathlib export with $julia, using
        one thread on GitHub-hosted runners. The cards show mean counts and times and the largest peak RSS.
        Only some runners expose an instruction counter; “—” marks those without one.</p>
        <div class="row g-3 mb-4">$cards</div>
        $(table(headings, measurementrow.(measurements)))
        """,
    )
end

# Count definite verdicts that differ from the required one.
function mismatches(results, outcomes, outcome, status)
    verdicts = [r.status for r in results if outcomes[r.test] == outcome]
    return count(in(("accepted", "rejected")), verdicts) - count(==(status), verdicts)
end

function standing(name, results, outcomes)
    unsound = mismatches(results, outcomes, "reject", "rejected")
    incomplete = mismatches(results, outcomes, "accept", "accepted")
    errors = count(r -> r.status in ("error", "timeout"), results)
    declined = count(r -> r.status == "declined", results)
    accepted = [r for r in results if (r.test == "mathlib" && r.status == "accepted")]
    mathlib = isempty(accepted) ? nothing : only(accepted)
    return Standing(name, unsound, incomplete, unsound + incomplete + errors, declined, mathlib)
end

# The Arena ranks unsound verdicts, then wrong rejections, then Mathlib instructions, then missing verdicts.
function ranking(s::Standing)
    instructions = isnothing(s.mathlib) ? Inf : s.mathlib.instructions
    missing_verdicts = s.failed - s.unsound - s.incomplete + s.declined
    return (s.unsound, s.incomplete, instructions, missing_verdicts)
end

function standings(arena)
    outcomes = Dict(test.name => test.outcome for test in arena.tests)
    groups = Dict(checker.name => empty(arena.results) for checker in arena.checkers)
    for result in arena.results
        push!(groups[result.checker], result)
    end
    return sort!([standing(name, results, outcomes) for (name, results) in groups]; by = ranking)
end

function standingrow(rank, s::Standing)
    name = """<a href="$ARENA/checker/$(escape(s.name))/">$(escape(s.name))</a>"""
    if s.failed == 0 && s.declined == 0
        name *= """ <span class="badge text-bg-success">all passed</span>"""
    end
    m = s.mathlib
    cells = Any[rank, name, s.failed, s.declined]
    append!(cells, isnothing(m) ? fill("—", 3) : [billions(m.instructions), fixed(m.cpu_time, 1), gibibytes(m)])
    highlight = s.name == CHECKER ? " class=\"table-warning\"" : ""
    return "<tr$highlight>$(join("<td>$cell</td>" for cell in cells))</tr>"
end

function gibibytes(result)
    return fixed(result.max_rss / 2^30, 2)
end

function leaderboard(arena)
    ranked = standings(arena)
    revision = only(checker.rev for checker in arena.checkers if checker.name == CHECKER)
    headings = ("#", "Checker", "Failed", "Declined", "Mathlib instructions (billions)", "CPU (s)", "Peak RSS (GiB)")
    return section(
        "arena", "Lean Kernel Arena", """
        <p>Published <a href="$ARENA">Arena</a> results from $(escape(arena.meta.timestamp)), in the Arena's order:
        unsound verdicts, wrong rejections, Mathlib instructions, then missing verdicts. “Failed” counts wrong
        verdicts, errors, and timeouts. The Arena ran Lean.jl $(commitlink(revision)), which can be older than
        the revision measured above.</p>
        $(table(headings, [standingrow(rank, s) for (rank, s) in enumerate(ranked)]))
        """,
    )
end

function pulllink(pull)
    return """<li><a href="$(escape(pull.url))">#$(pull.number)</a> $(escape(pull.title))</li>"""
end

function contributorcard(login, pulls)
    profile = "https://github.com/$(escape(login))"
    role = login == OWNER ? """ <span class="badge text-bg-secondary">maintainer</span>""" : ""
    noun = length(pulls) == 1 ? "pull request" : "pull requests"
    return """
    <div class="col-md-6"><div class="card h-100"><div class="card-body">
    <div class="d-flex align-items-center mb-3">
    <img src="$profile.png?size=96" alt="" width="48" height="48" class="rounded-circle me-3">
    <div><a class="fw-semibold" href="$profile">$(escape(login))</a>$role
    <div class="text-body-secondary small">$(length(pulls)) merged $noun</div></div></div>
    <ul class="mb-0">$(join(pulllink.(pulls)))</ul>
    </div></div></div>
    """
end

function contributors(pulls)
    groups = Dict{String, typeof(pulls)}()
    for pull in pulls
        if !pull.author.is_bot
            push!(get!(() -> empty(pulls), groups, pull.author.login), pull)
        end
    end
    logins = sort!(collect(keys(groups)); by = login -> (login == OWNER, -length(groups[login]), login))
    cards = join(contributorcard(login, groups[login]) for login in logins)
    body = """<p>Thank you to everyone whose pull requests were merged.</p>\n<div class="row g-3">$cards</div>"""
    return section("contributors", "Contributors", body)
end

function navigation()
    links = ("#benchmark" => "Benchmark", "#arena" => "Arena", "#contributors" => "Contributors")
    links = (links..., REPOSITORY => "GitHub")
    items = join("""<a class="nav-link" href="$target">$label</a>""" for (target, label) in links)
    return """
    <nav class="navbar navbar-expand bg-primary mb-5" data-bs-theme="dark"><div class="container flex-wrap">
    <a class="navbar-brand" href="#">Lean.jl</a><div class="navbar-nav flex-wrap">$items</div>
    </div></nav>
    """
end

function page(body)
    generated = Dates.format(Dates.now(Dates.UTC), dateformat"yyyy-mm-dd HH:MM")
    return """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1"><title>Lean.jl</title>
    <link rel="stylesheet" href="$THEME" integrity="$THEME_HASH" crossorigin="anonymous">
    </head><body>
    $(navigation())<main class="container">
    <header class="mb-5"><h1>Lean.jl</h1><p class="lead">A Lean kernel checker written in Julia.
    It checks <code>leanexport</code> NDJSON using normalization by evaluation.</p></header>
    $body</main>
    <footer class="container text-body-secondary small pb-4">Generated $generated UTC.</footer>
    </body></html>
    """
end

function main(data, output)
    files = filter(endswith(".json"), readdir(joinpath(data, "measurements"); join = true))
    pulls = JSON.parsefile(joinpath(data, "pulls.json"))
    arena = JSON.parsefile(joinpath(data, "arena.json"))
    body = benchmark(JSON.parsefile.(files)) * leaderboard(arena) * contributors(pulls)
    mkpath(output)
    write(joinpath(output, "index.html"), page(body))
    return
end

main(ARGS...)
