import type { ActivityEntry, TimeLimit } from './types.ts'

const HOUR_MS = 3_600_000
const MIN_MS = 60_000

export interface Range {
  start: Date
  end: Date
}

interface Timed {
  started_at: string
  ended_at: string
}

// The home's time zone decides days and clock times (set from the home on sign-in; the server uses the same zone).
let fmt: Intl.DateTimeFormat
let timeFmt: Intl.DateTimeFormat
let dateFmt: Intl.DateTimeFormat
let todayFmt: Intl.DateTimeFormat

export function setHomeTimeZone(tz: string): void {
  fmt = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', second: 'numeric',
  })
  timeFmt = new Intl.DateTimeFormat('en-GB', { timeZone: tz, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
  dateFmt = new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit' })
  todayFmt = new Intl.DateTimeFormat('en-GB', { timeZone: tz, weekday: 'long', day: 'numeric', month: 'long' })
}
setHomeTimeZone('Asia/Jerusalem')

/** "Thursday 11 December" in the home's time zone. */
export const fmtLongDay = (t: Date): string => todayFmt.format(t)

/** Home time zone UTC offset (ms) at the given instant. */
function offsetMs(t: number): number {
  const p: Record<string, number> = {}
  for (const part of fmt.formatToParts(new Date(t))) {
    if (part.type !== 'literal') p[part.type] = Number(part.value)
  }
  const asUtc = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second)
  return asUtc - Math.floor(t / 1000) * 1000
}

/** UTC instant of local midnight (home time zone) for a Y-M-D. */
function localMidnight(y: number, m: number, d: number): number {
  const wall = Date.UTC(y, m - 1, d)
  let t = wall - offsetMs(wall)
  t = wall - offsetMs(t)
  return t
}

export function dayRange(date: string): Range {
  const [y, m, d] = date.split('-').map(Number)
  const next = new Date(Date.UTC(y, m - 1, d + 1))
  const start = localMidnight(y, m, d)
  const end = localMidnight(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate())
  return { start: new Date(start), end: new Date(end) }
}

function clipInterval(r: Timed, range: Range): [number, number] | null {
  const s = Math.max(Date.parse(r.started_at), range.start.getTime())
  const e = Math.min(Date.parse(r.ended_at), range.end.getTime())
  return e > s ? [s, e] : null
}

export function clip<T extends Timed>(rows: T[], range: Range): Array<T & { ms: number }> {
  const out: Array<T & { ms: number }> = []
  for (const r of rows) {
    const iv = clipInterval(r, range)
    if (iv) out.push({ ...r, ms: iv[1] - iv[0] })
  }
  return out
}

function mergedIntervals(rows: Timed[], range: Range): Array<[number, number]> {
  const ivs = rows
    .map((r) => clipInterval(r, range))
    .filter((iv): iv is [number, number] => iv !== null)
    .sort((a, b) => a[0] - b[0])
  const merged: Array<[number, number]> = []
  for (const [s, e] of ivs) {
    const last = merged[merged.length - 1]
    if (last && s <= last[1]) last[1] = Math.max(last[1], e)
    else merged.push([s, e])
  }
  return merged
}

export function screenTimeMs(rows: Timed[], range: Range): number {
  return mergedIntervals(rows, range).reduce((sum, [s, e]) => sum + (e - s), 0)
}

/** Minutes of (union) activity per hour bucket of the day. */
export function byHour(rows: Timed[], range: Range): number[] {
  const startMs = range.start.getTime()
  const count = Math.round((range.end.getTime() - startMs) / HOUR_MS)
  const bars = new Array<number>(count).fill(0)
  for (const [s, e] of mergedIntervals(rows, range)) {
    for (let h = Math.floor((s - startMs) / HOUR_MS); h < count; h++) {
      const hs = startMs + h * HOUR_MS
      if (hs >= e) break
      bars[h] += (Math.min(e, hs + HOUR_MS) - Math.max(s, hs)) / MIN_MS
    }
  }
  return bars
}

