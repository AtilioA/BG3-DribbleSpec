import json
from dribblespec_mutate import load_config, ConfigError
import pytest

def test_named_group_and_context_override(tmp_path):
    mod = tmp_path / 'mod' / 'ScriptExtender'
    mod.mkdir(parents=True)
    (mod / 'Config.json').write_text('{"ModTable":"M"}')
    path = tmp_path / 'dribblespec.config.json'
    path.write_text(json.dumps({'mod':'mod','contexts':['client','server'], 'mutation':{'ignoreCalls':['Log'], 'groups':{'one':{'files':['x.lua'],'testFilter':{'tags':['x']}}}}}))
    config = load_config(path, 'one', 'client')
    assert (config.files, config.testFilter, config.ignoreCalls, config.contexts) == (['x.lua'], {'tags':['x']}, ['Log'], ['client'])
    with pytest.raises(ConfigError):
        load_config(path, 'missing')

def test_ordinary_tests_reuses_group_and_rejects_empty_results(tmp_path, monkeypatch, capsys):
    from types import SimpleNamespace
    from dribblespec_mutate import main
    from dribblespec_mutate import tests
    mod = tmp_path / 'mod' / 'ScriptExtender'
    mod.mkdir(parents=True)
    (mod / 'Config.json').write_text('{"ModTable":"Example"}')
    path = tmp_path / 'dribblespec.config.json'
    path.write_text(json.dumps({'mod': 'mod', 'contexts': ['server', 'client'], 'mutation': {'groups': {'store': {'files': ['x.lua'], 'testFilter': {'tags': ['store']}}}}}))
    seen = []
    class Loop:
        def run(self, value): return value
    class Session:
        def eval(self, context, expr, timeout):
            seen.append((context, expr))
            return SimpleNamespace(outcome='succeeded', result='"["passed",0,0,0]"')
    class Console:
        loop = Loop()
        session = Session()
        def close(self): pass
    monkeypatch.setattr(tests, 'Console', Console)
    assert main(['tests', '--config', str(path), '--group', 'store', '--context', 'client']) == 1
    assert len(seen) == 1 and seen[0][0] == 'client'
    assert '"store"' in seen[0][1] and '"Example"' in seen[0][1]
    assert '0 tests' in capsys.readouterr().out

def test_coverage_shared_context_override_and_legacy_rejection(tmp_path):
    from dribblespec_coverage import load_config as load_coverage, ConfigError as CoverageError
    mod = tmp_path / 'mod' / 'ScriptExtender'
    mod.mkdir(parents=True)
    (mod / 'Config.json').write_text('{"ModTable":"M"}')
    path = tmp_path / 'dribblespec.config.json'
    path.write_text(json.dumps({'mod': 'mod', 'contexts': ['client', 'server'], 'exclude': ['**/Tests/**'], 'coverage': {'include': ['**/*.lua']}}))
    c = load_coverage(path, 'client')
    assert (c.contexts, c.include, c.exclude) == (['client'], ['**/*.lua'], ['**/Tests/**'])
    path.write_text(json.dumps({'mod': 'mod', 'include': ['*.lua']}))
    with pytest.raises(CoverageError):
        load_coverage(path)
