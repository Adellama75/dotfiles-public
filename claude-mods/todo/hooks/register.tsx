import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

// /todo: this session's steps (or a pinned persistent list like ~/dev/logs/td.md) in a side pane.
// Default per-session path: ~/.cache/todo/<session id>.md.
// Pinned/handed-over path: ~/.cache/todo/.links/<session id> (or initial TODO_FILE env var).
// After an edit: bump the version in plugin.json and run `claude plugin update todo@ada-mods`.

const PANE = 'todo'
// 46 columns asked for beside the chat; a width dragged to wins.
const OPEN = { id: PANE, title: 'TODO', columns: 46 }
const text = atom({ plugin: 'todo', key: 'text' } as const, '', { shape: 'text-1' })
const label = atom({ plugin: 'todo', key: 'label' } as const, '', { shape: 'text-1' })

// Palette matching kitty's Catppuccin Mocha theme (#151520 background).
const BG = '#151520'
const DIM = '#585B70'
const ID = '#8F95AA'
const ACCENT = '#F0A04B'
const DONE = '#98F390'
// Claude's own steps, orange.
const CLAUDE = '#F0A04B'
// User steps ("you:"), pink.
const HERS = '#FFB8EB'
// Peer / partner model steps ("neon:", "gemini:", "agy:", "codex:", "sol:", "partner:"), blue.
const PEER = '#83B2FF'

// Instructions given to Claude about the file, on /todo and via prompt context.
const FORMAT =
  'Format: one step per line, `- [ ] T1 text` (`- [~] T1 text` while it is being done, `- [x] T1 text` once done), ' +
  'ids T1, T2, ... never reused ' +
  '(a problem sheet keeps its own question numbers: Q3); `## Heading` lines group steps; two spaces of indent ' +
  'make a sub-step; a plain `- text` line is a note. ' +
  'A step is one short plain sentence she can read cold; details go on a note line under it. ' +
  "Only this session's job goes on the list: nothing pulled in from other task lists (e.g. td.md), and things for another time go under " +
  '`## Later`, which the pane leaves out of the count. Build it from any plan that already exists in this session ' +
  "and keep that plan's ids. " +
  'Two kinds of list. Stepped work (a deploy, a build): steps in order, hers starting with "you:"; in a paired or delegated job ' +
  'the steps a partner model (Neon/agy/Codex/Sol) does start with "neon:" (or "partner:"/"codex:"), a step both sides do goes on twice, once each. ' +
  'Study, or anything she picks from: the first line is `mode: pick`, about five items, each one question or one ' +
  'part and never a whole sheet, one of them small enough to start cold, in no order. ' +
  'Never a time, a duration, an estimate or a pace on any list. ' +
  'Keep it current without being asked: mark a step doing (`[~]`) when its work starts, several at once when they ' +
  'run together (a running agent or job counts; a `you:` step is doing when it is her turn), tick it the moment it ' +
  'is done (also when she says "T3 done"), and never leave a step doing once its work stopped: a step that waits ' +
  'goes back to `[ ]`. ' +
  'Add steps that come up, never delete a done one. ' +
  'When the done steps would make her scroll, the pane folds them (and the notes under them) to one line by itself: ' +
  "keep every step on its own line in the file, never fold them by hand, and put a done step's note she still " +
  'needs (a final pick, a link) under an open step. ' +
  'When she scraps a step, remove it and check in the same turn ' +
  'whether any source note or plan needs the same change. ' +
  'She sees the file in a side pane within a second and can tick a step herself with /todo 3: do not repeat the ' +
  'list or routine ticks in a reply, and name a step by its words, not only its id.'

const PERSISTENT_FORMAT = FORMAT.replace(
  "Only this session's job goes on the list: nothing pulled in from other task lists (e.g. td.md), and things for another time go under " +
    '`## Later`, which the pane leaves out of the count. Build it from any plan that already exists in this session ' +
    "and keep that plan's ids. ",
  'This is a persistent todo list shared across sessions — keep existing items, sections, and ids ' +
    '(never wipe unrelated tasks), and put things for another time under `## Later`, which the pane leaves out of the count. ',
)

