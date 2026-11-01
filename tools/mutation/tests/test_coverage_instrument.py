import pytest

from coverage_lua import lua_factory  # noqa: F401
from dribblespec_coverage.instrument import instrument, SourceError

SOURCE = """\
-- header comment
local count = 0
local Lib = {}
Lib.base = 10

local function bump(n)
    count = count + n
    return count
end

function Lib.Add(a, b)
    if a > b then
        return bump(a) + Lib.base
    elseif a < 0 then return -1
    end
    for i = 1, b do bump(i) end
    ;
    ::done::
    return count
end

Lib.Add(1, 2)
return Lib, count
"""


def run_both(lua_factory, source, chunk, calls):
    results = []
    for text in (source, chunk):
        lua = lua_factory()
        lib, count = lua.run(text)
        out = [(lib.Add(*args)) for args in calls]
        results.append((count, out, lib.base))
    return results


def test_instrumented_file_matches_original_including_top_level_and_file_locals(lua_factory):
    chunk = instrument(SOURCE.encode()).chunk
    original, probed = run_both(lua_factory, SOURCE, chunk, [(5, 1), (-1, 3), (0, 2)])
    assert probed == original


def test_line_count_is_unchanged(lua_factory):
    crlf = SOURCE.replace("\n", "\r\n")
    for text in (SOURCE, crlf):
        chunk = instrument(text.encode()).chunk
        assert chunk.count("\n") == text.count("\n")
        lua_factory().compile(chunk)


def test_each_statement_gets_one_probe_at_its_start_line():
    result = instrument(SOURCE.encode())
    assert [line for _, line in result.probes] == [2, 3, 4, 6, 7, 8, 11, 12, 13, 14, 16, 16, 19, 22, 23]
    assert [i for i, _ in result.probes] == list(range(1, 16))
    assert result.chunk.count("__C.L(") == 15


def test_probes_record_what_ran(lua_factory):
    result = instrument(SOURCE.encode())
    lua = lua_factory()
    lua.run(result.chunk)
    line_of = dict(result.probes)
    ran = {line_of[i] for i in lua.runtime.hits.keys()}
    # Lib.Add(1, 2) at load: no `a > b` branch, no early return.
    assert ran == {2, 3, 4, 6, 7, 8, 11, 12, 16, 19, 22, 23}


def test_probe_ids_start_at_first_id():
    assert instrument(b"x = 1\ny = 2\n", first_id=7).probes == [(7, 1), (8, 2)]


def test_bom_is_dropped_and_lines_kept(lua_factory):
    result = instrument(b"\xef\xbb\xbfx = 1\n")
    assert result.chunk.startswith("local __C") and result.probes == [(1, 1)]
    lua_factory().compile(result.chunk)


@pytest.mark.parametrize("source, message", [(b"x = = 1", "syntax error"), (b"\xff", "UTF-8"),
                                             (b"local __C = 1", "reserved")])
def test_bad_sources_fail_hard(source, message):
    with pytest.raises(SourceError, match=message):
        instrument(source)
