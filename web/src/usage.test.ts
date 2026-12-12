import { describe, it, expect } from 'vitest'
import { addDays, describeActivity, describeKind, allowedMinutes, byCategory, limitUsedMs, byHour, clip, dailyMs, dayFacts, dayRange, lateMs, makeCategorizer, NO_SITE, screenTimeMs, siteOf, toPattern, topBy, UNCATEGORIZED, WEB_UNKNOWN, weekDates } from './usage'

const MIN = 60_000
const row = (s: string, e: string, process = 'a.exe') => ({ started_at: s, ended_at: e, process })

describe('usage', () => {
  it('splits session across Jerusalem midnight', () => {
    const rows = [row('2026-11-18T21:30:00Z', '2026-11-18T22:30:00Z')]
    expect(screenTimeMs(rows, dayRange('2026-11-18'))).toBe(30 * MIN)
    expect(screenTimeMs(rows, dayRange('2026-11-19'))).toBe(30 * MIN)
  })

  it('overlapping sessions count once', () => {
    const rows = [
      row('2026-11-18T10:00:00Z', '2026-11-18T11:00:00Z'),
      row('2026-11-18T10:30:00Z', '2026-11-18T11:30:00Z'),
    ]
    expect(screenTimeMs(rows, dayRange('2026-11-18'))).toBe(90 * MIN)
  })

  it('treats ended_at before started_at as zero length', () => {
    const rows = [row('2026-11-18T11:00:00Z', '2026-11-18T10:00:00Z')]
    expect(screenTimeMs(rows, dayRange('2026-11-18'))).toBe(0)
    expect(clip(rows, dayRange('2026-11-18'))).toEqual([])
  })

  it('day ranges handle DST lengths', () => {
    const hours = (d: string) => {
      const r = dayRange(d)
      return (r.end.getTime() - r.start.getTime()) / 3_600_000
    }
    expect(hours('2026-10-25')).toBe(25)
    expect(hours('2026-03-27')).toBe(23)
    expect(hours('2026-11-18')).toBe(24)
    expect(dayRange('2026-11-18').start.toISOString()).toBe('2026-11-17T22:00:00.000Z')
  })

  it('byHour sums to screenTime and has DST-correct length', () => {
    const rows = [
      row('2026-11-18T06:15:00Z', '2026-11-18T07:45:00Z'),
      row('2026-11-18T07:00:00Z', '2026-11-18T08:10:00Z'),
      row('2026-11-18T21:30:00Z', '2026-11-18T22:30:00Z'),
    ]
    const range = dayRange('2026-11-18')
    const bars = byHour(rows, range)
    expect(bars).toHaveLength(24)
    expect(bars.reduce((a, b) => a + b, 0)).toBeCloseTo(screenTimeMs(rows, range) / MIN)
    expect(byHour([], dayRange('2026-10-25'))).toHaveLength(25)
    expect(byHour([], dayRange('2026-03-27'))).toHaveLength(23)
  })

  it('topBy groups by process', () => {
    const rows = clip(
      [
        row('2026-11-18T10:00:00Z', '2026-11-18T10:10:00Z', 'chrome.exe'),
        row('2026-11-18T11:00:00Z', '2026-11-18T11:05:00Z', 'chrome.exe'),
        row('2026-11-18T12:00:00Z', '2026-11-18T12:20:00Z', 'game.exe'),
      ],
      dayRange('2026-11-18'),
    )
    expect(topBy(rows, (r) => r.process)).toEqual([
      { key: 'game.exe', ms: 20 * MIN },
      { key: 'chrome.exe', ms: 15 * MIN },
    ])
  })
})