export function topBy<T>(
  rows: Array<T & { ms: number }>,
  key: (r: T) => string,
): Array<{ key: string; ms: number }> {
  const totals = new Map<string, number>()
  for (const r of rows) totals.set(key(r), (totals.get(key(r)) ?? 0) + r.ms)
  return [...totals.entries()].map(([k, ms]) => ({ key: k, ms })).sort((a, b) => b.ms - a.ms)
}

/** HH:MM in the home's time zone. */
export function fmtTime(t: Date | string | number): string {
  return timeFmt.format(new Date(t))
}

export function todayHome(now: Date = new Date()): string {
  return dateFmt.format(now)
}

/** The date if it is a real YYYY-MM-DD, else today in the home's time zone. */
export function validDate(date: string | null): string {
  if (date && /^\d{4}-\d{2}-\d{2}$/.test(date)) {
    const [y, m, d] = date.split('-').map(Number)
    const check = new Date(Date.UTC(y, m - 1, d))
    if (check.getUTCFullYear() === y && check.getUTCMonth() === m - 1 && check.getUTCDate() === d) return date
  }
  return todayHome()
}

export function fmtDuration(ms: number): string {
  const min = Math.round(ms / MIN_MS)
  return min >= 60 ? `${Math.floor(min / 60)}h ${min % 60}m` : `${min}m`
}

/** YYYY-MM-DD n days after date (n may be negative). */
export function addDays(date: string, n: number): string {
  const [y, m, d] = date.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10)
}

/** The 7 dates ending on (and including) date, oldest first. */
export function weekDates(date: string): string[] {
  return [6, 5, 4, 3, 2, 1, 0].map((n) => addDays(date, -n))
}

/** From the start of the first date to the end of the last. */
export function spanRange(first: string, last: string): Range {
  return { start: dayRange(first).start, end: dayRange(last).end }
}

export function dailyMs(rows: Timed[], dates: string[]): number[] {
  return dates.map((d) => screenTimeMs(rows, dayRange(d)))
}

/** First and last use, and the longest stretch of use (gaps under 2 minutes don't break it). */
export function dayFacts(rows: Timed[], range: Range): { first: number | null; last: number | null; longestMs: number } {
  const runs: Array<[number, number]> = []
  for (const [s, e] of mergedIntervals(rows, range)) {
    const last = runs[runs.length - 1]
    if (last && s - last[1] < 2 * MIN_MS) last[1] = e
    else runs.push([s, e])
  }
  const longestMs = runs.reduce((m, [s, e]) => Math.max(m, e - s), 0)
  return { first: runs[0]?.[0] ?? null, last: runs[runs.length - 1]?.[1] ?? null, longestMs }
}

/** Use between 22:00 on date and 05:00 the next morning (home time zone). */
export function lateMs(rows: Timed[], date: string): number {
  const start = dayRange(date).start.getTime() + 22 * HOUR_MS
  const end = dayRange(addDays(date, 1)).start.getTime() + 5 * HOUR_MS
  return screenTimeMs(rows, { start: new Date(start), end: new Date(end) })
}

export interface SiteCategory {
  kind: 'site' | 'app'
  pattern: string // site: domain that also covers its subdomains; app: lowercase exe name
  category: string
  source: 'auto' | 'manual'
}

export const UNCATEGORIZED = 'Uncategorized'
export const WEB_UNKNOWN = 'Web (page unknown)'
/** Shown for pages with no domain (file://, about:blank): their time counts as WEB_UNKNOWN. */
export const NO_SITE = 'Files and blank pages'
export const siteOf = (w: { domain: string | null }): string => w.domain ?? NO_SITE
const BROWSERS = /^(chrome|msedge|firefox|brave|opera|iexplore)\.exe$/

export interface Categorizer {
  site: (domain: string | null) => string
  app: (process: string) => string // '' for a browser: its time is split by the sites seen
}