// [ ] open, [~] being done now, [x] done
const TASK = /^([ \t]*)- \[([ xX~])\]\s*([A-Za-z]{1,2}\d+)?\s*(.*?)\r?$/
const IDS = /^[a-z]{0,2}\d+$/i
// A line folded by hand: "- [x] T1-T3, T5, T8-T31: the roadmap" stands for every id in it.
const IDLIST = /^- \[[ xX~]\]\s*([A-Za-z]{1,2}\d+(?:-(?:[A-Za-z]{1,2})?\d+)?(?:\s*,\s*[A-Za-z]{1,2}\d+(?:-(?:[A-Za-z]{1,2})?\d+)?)*)(?=[\s:]|$):?\s*(.*?)\r?$/

// Whose step it is: "you:" hers, "neon:"/"gemini:"/"agy:"/"codex:"/"sol:"/"partner:" a peer's, anything else Claude's.
const YOU = /^you:\s*/i
const PEERS = /^(?:neon|gemini|agy|codex|sol|partner):\s*/i
const STRIP_PEER = /^(?:neon|gemini|agy|partner):\s*/i

// A first line "mode: pick" makes it a list to pick from (study): no bar, and only [~] items get the dot.
const PICK = /^mode:\s*pick\s*$/i
// A line "hide: later" hides the "## Later" section in the pane while keeping it in the file.
const HIDE_LATER = /^hide:\s*later\s*$/i
// Steps under "## Later" are not this session's job: shown, not counted.
const LATER = /^later\b/i

// ids: the step ids a line stands for, more than one on a line folded by hand; fold is the pane's own done line.
type Item = { kind: 'head' | 'todo' | 'doing' | 'done' | 'note' | 'fold'; id: string; body: string; depth: number; ids: string[] }
type Section = { head: string; items: Item[] }

// "T1-T3, T5" -> T1 T2 T3 T5
export function expand(list: string) {
  const out: string[] = []
  for (const part of list.split(/\s*,\s*/)) {
    const m = part.match(/^([A-Za-z]{1,2})(\d+)(?:-(?:[A-Za-z]{1,2})?(\d+))?$/)
    if (!m) continue
    const a = Number(m[2])
    const b = Math.min(Math.max(a, Number(m[3] ?? a)), a + 999)
    for (let k = a; k <= b; k++) out.push(`${m[1]}${k}`)
  }
  return out
}

// T1 T2 T3 T5 -> "T1-T3, T5": each letter in the order it first comes, numbers sorted
export function ranges(ids: string[]) {
  const by = new Map<string, { at: string; ns: number[] }>()
  for (const id of ids) {
    const m = id.match(/^([A-Za-z]{1,2})(\d+)$/)
    if (!m) continue
    const k = m[1]!.toLowerCase()
    if (!by.has(k)) by.set(k, { at: m[1]!, ns: [] })
    by.get(k)!.ns.push(Number(m[2]))
  }
  const out: string[] = []
  for (const { at, ns } of by.values()) {
    const s = [...new Set(ns)].sort((a, b) => a - b)
    for (let i = 0; i < s.length; ) {
      let j = i
      while (j + 1 < s.length && s[j + 1] === s[j]! + 1) j++
      out.push(j > i ? `${at}${s[i]}-${at}${s[j]}` : `${at}${s[i]}`)
      i = j + 1
    }
  }
  return out.join(', ')
}