describe('week and insights', () => {
  it('addDays and weekDates cross month ends', () => {
    expect(addDays('2026-11-30', 1)).toBe('2026-12-01')
    expect(weekDates('2026-11-03')).toEqual(['2026-10-28', '2026-10-29', '2026-10-30', '2026-10-31', '2026-11-01', '2026-11-02', '2026-11-03'])
  })

  it('dailyMs splits per Jerusalem day', () => {
    const rows = [row('2026-11-17T21:30:00Z', '2026-11-17T22:30:00Z')]
    expect(dailyMs(rows, ['2026-11-17', '2026-11-18'])).toEqual([30 * MIN, 30 * MIN])
  })

  it('dayFacts joins short gaps into one stretch', () => {
    const rows = [
      row('2026-11-18T08:00:00Z', '2026-11-18T08:30:00Z'),
      row('2026-11-18T08:31:00Z', '2026-11-18T09:00:00Z'),
      row('2026-11-18T12:00:00Z', '2026-11-18T12:10:00Z'),
    ]
    const f = dayFacts(rows, dayRange('2026-11-18'))
    expect(f.first).toBe(Date.parse('2026-11-18T08:00:00Z'))
    expect(f.last).toBe(Date.parse('2026-11-18T12:10:00Z'))
    expect(f.longestMs).toBe(60 * MIN)
    expect(dayFacts([], dayRange('2026-11-18'))).toEqual({ first: null, last: null, longestMs: 0 })
  })

  it('lateMs counts 22:00 to 05:00 Jerusalem time after the date', () => {
    // 22:30-23:00 Jerusalem on the 18th (UTC+2) and 06:00 on the 19th, which is not late
    const rows = [row('2026-11-18T20:30:00Z', '2026-11-18T21:00:00Z'), row('2026-11-19T04:00:00Z', '2026-11-19T04:30:00Z')]
    expect(lateMs(rows, '2026-11-18')).toBe(30 * MIN)
  })

  it('byCategory uses sites for browser time and keeps unmatched browser time apart', () => {
    const cat = makeCategorizer([
      { kind: 'site', pattern: 'youtube.com', category: 'Video', source: 'auto' },
      { kind: 'site', pattern: 'music.youtube.com', category: 'Music', source: 'auto' },
      { kind: 'app', pattern: 'robloxplayerbeta.exe', category: 'Games', source: 'auto' },
    ])
    const range = dayRange('2026-11-18')
    const apps = [
      row('2026-11-18T08:00:00Z', '2026-11-18T09:00:00Z', 'chrome.exe'),
      row('2026-11-18T09:00:00Z', '2026-11-18T09:30:00Z', 'RobloxPlayerBeta.exe'),
      row('2026-11-18T10:00:00Z', '2026-11-18T10:10:00Z', 'notepad.exe'),
    ]
    const web = [{ started_at: '2026-11-18T08:00:00Z', ended_at: '2026-11-18T08:40:00Z', domain: 'www.youtube.com' }]
    expect(byCategory(apps, web, range, cat)).toEqual([
      { key: 'Video', ms: 40 * MIN }, { key: 'Games', ms: 30 * MIN }, { key: WEB_UNKNOWN, ms: 20 * MIN }, { key: UNCATEGORIZED, ms: 10 * MIN },
    ])
    expect(cat.site('music.youtube.com')).toBe('Music') // the most specific entry wins
    expect(cat.site('notyoutube.com')).toBe(UNCATEGORIZED)
  })

  it('byCategory counts a page with no domain (file://, about:blank) as page unknown', () => {
    const cat = makeCategorizer([])
    const range = dayRange('2026-11-18')
    const web = [{ started_at: '2026-11-18T08:00:00Z', ended_at: '2026-11-18T08:10:00Z', domain: null }]
    expect(byCategory([], web, range, cat)).toEqual([{ key: WEB_UNKNOWN, ms: 10 * MIN }])
    expect(topBy(clip(web, range), siteOf)).toEqual([{ key: NO_SITE, ms: 10 * MIN }])
    expect(cat.site(NO_SITE)).toBe(WEB_UNKNOWN)
  })
})

describe('toPattern', () => {
  it('turns what a parent types into a site or app entry', () => {
    expect(toPattern(' https://www.Example.com/games?x=1 ')).toEqual({ kind: 'site', pattern: 'example.com' })
    expect(toPattern('sub.example.co.il')).toEqual({ kind: 'site', pattern: 'sub.example.co.il' })
    expect(toPattern('Fortnite.EXE')).toEqual({ kind: 'app', pattern: 'fortnite.exe' })
    expect(toPattern('not a site')).toBeNull()
    expect(toPattern('')).toBeNull()
  })
})