/** Category lookups from the dashboard's list; for sites the most specific (longest) matching entry wins. */
export function makeCategorizer(rows: SiteCategory[]): Categorizer {
  const sites = rows.filter((r) => r.kind === 'site').sort((a, b) => b.pattern.length - a.pattern.length)
  const apps = new Map(rows.filter((r) => r.kind === 'app').map((r) => [r.pattern, r.category]))
  return {
    site: (domain) => {
      if (!domain || domain === NO_SITE) return WEB_UNKNOWN
      const d = domain.toLowerCase()
      return sites.find((r) => d === r.pattern || d.endsWith(`.${r.pattern}`))?.category ?? UNCATEGORIZED
    },
    app: (process) => {
      const p = process.toLowerCase()
      return BROWSERS.test(p) ? '' : apps.get(p) ?? UNCATEGORIZED
    },
  }
}

/** Time per category: browser time is split by the sites seen; browser time without a matched page is WEB_UNKNOWN. */
export function byCategory(
  apps: Array<Timed & { process: string }>, web: Array<Timed & { domain: string | null }>, range: Range, cat: Categorizer,
): Array<{ key: string; ms: number }> {
  const totals = new Map<string, number>()
  const add = (c: string, ms: number) => totals.set(c, (totals.get(c) ?? 0) + ms)
  let browserMs = 0
  for (const a of clip(apps, range)) {
    const c = cat.app(a.process)
    if (c === '') browserMs += a.ms
    else add(c, a.ms)
  }
  const siteRows = clip(web, range)
  for (const w of siteRows) add(cat.site(w.domain), w.ms)
  add(WEB_UNKNOWN, Math.max(0, browserMs - siteRows.reduce((s, w) => s + w.ms, 0)))
  return [...totals].map(([key, ms]) => ({ key, ms })).filter((c) => c.ms > 0).sort((a, b) => b.ms - a.ms)
}

/** A typed site (URL or domain, "www." dropped) or app (name ending in .exe) as a category entry; null if neither. */
export function toPattern(input: string): { kind: 'site' | 'app'; pattern: string } | null {
  const t = input.trim().toLowerCase()
  if (/^[\w .()-]+\.exe$/.test(t)) return { kind: 'app', pattern: t }
  const host = t.replace(/^[a-z]+:\/\//, '').split(/[/?#:]/)[0].replace(/^www\./, '')
  return /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host) ? { kind: 'site', pattern: host } : null
}

/** Today's allowance in minutes: the limit plus today's extension. */
export function allowedMinutes(limit: TimeLimit, today: string): number {
  return limit.minutes + (limit.extra_on === today ? limit.extra_minutes : 0)
}

/** Time in the apps a limit covers: its exe, or every app in its category. */
export function limitUsedMs(limit: TimeLimit, apps: Array<Timed & { process: string }>, range: Range, cat: Categorizer): number {
  const covered = apps.filter((a) => (limit.app ? a.process.toLowerCase() === limit.app : cat.app(a.process) === limit.category))
  return screenTimeMs(covered, range)
}

export const limitName = (l: TimeLimit) => l.app ?? l.category ?? ''

/** One site, or "3 sites and apps" for a bulk change. */
const sites = (s: string, d: Record<string, unknown>) => (d.count == null ? s : `${String(d.count)} sites and apps`)

type Sentence = (who: string, s: string, d: Record<string, unknown>) => string

