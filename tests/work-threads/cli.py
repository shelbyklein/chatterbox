"""Exercise work and tell through isolated requests without sending a live handoff."""
import contextlib
import io
import runpy
import sys

front = '11111111-1111-1111-1111-111111111111'
child = '22222222-2222-2222-2222-222222222222'
calls = []


class Fixture:
    def request(self, action, body, **kwargs):
        calls.append((action, body))
        if action == 'list':
            return [{'record': {'id': front, 'title': 'Agent'}},
                    {'record': {'id': child, 'title': 'Poster work', 'archivedAt': '2026-01-01'}}]
        if action == 'work' and body['action'] == 'list':
            return [{'id': child, 'title': 'Poster work', 'place': 'Admin', 'backend': 'codex', 'state': 'working'}]
        if action == 'work' and body['action'] == 'start':
            return {'summary': {'id': child, 'title': 'Poster work'}}
        if action == 'tell':
            return 'Poster work'
        if action == 'pressure':
            return {'level': 'ok'}
        raise AssertionError(action)


def run(name, *args):
    main = runpy.run_path('bin/' + name)['main']
    main.__globals__['Service'] = Fixture
    sys.argv = [name, *args]
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        main()
    return out.getvalue()


run('work', 'start', '--chat', front, 'Poster work', '--place', 'Admin', '--brief', 'Check dimensions')
assert any(k == 'work' and b.get('place') == 'Admin' and b['chatID'] == front for k,b in calls)
assert 'Admin' in run('work', 'list', '--chat', front)
assert 'Poster work' not in run('tell', '--list', 'Poster')
assert 'archived' in run('tell', '--reopen', '--list', 'Poster')
run('tell', '--chat', front, '--reopen', 'Poster work', 'Check copy')
assert calls[-1] == ('tell', {'chatID': front, 'to': child, 'text': 'Check copy', 'reopen': True})
print('PASS work Space selection and display, archived opt-in and targeted delivery')
