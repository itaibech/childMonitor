import { beforeEach, describe, expect, it, vi } from 'vitest'

const { range, rpc, upsert } = vi.hoisted(() => ({ range: vi.fn(), rpc: vi.fn(), upsert: vi.fn() }))

vi.mock('./supabase.ts', () => {
  const q: Record<string, unknown> = { range, upsert }
  for (const m of ['select', 'in', 'lt', 'gt', 'gte', 'order']) q[m] = () => q
  return { supabase: { from: () => q, rpc } }
})

import { fetchDay, fetchMyHome, inviteLink, setSiteCategory } from './data.ts'

const rows = (n: number) => Array.from({ length: n }, (_, i) => ({ id: String(i) }))

describe('fetchDay pagination', () => {
  beforeEach(() => {
    range.mockReset()
  })

  it('fetches every page until a short page', async () => {
    range.mockImplementation((from: number) =>
      Promise.resolve({ data: from === 0 ? rows(1000) : rows(5), error: null }),
    )
    const day = await fetchDay(['d1'], { start: new Date(0), end: new Date(1e9) })
    expect(day.apps).toHaveLength(1005)
    expect(range).toHaveBeenCalledWith(0, 999)
    expect(range).toHaveBeenCalledWith(1000, 1999)
  })
})

describe('homes', () => {
  it('makes an invite link to the join page', () => {
    expect(inviteLink('abc')).toMatch(/#\/join\/abc$/)
  })

  it('has no home when the server returns none', async () => {
    rpc.mockResolvedValue({ data: [], error: null })
    expect(await fetchMyHome()).toBeNull()
    expect(rpc).toHaveBeenCalledWith('my_home_info')
  })

  it('sets a site category within the home', async () => {
    upsert.mockResolvedValue({ error: null })
    await setSiteCategory('site', 'X.com', 'Games')
    expect(upsert).toHaveBeenCalledWith(
      { kind: 'site', pattern: 'x.com', category: 'Games', source: 'manual' },
      { onConflict: 'home_id,kind,pattern' },
    )
  })
})