/** One plain sentence per kind of activity entry. */
const SENTENCES: Record<string, Sentence> = {
  home_created: (w, s) => `${w} created the home ${s}`,
  home_deleted: (w, s) => `${w} deleted the home ${s}`,
  parent_joined: (_w, s) => `${s} joined the home`,
  parent_removed: (w, s) => `${w} removed ${s}`,
  invite_made: (w) => `${w} made an invite link`,
  invite_revoked: (w) => `${w} revoked an invite link`,
  child_added: (w, s) => `${w} added ${s}`,
  child_renamed: (w, s, d) => `${w} renamed ${String(d.from)} to ${s}`,
  child_removed: (w, s) => `${w} removed ${s}`,
  schedule_changed: (w, s) => `${w} changed ${s}'s offline time`,
  laptop_added: (w, s) => `${w} added the laptop ${s}`,
  laptop_renamed: (w, s, d) => `${w} renamed the laptop ${String(d.from)} to ${s}`,
  laptop_removed: (w, s) => `${w} removed the laptop ${s}`,
  laptop_reset: (w, s) => `${w} made a new install code for ${s}`,
  laptop_connected: (_w, s) => `${s} connected for the first time`,
  laptop_updated: (_w, s, d) => `${s} updated from ${String(d.from)} to ${String(d.to)}`,
  limit_added: (w, s, d) => `${w} set a limit for ${s}: ${String(d.to)} min a day`,
  limit_changed: (w, s, d) => `${w} changed the limit for ${s} from ${String(d.from)} to ${String(d.to)} min a day`,
  limit_extended: (w, s, d) => (Number(d.to) > 0 ? `${w} gave ${s} ${String(d.to)} extra min today` : `${w} took back today's extra time for ${s}`),
  limit_removed: (w, s) => `${w} removed the limit for ${s}`,
  category_added: (w, s) => `${w} added the category ${s}`,
  category_renamed: (w, s, d) => `${w} renamed the category ${String(d.from)} to ${s}`,
  category_removed: (w, s) => `${w} removed the category ${s}`,
  site_categorized: (w, s, d) => `${w} put ${sites(s, d)} in ${d.category == null ? 'categories' : String(d.category)}`,
  site_uncategorized: (w, s, d) => `${w} took ${sites(s, d)} out of ${d.category == null ? 'their categories' : String(d.category)}`,
  diagnostics_sent: (w) => `${w} sent diagnostics`,
  signups_opened: (w) => `${w} opened sign-ups`,
  signups_closed: (w) => `${w} closed sign-ups`,
}

const unknownKind = (who: string, kind: string) => `${who}: ${kind.replace(/_/g, ' ')}`

/** "Ann renamed Noa to Noa B": an activity entry as a sentence for the home's own log. */
export function describeActivity(a: ActivityEntry): string {
  const who = a.actor_name ?? 'Someone'
  const say = SENTENCES[a.kind]
  return say ? say(who, a.subject ?? '', a.detail ?? {}) : unknownKind(who, a.kind)
}

/** What the operator sees: the kind of change without its subject ("Ann added a child"). */
const KIND_PHRASES: Record<string, string> = {
  home_created: 'created a home', home_deleted: 'deleted a home', parent_joined: 'joined a home', parent_removed: 'removed a parent',
  invite_made: 'made an invite link', invite_revoked: 'revoked an invite link',
  child_added: 'added a child', child_renamed: 'renamed a child', child_removed: 'removed a child', schedule_changed: 'changed an offline time',
  laptop_added: 'added a laptop', laptop_renamed: 'renamed a laptop', laptop_removed: 'removed a laptop', laptop_reset: 'made a new install code',
  laptop_connected: 'connected for the first time', laptop_updated: 'updated its client',
  limit_added: 'set a limit', limit_changed: 'changed a limit', limit_extended: 'changed extra time', limit_removed: 'removed a limit',
  category_added: 'added a category', category_renamed: 'renamed a category', category_removed: 'removed a category',
  site_categorized: 'put a site or app in a category', site_uncategorized: 'took a site or app out of a category',
  diagnostics_sent: 'sent diagnostics', signups_opened: 'opened sign-ups', signups_closed: 'closed sign-ups',
}

export function describeKind(kind: string, actorName: string | null): string {
  const phrase = KIND_PHRASES[kind]
  if (!phrase) return unknownKind(actorName ?? 'Someone', kind)
  return `${actorName ?? (kind.startsWith('laptop_') ? 'A laptop' : 'Someone')} ${phrase}`
}