describe('time limits', () => {
  const base = { id: 'l', child_id: 'c', app: null, category: null, minutes: 60, extra_minutes: 30, extra_on: '2026-11-20' }
  const at = (h: number, m = 0) => `2026-11-20T${String(h - 2).padStart(2, '0')}:${String(m).padStart(2, '0')}:00Z` // Jerusalem is UTC+2
  const apps = [
    { process: 'RobloxPlayerBeta.exe', started_at: at(10), ended_at: at(11) },
    { process: 'minecraft.exe', started_at: at(12), ended_at: at(12, 30) },
    { process: 'chrome.exe', started_at: at(13), ended_at: at(14) },
  ]
  const cat = makeCategorizer([
    { kind: 'app', pattern: 'robloxplayerbeta.exe', category: 'Games', source: 'auto' },
    { kind: 'app', pattern: 'minecraft.exe', category: 'Games', source: 'auto' },
  ])
  it('counts the app, or every app in the category', () => {
    expect(limitUsedMs({ ...base, app: 'robloxplayerbeta.exe' }, apps, dayRange('2026-11-20'), cat)).toBe(60 * 60_000)
    expect(limitUsedMs({ ...base, category: 'Games' }, apps, dayRange('2026-11-20'), cat)).toBe(90 * 60_000)
  })
  it("adds today's extension only on its day", () => {
    expect(allowedMinutes(base, '2026-11-20')).toBe(90)
    expect(allowedMinutes(base, '2026-11-21')).toBe(60)
  })
})

describe('home time zone', () => {
  it('today and clock times follow the home time zone', async () => {
    const u = await import('./usage.ts')
    const t = new Date('2026-12-11T23:30:00Z') // 01:30 on the 12th in Jerusalem, 18:30 on the 11th in New York
    expect(u.todayHome(t)).toBe('2026-12-12')
    u.setHomeTimeZone('America/New_York')
    expect(u.todayHome(t)).toBe('2026-12-11')
    expect(u.fmtTime(t)).toBe('18:30')
    expect(u.dayRange('2026-12-11').start.toISOString()).toBe('2026-12-11T05:00:00.000Z')
    u.setHomeTimeZone('Asia/Jerusalem')
  })
})

describe('activity sentences', () => {
  const a = (kind: string, subject: string | null, detail: Record<string, unknown> | null = null, actor_name: string | null = 'Ann') =>
    ({ id: 1, at: '2026-12-11T10:00:00Z', actor: null, actor_name, actor_email: null, kind, subject, detail })

  it('says who changed what', () => {
    expect(describeActivity(a('child_renamed', 'Noa B', { from: 'Noa' }))).toBe('Ann renamed Noa to Noa B')
    expect(describeActivity(a('limit_changed', 'Noa · Games', { from: 30, to: 45 }))).toBe('Ann changed the limit for Noa · Games from 30 to 45 min a day')
    expect(describeActivity(a('limit_extended', 'Noa · Games', { to: 20 }))).toBe('Ann gave Noa · Games 20 extra min today')
    expect(describeActivity(a('limit_extended', 'Noa · Games', { to: 0 }))).toBe("Ann took back today's extra time for Noa · Games")
    expect(describeActivity(a('site_categorized', 'roblox.com', { category: 'Games' }))).toBe('Ann put roblox.com in Games')
    expect(describeActivity(a('site_categorized', null, { count: 3, category: 'Games' }))).toBe('Ann put 3 sites and apps in Games')
    expect(describeActivity(a('site_categorized', null, { count: 3, category: null }))).toBe('Ann put 3 sites and apps in categories')
    expect(describeActivity(a('site_uncategorized', null, { count: 2, category: 'Games' }))).toBe('Ann took 2 sites and apps out of Games')
  })

  it('tells laptop events without a person', () => {
    expect(describeActivity(a('laptop_connected', 'Desk PC', null, null))).toBe('Desk PC connected for the first time')
    expect(describeActivity(a('laptop_updated', 'Desk PC', { from: '1.1.0', to: '1.2.0' }, null))).toBe('Desk PC updated from 1.1.0 to 1.2.0')
  })

  it('names the joining parent and copes with unknown kinds', () => {
    expect(describeActivity(a('parent_joined', 'dana@x.test', null, 'Dana'))).toBe('dana@x.test joined the home')
    expect(describeActivity(a('something_new', 'x', null, null))).toBe('Someone: something new')
  })

  it('describes a kind without its subject, for the operator', () => {
    expect(describeKind('child_added', 'Ann')).toBe('Ann added a child')
    expect(describeKind('laptop_connected', null)).toBe('A laptop connected for the first time')
    expect(describeKind('something_new', null)).toBe('Someone: something new')
  })
})