export function parse(raw: string): Item[] {
  return raw.split(/\r?\n/).filter(l => l.trim() !== '' && !PICK.test(l.trim()) && !HIDE_LATER.test(l.trim())).map(l => {
    if (l.startsWith('#')) return { kind: 'head', id: '', body: l.replace(/^#+\s*/, ''), depth: 0, ids: [] }
    const m = l.match(TASK)
    if (!m) return { kind: 'note', id: '', body: l.trim().replace(/^-\s*/, ''), depth: 0, ids: [] }
    const indent = (m[1] ?? '').replace(/\t/g, '  ').length
    const kind = m[2] === ' ' ? 'todo' : m[2] === '~' ? 'doing' : 'done'
    // A folded line counts as every step in it.
    const f = l.trimStart().match(IDLIST)
    if (f && /[-,]/.test(f[1]!)) return { kind, id: f[1]!, body: f[2] ?? '', depth: Math.floor(indent / 2), ids: expand(f[1]!) }
    return { kind, id: m[3] ?? '', body: m[4] ?? '', depth: Math.floor(indent / 2), ids: m[3] ? [m[3]] : [] }
  })
}

// How many steps a line counts as: one, or every id on a folded line.
const weight = (i: Item) => Math.max(1, i.ids.length)

function sections(items: Item[]): Section[] {
  const out: Section[] = [{ head: '', items: [] }]
  for (const i of items) {
    if (i.kind === 'head') out.push({ head: i.body, items: [] })
    else out[out.length - 1]!.items.push(i)
  }
  return out.filter(s => s.head !== '' || s.items.length > 0)
}

// The job's done steps leave their sections for one line, put before Later; the notes under them go too.
// A section with nothing left drops out, its heading with it.
export function fold(secs: Section[]): Section[] {
  const done: Item[] = []
  const kept: Section[] = []
  for (const s of secs) {
    if (LATER.test(s.head)) {
      kept.push(s)
      continue
    }
    const items: Item[] = []
    let under = false
    for (const i of s.items) {
      if (i.kind === 'note') {
        if (!under) items.push(i)
        continue
      }
      under = i.kind === 'done'
      if (under) done.push(i)
      else items.push(i)
    }
    const hadSteps = s.items.some(i => i.kind !== 'note')
    const hasSteps = items.some(i => i.kind !== 'note')
    if (hasSteps || !hadSteps || (s.head === '' && items.length > 0)) kept.push({ head: s.head, items })
  }
  if (done.length === 0) return secs
  const n = done.reduce((a, i) => a + weight(i), 0)
  const line: Section = { head: '', items: [{ kind: 'fold', id: ranges(done.flatMap(i => i.ids)), body: `${n} done`, depth: 0, ids: [] }] }
  const at = kept.findIndex(s => LATER.test(s.head))
  return at === -1 ? [...kept, line] : [...kept.slice(0, at), line, ...kept.slice(at)]
}

// Rows a text takes word-wrapped at w columns, as the pane lays it out.
function wrapped(t: string, w: number) {
  if (w < 1) return 1
  let rows = 1
  let at = 0
  for (const word of t.split(/\s+/).filter(Boolean)) {
    if (at > 0 && at + 1 + word.length <= w) {
      at += 1 + word.length
      continue
    }
    if (at > 0) rows++
    rows += Math.floor((word.length - 1) / w)
    at = ((word.length - 1) % w) + 1
  }
  return rows
}

// Rows the sections take drawn whole in a pane cols wide: headings with their gap, steps after mark and id, notes.
function height(secs: Section[], cols: number) {
  let n = 0
  for (const s of secs) {
    if (s.head !== '') n += 2
    for (const i of s.items) {
      if (i.kind === 'note') n += wrapped(i.body, cols - 2)
      else if (i.ids.length > 1) n += wrapped(`${i.id} ${i.body}`, cols - 2 - i.depth * 2 - 6)
      else n += wrapped(i.body, cols - 2 - i.depth * 2 - 3 - Math.max(3, i.id.length))
    }
  }
  return n
}

// The list as text for Claude, its done steps folded as the pane folds them.
export function foldText(raw: string) {
  const lines = raw.split(/\r?\n/)
  const isPick = lines.some(l => PICK.test(l.trim()))
  const hideLater = lines.some(l => HIDE_LATER.test(l.trim()))
  const out: string[] = []
  if (isPick) out.push('mode: pick')
  if (hideLater) out.push('hide: later')
  for (const s of fold(sections(parse(raw)))) {
    if (s.head !== '') out.push(`## ${s.head}`)
    for (const i of s.items) {
      if (i.kind === 'note') out.push(`- ${i.body}`)
      else if (i.kind === 'fold') out.push(`- [x] ${i.id} (${i.body}, folded to one line here; the file keeps every step)`)
      else out.push(`${'  '.repeat(i.depth)}- [${i.kind === 'todo' ? ' ' : i.kind === 'doing' ? '~' : 'x'}] ${i.id ? `${i.id} ` : ''}${i.body}`)
    }
  }
  return out.join('\n')
}

// "3" or "t3" or "T3 T5": flips those steps, says what it did.
export function tick(raw: string, words: string[]) {
  const lines = raw.split('\n')
  const all = lines.map((l, i) => ({ i, m: l.match(TASK), f: parse(l)[0] })).filter(t => t.m && !lines[t.i]!.startsWith('#'))
  // A line folded by hand is a run of done steps, never ticked as one.
  const tasks = all.filter(t => (t.f?.ids.length ?? 0) <= 1)
  const said: string[] = []
  for (const w of words) {
    const t =
      tasks.find(t => (t.m![3] ?? '').toLowerCase() === w.toLowerCase()) ??
      tasks.find(t => (t.m![3] ?? '').replace(/^\D+/, '') === w)
    if (!t) {
      const inFold = all.some(t => t.f!.ids.some(id => id.toLowerCase() === w.toLowerCase() || id.replace(/^\D+/, '') === w))
      said.push(inFold ? `${w}: done, on a folded line` : `${w}: no such step`)
      continue
    }
    // A doing step ticks like an open one.
    const wasDone = /[xX]/.test(t.m![2]!)
    lines[t.i] = lines[t.i]!.replace(/\[[ xX~]\]/, wasDone ? '[ ]' : '[x]')
    said.push(`${t.m![3] || w} ${wasDone ? 'reopened' : 'done'}`)
  }
  return { raw: lines.join('\n'), said }
}

function bar(done: number, total: number) {
  const n = 12
  const full = total === 0 ? 0 : Math.round((done / total) * n)
  return '▰'.repeat(full) + '▱'.repeat(n - full)
}

function normPath(p: string) {
  const parts = p.replace(/\\/g, '/').split('/')
  const abs = p.startsWith('/')
  const out: string[] = []
  for (const part of parts) {
    if (!part || part === '.') continue
    if (part === '..') {
      if (out.length > 0 && out[out.length - 1] !== '..') out.pop()
      else if (!abs) out.push('..')
    } else {
      out.push(part)
    }
  }
  return (abs ? '/' : '') + out.join('/')
}

function basename(p: string) {
  const n = normPath(p)
  const i = n.lastIndexOf('/')
  return i === -1 ? n : n.slice(i + 1)
}

export function isSessionFile(p: string, base: string) {
  const n = normPath(p)
  const b = normPath(base)
  return n.startsWith(`${b}/`) && !n.slice(b.length + 1).includes('/') && n.endsWith('.md')
}

export function resolveTargetPath(raw: string, home: string | undefined, cwd: string) {
  let p = raw.trim()
  if (p === '~' && home) p = home
  else if (p.startsWith('~/') && home) p = `${home}/${p.slice(2)}`
  else if (!p.startsWith('/')) p = `${cwd}/${p}`
  return normPath(p)
}

export function parsePinCommand(
  arg: string,
  home: string | undefined,
  cwd: string,
): { action: 'pin'; path: string; rest: string } | { action: 'unpin'; rest: string } | null {
  const s = arg.trim()
  if (!s) return null
  const low = s.toLowerCase()
  const daily = home ? `${home}/dev/logs/td.md` : 'dev/logs/td.md'
  if (low === 'daily' || low === 'td') return { action: 'pin', path: daily, rest: '' }
  if (low === 'local' || low === 'unpin') return { action: 'unpin', rest: '' }
  if (s.startsWith('@') && s.length > 1) {
    const m = s.slice(1).match(/^(\S+)(?:\s+([\s\S]*))?$/)
    if (!m) return null
    const rawP = m[1]!
    const rest = (m[2] ?? '').trim()
    if (rawP.toLowerCase() === 'daily' || rawP.toLowerCase() === 'td') return { action: 'pin', path: daily, rest }
    return { action: 'pin', path: resolveTargetPath(rawP, home, cwd), rest }
  }
  const mUse = s.match(/^use\s+(\S+)(?:\s+([\s\S]*))?$/i)
  if (mUse) {
    const rawP = mUse[1]!
    const rest = (mUse[2] ?? '').trim()
    if (rawP.toLowerCase() === 'daily' || rawP.toLowerCase() === 'td') return { action: 'pin', path: daily, rest }
    if (rawP.toLowerCase() === 'local' || rawP.toLowerCase() === 'session') return { action: 'unpin', rest }
    return { action: 'pin', path: resolveTargetPath(rawP, home, cwd), rest }
  }
  return null
}

async function pathsOf($: EngineInterface) {
  const home = await $.env.get('HOME').catch(() => undefined)
  const base = home ? `${home}/.cache/todo` : '.cache/todo'
  return { home, base }
}

async function linkPath($: EngineInterface, sid?: string) {
  const { base } = await pathsOf($)
  return `${base}/.links/${sid ?? (await $.session.id())}`
}

async function readLink($: EngineInterface, sid?: string): Promise<{ exists: boolean; target?: string }> {
  const lp = await linkPath($, sid)
  if (!(await $.fs.exists(lp))) return { exists: false }
  const raw = await $.fs.read(lp).catch(() => '')
  const first = raw.split(/\r?\n/).map(l => l.trim()).find(Boolean)
  return { exists: true, target: first || undefined }
}

async function writeLink($: EngineInterface, target: string | null, sid?: string) {
  const lp = await linkPath($, sid)
  await $.fs.write(lp, target ? `${target}\n` : '')
}

// Track whether a non-persistent handed-over TODO_FILE has already been bound in this process.
let handoffConsumedBy = ''

async function ensureEnvLink($: EngineInterface, sid: string) {
  const cur = await readLink($, sid)
  if (cur.exists) return
  const envTodo = (await $.env.get('TODO_FILE').catch(() => undefined))?.trim()
  if (!envTodo) return
  const { home, base } = await pathsOf($)
  const cwd = await $.session.cwd().catch(() => home ?? '.')
  const resolved = resolveTargetPath(envTodo, home, cwd)
  if (!isSessionFile(resolved, base)) {
    await writeLink($, resolved, sid)
    return
  }
  if (!handoffConsumedBy || handoffConsumedBy === sid) {
    handoffConsumedBy = sid
    await writeLink($, resolved, sid)
  }
}

async function resolveFile($: EngineInterface) {
  const sid = await $.session.id()
  const { base } = await pathsOf($)
  await ensureEnvLink($, sid)
  const { target } = await readLink($, sid)
  const path = target ?? `${base}/${sid}.md`
  const pinned = !isSessionFile(path, base)
  return { path, pinned, name: basename(path) }
}

const quiet = (t: string, context?: string[]) => ({ text: t, isTextDisplayOnly: true as const, ...(context ? { context } : {}) })

// False in a session where another mod already holds /todo.
let mine = true
// A prompt for Claude that could not be sent from inside the command.
let pending = ''
// What Claude was last told with one of her prompts: the list's mtime, and which session has had the rules.
let told = -1
let toldPath = ''
let rulesFor = ''

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    try {
      await $.command.register({
        name: 'todo',
        description: "This session's steps (or a pinned persistent file like td.md) in a side pane",
        argumentHint: '[daily|td|@path|local|later|what for|ids to tick|off]',
        immediate: true,
      })
    } catch {
      mine = false
      return next(e)
    }

    let seen = -1
    let seenPath = ''
    let shown = false
    $.clock.every(1000, async () => {
      if (pending) {
        const ask = pending
        pending = ''
        void $.prompt.submit({ text: ask }).catch(() => {})
      }
      try {
        const { path: f, pinned, name } = await resolveFile($)
        const { mtimeMs } = await $.fs.stat(f)
        if (mtimeMs === seen && f === seenPath) return
        seen = mtimeMs
        seenPath = f
        const body = await $.fs.read(f)
        await update($, text, () => body)
        await update($, label, () => (pinned ? name : ''))
        // A list from before a restart, a handover, or the first one Claude wrote: show it once.
        if (!shown) {
          shown = true
          void $.ui.open({ ...OPEN, title: pinned ? `TODO · ${name}` : 'TODO' }).catch(() => {})
        }
      } catch {
        // No list (yet, or a /clear started a new session): empty pane.
        if (seen === -1 && seenPath === '') return
        seen = -1
        seenPath = ''
        shown = false
        await update($, text, () => '')
        await update($, label, () => '')
      }
    })

    return next(e)
  })

  on('command.run', { command: 'todo' }, async ($, e, next) => {
    if (!mine) return next(e)
    let arg = e.args.trim()
    if (arg === 'off' || arg === 'close') {
      await $.ui.close({ id: PANE })
      return quiet('todo pane closed')
    }

    const sid = await $.session.id()
    const { home } = await pathsOf($)
    const cwd = await $.session.cwd().catch(() => home ?? '.')

    if (arg.toLowerCase() === 'later') {
      const { path: f } = await resolveFile($)
      if (!(await $.fs.exists(f))) return quiet('todo: no list yet')
      const before = await $.fs.read(f)
      const lines = before.split(/\r?\n/)
      const hasHide = lines.some(l => HIDE_LATER.test(l.trim()))
      if (hasHide) {
        const kept = lines.filter(l => !HIDE_LATER.test(l.trim()))
        while (kept.length > 0 && kept[0]!.trim() === '') kept.shift()
        await $.fs.write(f, kept.length > 0 ? `${kept.join('\n')}\n` : '')
        return quiet('todo: showing Later')
      }
      await $.fs.write(f, `hide: later\n\n${before.replace(/^\n+/, '')}`)
      return quiet('todo: hiding Later')
    }

    const pinCmd = parsePinCommand(arg, home, cwd)
    if (pinCmd) {
      if (pinCmd.action === 'unpin') {
        await writeLink($, null, sid)
        told = -1
        toldPath = ''
        rulesFor = ''
        await update($, label, () => '')
        if (!pinCmd.rest) return quiet('todo: switched to session list')
        arg = pinCmd.rest
      } else {
        await writeLink($, pinCmd.path, sid)
        told = -1
        toldPath = ''
        rulesFor = ''
        const name = basename(pinCmd.path)
        await update($, label, () => name)
        await $.ui.open({ ...OPEN, title: `TODO · ${name}` })
        const hasPinned = (await $.fs.exists(pinCmd.path)) && (await $.fs.read(pinCmd.path)).trim() !== ''
        if (hasPinned && !pinCmd.rest) return quiet(`todo: pinned to ${name}`)
        arg = pinCmd.rest
      }
    }

    const { path: f, pinned, name } = await resolveFile($)
    const fmt = pinned ? PERSISTENT_FORMAT : FORMAT

    // An empty file is no list.
    const has = (await $.fs.exists(f)) && (await $.fs.read(f)).trim() !== ''
    // "/todo t3 done" is a tick too.
    const words = arg.split(/[\s,]+/).filter(w => w && !/^(done|undo|tick|untick|x)$/i.test(w))
    if (words.length > 0 && words.every(w => IDS.test(w))) {
      if (!has) return quiet('todo: no list in this session yet')
      const { version } = await $.fs.stat(f)
      const before = await $.fs.read(f)
      const { raw, said } = tick(before, words)
      if (raw === before) return quiet(said.join(', '))
      // Only if the file is still the one just read: Claude may be editing it in the same second.
      if (version === undefined) await $.fs.write(f, raw)
      else if (!(await $.fs.write(f, raw, { ifVersion: version })).isSet) return quiet('todo: the list changed just then, try again')
      return quiet(said.join(', '), [`She changed the todo list herself with /todo ${arg}: ${said.join(', ')}.`])
    }

    await $.ui.open({ ...OPEN, title: pinned ? `TODO · ${name}` : 'TODO' })
    if (has && !arg) return quiet(pinned ? `todo pane open (${name})` : 'todo pane open')

    const listDesc = pinned ? `the persistent todo list in ${f}` : `this session's todo list in ${f}`
    const ask =
      `She typed /todo${arg ? ` ${arg}` : ''}: ${has && pinned ? 'update' : has ? 'rewrite' : 'write'} ${listDesc}` +
      (arg ? `, for: ${arg}. ` : ', from what this session is for and what is left of it. ') +
      (has ? 'Keep existing steps, done steps, and their ids. ' : '') +
      fmt +
      ' Then say in one line that it is up; do not repeat the list in the reply.'
    // As her own /todo when the engine takes it from here; if it refuses, the timer sends it once this hook is done.
    $.prompt.submit({ text: ask, consent: 'Typed /todo' }).catch(() => {
      pending = ask
    })
    return quiet(has ? 'todo: updating the list' : 'todo: writing the list')
  })

  // The list as it stands rides along with her prompt whenever it changed since Claude was last told, so Claude
  // is in step in every session (the system prompt section only reaches a session that started with a list).
  // The rules go with it once per session, and again after the mod reloads.
  on('prompt.submit', async ($, e, next) => {
    if (!mine || e.command || e.isMeta) return next(e)
    const { path: f, pinned } = await resolveFile($)
    const st = await $.fs.stat(f).catch(() => undefined)
    if (!st || (st.mtimeMs === told && f === toldPath)) return next(e)
    const raw = await $.fs.read(f).catch(() => '')
    if (raw.trim() === '') return next(e)
    told = st.mtimeMs
    toldPath = f
    const id = await $.session.id()
    const key = `${id}:${f}`
    const rules = rulesFor === key ? 'Keep it current.' : pinned ? PERSISTENT_FORMAT : FORMAT
    rulesFor = key
    // A longer list goes with its done steps folded to one line, a very long one as its open steps only.
    const open = parse(raw).filter(i => i.kind === 'todo' || i.kind === 'doing').map(i => `${i.id} ${i.kind === 'doing' ? '(doing) ' : ''}${i.body}`.trim())
    const folded = raw.length <= 1500 ? raw.trimEnd() : foldText(raw)
    const body = folded.length <= 2500 ? folded : `open steps: ${open.slice(0, 15).join('; ')}${open.length > 15 ? `; and ${open.length - 15} more` : ''}`
    const header = pinned
      ? `This session is pinned to persistent todo list (${f}), the one she sees in the side pane:`
      : `This session's todo list as it stands now (${f}), the one she sees in the side pane:`
    const block = `${header}\n${body}\n${rules}`
    return next({ ...e, context: [...(e.context ?? []), block] })
  }).catch(($, e, next) => next(e))

  // While the session has a list, Claude knows where it is and that keeping it current is its job.
  on('prompt.compose', async ($, e, next) => {
    const r = await next(e)
    if (!mine) return r
    const { path: f, pinned } = await resolveFile($)
    if (!(await $.fs.exists(f))) return r
    const fmt = pinned ? PERSISTENT_FORMAT : FORMAT
    const desc = pinned
      ? `This session is pinned to a persistent todo list she watches in a side pane: ${f}.`
      : `This session has a todo list she watches in a side pane: ${f}.`
    return {
      sections: [
        ...r.sections,
        { id: 'todo:list', text: `${desc} ${fmt}`, scope: 'session' as const },
      ],
    }
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text } = $.ui.resolve(e)
    const raw = await read($, text)
    const lbl = await read($, label)
    const rawLines = raw.split(/\r?\n/)
    const isPick = rawLines.some(l => PICK.test(l.trim()))
    const hideLater = rawLines.some(l => HIDE_LATER.test(l.trim()))
    const items = parse(raw)
    const allSecs = sections(items)
    const secs = hideLater ? allSecs.filter(s => !LATER.test(s.head)) : allSecs
    const isTask = (i: Item) => i.kind !== 'head' && i.kind !== 'note'
    // The count and the next mark leave the Later section out.
    const tasks = secs.filter(s => !LATER.test(s.head)).flatMap(s => s.items.filter(isTask))
    const total = tasks.reduce((a, i) => a + weight(i), 0)
    const done = tasks.filter(i => i.kind === 'done').reduce((a, i) => a + weight(i), 0)
    const allDone = tasks.length > 0 && done === total
    // Every doing step gets the dot; a list with none marks its first open step.
    const doing = tasks.filter(i => i.kind === 'doing')
    const first = isPick ? undefined : tasks.find(i => i.kind === 'todo')
    const now = doing.length > 0 ? doing : first ? [first] : []
    const isHers = (i: Item) => YOU.test(i.body)
    // A pick list is all hers, so no needs-you line there.
    const hersNow = isPick ? [] : now.filter(isHers)
    // A finished section draws as one line (below), so it counts as one here too.
    const finished = (s: Section) => s.head !== '' && !LATER.test(s.head) && secs.length > 1 && s.items.some(isTask) && s.items.filter(isTask).every(i => i.kind === 'done')
    // What is drawn above the list: padding, optional filename label, the bar and its gap, the all-done line, the needs-you lines.
    const top = 4 + (lbl !== '' ? 2 : 0) + (allDone ? 2 : 0) + (hersNow.length > 0 ? hersNow.length + 1 : !isPick && now.length > 0 ? 2 : 0)
    const whole = secs.reduce((a, s) => a + (finished(s) ? 2 : height([s], e.props.bodyColumns)), 0)
    // Done steps that would make her scroll fold to one line, the open ones on top.
    const shown = done > 0 && top + whole > e.props.scroll.bodyRows ? fold(secs) : secs

    return (
      <Box flexDirection="column" backgroundColor={BG} width={e.props.bodyColumns} minHeight={e.props.scroll.bodyRows} paddingX={1} paddingY={1}>
        {lbl !== '' && (
          <Box marginBottom={1}><Text color={DIM} backgroundColor={BG}>{lbl}</Text></Box>
        )}
        {isPick ? (
          <Box marginBottom={1}>
            <Text color={done > 0 ? DONE : ID} backgroundColor={BG}>{done > 0 ? `${done} done` : 'pick any'}</Text>
          </Box>
        ) : (
          <Box flexDirection="row" marginBottom={1}>
            <Text color={DONE} backgroundColor={BG}>{bar(done, total)}</Text>
            <Text color={ID} backgroundColor={BG}> {done}/{total} done</Text>
          </Box>
        )}
        {allDone && (
          <Box marginBottom={1}><Text color={DONE} bold backgroundColor={BG}>all done, this session can close</Text></Box>
        )}
        {hersNow.length > 0 && (
          <Box flexDirection="column" marginBottom={1}>
            {hersNow.map(i => <Text color={HERS} bold backgroundColor={BG}>needs you: {i.id} {i.body.replace(YOU, '')}</Text>)}
          </Box>
        )}
        {!isPick && now.length > 0 && hersNow.length === 0 && (
          <Box marginBottom={1}><Text color={DIM} backgroundColor={BG}>nothing needs you now</Text></Box>
        )}
        {items.length === 0 && <Text color={DIM} backgroundColor={BG}>no list yet: /todo writes one</Text>}
        {shown.map(s => {
          const st = s.items.filter(isTask)
          const isLater = LATER.test(s.head)
          // The folded done steps: their count and ids.
          const f = s.items.find(i => i.kind === 'fold')
          if (f) return (
            <Box marginTop={1}><Text color={DIM} backgroundColor={BG}>✓ {f.body}{f.id ? ` · ${f.id}` : ''}</Text></Box>
          )
          // A finished section folds to one line, so what is left stays in view.
          if (finished(s)) return (
            <Box marginTop={1}><Text color={DIM} backgroundColor={BG}>✓ {s.head} · {st.reduce((a, i) => a + weight(i), 0)} done</Text></Box>
          )
          return (
            <Box flexDirection="column">
              {s.head !== '' && <Box marginTop={1}><Text color={isLater ? ID : ACCENT} bold={!isLater} backgroundColor={BG}>{s.head}</Text></Box>}
              {s.items.map(i => {
                if (i.kind === 'note') return <Text color={ID} italic backgroundColor={BG}>{i.body}</Text>
                const isDone = i.kind === 'done'
                // A doing step under Later still shows it is being done.
                const isNext = i.kind === 'doing' || (i === first && doing.length === 0)
                // On a step list a step is hers when it starts "you:", a peer's when it starts "neon:"/etc.; a pick list is all hers.
                const isPeer = !isPick && PEERS.test(i.body)
                const isClaudes = !isPick && !isPeer && !YOU.test(i.body)
                const who = isPeer ? PEER : isClaudes ? CLAUDE : HERS
                const mark = isDone ? '✓' : isNext ? '●' : '○'
                const markColor = isDone ? DONE : isNext ? who : ID
                // A line folded by hand keeps its ids in the text, so they wrap with it.
                const many = i.ids.length > 1
                const body = i.body.replace(YOU, '').replace(STRIP_PEER, '')
                return (
                  <Box flexDirection="row" paddingLeft={i.depth * 2}>
                    <Box flexShrink={0}>
                      <Text color={markColor} backgroundColor={BG}>{mark} </Text>
                      <Text color={isDone ? DIM : ID} backgroundColor={BG}>{(many ? '' : i.id).padEnd(3)} </Text>
                    </Box>
                    <Box flexShrink={1}>
                      <Text color={isDone ? DIM : isLater ? ID : who} bold={isNext} strikethrough={isDone} backgroundColor={BG}>{many ? `${i.id} ${body}` : body}</Text>
                    </Box>
                  </Box>
                )
              })}
            </Box>
          )
        })}
      </Box>
    )
  })
}
