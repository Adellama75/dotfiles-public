import { expect, test } from 'claude-code/testing'

import { expand, foldText, isSessionFile, parse, parsePinCommand, ranges, resolveTargetPath, tick } from './register'

test('expand and ranges round-trip step id lists', async () => {
  expect(expand('T1-T3, T5, Q2-4')).toEqual(['T1', 'T2', 'T3', 'T5', 'Q2', 'Q3', 'Q4'])
  expect(ranges(['T5', 'T1', 'T3', 'T2', 'Q4', 'Q2', 'Q3'])).toEqual('T1-T3, T5, Q2-Q4')
})

test('parse handles headings, tasks, doing, done, sub-steps, notes, and pick mode', async () => {
  const raw = [
    'mode: pick',
    '## Setup',
    '- [x] T1 Install deps',
    '- [~] T2 you: Check config',
    '  - [ ] T3 Sub-step',
    '- plain note',
  ].join('\n')
  const items = parse(raw)
  expect(items.map(i => [i.kind, i.id, i.depth])).toEqual([
    ['head', '', 0],
    ['done', 'T1', 0],
    ['doing', 'T2', 0],
    ['todo', 'T3', 1],
    ['note', '', 0],
  ])
})

test('tick toggles open/doing/done steps by bare number or full id', async () => {
  const raw = [
    '- [ ] T1 First',
    '- [~] T2 Second',
    '- [x] T3 Third',
    '- [x] T4-T6: folded batch',
  ].join('\n')
  const r = tick(raw, ['1', 't2', 'T3', '5', '99'])
  expect(r.said).toEqual([
    'T1 done',
    'T2 done',
    'T3 reopened',
    '5: done, on a folded line',
    '99: no such step',
  ])
  expect(r.raw.split('\n').slice(0, 3)).toEqual([
    '- [x] T1 First',
    '- [x] T2 Second',
    '- [ ] T3 Third',
  ])
})

test('foldText folds done steps and their notes before Later', async () => {
  const raw = [
    '## Build',
    '- [x] T1 Done one',
    '- note under done',
    '- [~] T2 Active step',
    '- note under active',
    '## Later',
    '- [ ] T3 Someday',
  ].join('\n')
  expect(foldText(raw)).toEqual([
    '## Build',
    '- [~] T2 Active step',
    '- note under active',
    '- [x] T1 (1 done, folded to one line here; the file keeps every step)',
    '## Later',
    '- [ ] T3 Someday',
  ].join('\n'))
})

test('hide: later is ignored by parse and preserved by foldText', async () => {
  const raw = [
    'hide: later',
    '## Tomorrow',
    '- [x] T1 Done',
    '- [ ] T2 Open',
    '## Later',
    '- [ ] T3 Hidden',
  ].join('\n')
  expect(parse(raw).map(i => [i.kind, i.id])).toEqual([
    ['head', ''],
    ['done', 'T1'],
    ['todo', 'T2'],
    ['head', ''],
    ['todo', 'T3'],
  ])
  expect(foldText(raw).split('\n')[0]).toEqual('hide: later')
})

test('parsePinCommand and isSessionFile handle daily, @path, use, local, and prose', async () => {
  const home = '/home/ada'
  const cwd = '/home/ada/dev/app'
  const base = '/home/ada/.cache/todo'
  expect(parsePinCommand('daily', home, cwd)).toEqual({ action: 'pin', path: '/home/ada/dev/logs/td.md', rest: '' })
  expect(parsePinCommand('td', home, cwd)).toEqual({ action: 'pin', path: '/home/ada/dev/logs/td.md', rest: '' })
  expect(parsePinCommand('local', home, cwd)).toEqual({ action: 'unpin', rest: '' })
  expect(parsePinCommand('@TODO.md add tests', home, cwd)).toEqual({
    action: 'pin',
    path: '/home/ada/dev/app/TODO.md',
    rest: 'add tests',
  })
  expect(parsePinCommand('use ~/dev/logs/td.md', home, cwd)).toEqual({
    action: 'pin',
    path: '/home/ada/dev/logs/td.md',
    rest: '',
  })
  expect(parsePinCommand('daily standup prep', home, cwd)).toEqual(null)
  expect(isSessionFile('/home/ada/.cache/todo/abc-123.md', base)).toEqual(true)
  expect(isSessionFile('/home/ada/dev/logs/td.md', base)).toEqual(false)
  expect(resolveTargetPath('~/dev/logs/td.md', home, cwd)).toEqual('/home/ada/dev/logs/td.md')
})
