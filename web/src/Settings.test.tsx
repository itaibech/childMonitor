import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const m = vi.hoisted(() => ({
  fetchChildren: vi.fn(),
  fetchDevices: vi.fn(),
  fetchDeviceUsers: vi.fn(),
  createDevice: vi.fn(),
  setSupervised: vi.fn(),
  resetDeviceToken: vi.fn(),
  deleteDevice: vi.fn(),
  addChild: vi.fn(),
  renameChild: vi.fn(),
  deleteChild: vi.fn(),
  setChildPhoto: vi.fn(),
  setOffline: vi.fn(),
  fetchCategories: vi.fn(),
  fetchSiteCategories: vi.fn(),
  fetchUncategorized: vi.fn(),
  addCategory: vi.fn(),
  fetchTimeLimits: vi.fn(),
  fetchMyHome: vi.fn(),
  listMembers: vi.fn(),
  listInvites: vi.fn(),
  makeInvite: vi.fn(),
  removeParent: vi.fn(),
  revokeInvite: vi.fn(),
  deleteHome: vi.fn(),
  inviteLink: (t: string) => `https://x.test/#/join/${t}`,
  fetchAdminOverview: vi.fn(),
  setSignupsOpen: vi.fn(),
  fetchActivity: vi.fn(),
  fetchAdminActivity: vi.fn(),
  ACTIVITY_PAGE: 2,
}))
vi.mock('./data.ts', () => m)

import { Activity, AllHomes, Settings } from './Settings.tsx'

const device = { id: 'dev1', child_id: 'c1', name: 'Kitchen', created_at: '2026-11-01T00:00:00Z', last_seen_at: null, agent_version: null }

describe('Settings', () => {
  beforeEach(() => {
    m.fetchChildren.mockResolvedValue([{ id: 'c1', name: 'Noa', color: '#f00' }])
    m.fetchDevices.mockResolvedValue([device])
    m.fetchDeviceUsers.mockResolvedValue([
      { device_id: 'dev1', sid: 'S-1', win_user: 'noa', is_admin: false, supervised: true, first_seen_at: '' },
      { device_id: 'dev1', sid: 'S-2', win_user: 'itai', is_admin: true, supervised: false, first_seen_at: '' },
    ])
    m.createDevice.mockResolvedValue('tok123')
    m.setSupervised.mockResolvedValue(undefined)
    m.fetchCategories.mockResolvedValue([{ name: 'Games', color: '#f5b84b', position: 1 }])
    m.fetchSiteCategories.mockResolvedValue([])
    m.fetchUncategorized.mockResolvedValue([])
    m.addCategory.mockResolvedValue(undefined)
    m.fetchTimeLimits.mockResolvedValue([])
    m.fetchMyHome.mockResolvedValue({ id: 'h', name: 'Our home', timezone: 'UTC', role: 'owner' })
    m.listMembers.mockResolvedValue([
      { user_id: 'u1', role: 'owner', name: 'Ann', email: 'ann@x.test', joined_at: '' },
      { user_id: 'u2', role: 'parent', name: 'Ben', email: 'ben@x.test', joined_at: '' },
    ])
    m.listInvites.mockResolvedValue([])
    m.makeInvite.mockResolvedValue('ab12')
    m.removeParent.mockResolvedValue(undefined)
  })
  afterEach(() => {
    cleanup()
    vi.clearAllMocks()
  })

  it('offers a photo and removes an existing one', async () => {
    render(<Settings />)
    expect(await screen.findByLabelText('Photo of Noa')).toBeTruthy()
    expect(screen.getByText('Add photo')).toBeTruthy()
    cleanup()
    m.fetchChildren.mockResolvedValue([{ id: 'c1', name: 'Noa', color: '#f00', photo: 'data:image/jpeg;base64,AAAA' }])
    m.setChildPhoto.mockResolvedValue(undefined)
    render(<Settings />)
    fireEvent.click(await screen.findByRole('button', { name: 'Remove photo' }))
    await waitFor(() => expect(m.setChildPhoto).toHaveBeenCalledWith('c1', null))
  })

  it('saves offline time for a child', async () => {
    m.setOffline.mockResolvedValue(undefined)
    render(<Settings />)
    fireEvent.click(await screen.findByRole('checkbox', { name: 'Turn the internet off at night' }))
    fireEvent.change(screen.getAllByLabelText('From')[0], { target: { value: '21:00' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))
    await waitFor(() => expect(m.setOffline).toHaveBeenCalledWith('c1', {
      enabled: true, weekday: { from: '21:00', to: '07:00' }, weekend: { from: '23:00', to: '08:00' },
    }))
  })

  it('pairs a laptop and shows the token and install command', async () => {
    render(<Settings />)
    fireEvent.change(await screen.findByLabelText('Laptop name'), { target: { value: 'Desk' } })
    fireEvent.change(screen.getByLabelText('Child'), { target: { value: 'c1' } })
    fireEvent.click(screen.getByRole('button', { name: 'Add laptop' }))
    await waitFor(() => expect(m.createDevice).toHaveBeenCalledWith('c1', 'Desk'))
    expect(await screen.findByText(/install\.ps1 -Token tok123$/)).toBeTruthy()
    expect(screen.getByText(/only once/i)).toBeTruthy()
  })

  it('tells which laptop needs a service update', async () => {
    m.fetchDevices.mockResolvedValue([{ ...device, last_seen_at: '2026-11-19T10:00:00Z', agent_version: '0.1.0' }])
    render(<Settings />)
    expect(await screen.findByText(/Service 0\.1\.0 is out of date.*install again on Kitchen/)).toBeTruthy()
  })

  it('adds a category from Settings', async () => {
    render(<Settings />)
    fireEvent.change(await screen.findByLabelText('New category name'), { target: { value: 'Art' } })
    fireEvent.click(screen.getByRole('button', { name: 'Add category' }))
    await waitFor(() => expect(m.addCategory).toHaveBeenCalledWith('Art', '#5b9fd0'))
  })

  it('marks admin accounts and toggles supervision', async () => {
    render(<Settings />)
    expect(await screen.findByText('admin')).toBeTruthy()
    const box = await screen.findByLabelText('Supervised noa')
    fireEvent.click(box)
    await waitFor(() => expect(m.setSupervised).toHaveBeenCalledWith('dev1', 'S-1', false))
  })

  it('lets the owner remove the other parent but not themself', async () => {
    render(<Settings />)
    expect(await screen.findByText(/ben@x\.test/)).toBeTruthy()
    const remove = screen.getAllByRole('button', { name: /^Remove (Ann|Ben)$/ })
    expect(remove.map((b) => b.getAttribute('aria-label'))).toEqual(['Remove Ben'])
    fireEvent.click(remove[0])
    await waitFor(() => expect(m.removeParent).toHaveBeenCalledWith('u2'))
  })

  it('hides owner actions from a parent', async () => {
    m.fetchMyHome.mockResolvedValue({ id: 'h', name: 'Our home', timezone: 'UTC', role: 'parent' })
    render(<Settings />)
    expect(await screen.findByText(/ben@x\.test/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'Delete home' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Remove Ben' })).toBeNull()
  })

  it('shows a new invite link once', async () => {
    render(<Settings />)
    fireEvent.click(await screen.findByRole('button', { name: 'Invite a parent' }))
    expect(await screen.findByText('https://x.test/#/join/ab12')).toBeTruthy()
    expect(screen.getByText(/works once, for 7 days/i)).toBeTruthy()
  })
})

describe('All homes (super admin)', () => {
  afterEach(() => {
    cleanup()
    vi.clearAllMocks()
  })

  it('lists each home with parents and laptops, and flips sign-ups', async () => {
    m.fetchAdminOverview.mockResolvedValue({
      signups_open: false,
      homes: [{
        id: 'h1', name: 'Cohen home', created_at: '2026-12-01T00:00:00Z', timezone: 'Asia/Jerusalem', children: 2, open_invites: 1,
        members: [{ name: 'Dana', email: 'dana@x.test', role: 'owner' }],
        devices: [{ name: 'Desk PC', agent_version: '1.2.0 (2026-11-20)', last_seen_at: null }],
      }],
    })
    m.setSignupsOpen.mockResolvedValue(undefined)
    m.fetchAdminActivity.mockResolvedValue([{ id: 9, at: '2026-12-11T10:00:00Z', home: 'Cohen home', actor_name: 'Dana', actor_email: 'dana@x.test', kind: 'child_added' }])
    render(<AllHomes />)
    expect(await screen.findByText('Cohen home')).toBeTruthy()
    expect(screen.getByText('dana@x.test')).toBeTruthy()
    expect(screen.getByText(/Desk PC/)).toBeTruthy()
    expect(screen.getByText(/2 children/)).toBeTruthy()
    fireEvent.click(screen.getByLabelText('Sign-ups open'))
    await waitFor(() => expect(m.setSignupsOpen).toHaveBeenCalledWith(true))
    expect(await screen.findByText(/dana@x\.test added a child/)).toBeTruthy()
  })
})

describe('Activity', () => {
  afterEach(() => {
    cleanup()
    vi.clearAllMocks()
  })
  const entry = (id: number, at: string, kind: string, subject: string) => ({ id, at, actor: 'u', actor_name: 'Ann', actor_email: 'ann@x.test', kind, subject, detail: null })

  it('lists changes by day, newest first, and loads older ones', async () => {
    m.fetchActivity
      .mockResolvedValueOnce([entry(5, '2026-12-11T10:00:00Z', 'child_added', 'Noa'), entry(4, '2026-12-10T09:00:00Z', 'laptop_added', 'Desk PC')])
      .mockResolvedValueOnce([entry(3, '2026-12-09T08:00:00Z', 'invite_made', '')])
    render(<Activity />)
    expect(await screen.findByText('Ann added Noa')).toBeTruthy()
    expect(screen.getByText('Ann added the laptop Desk PC')).toBeTruthy()
    expect(screen.getAllByText('ann@x.test')).toHaveLength(2)
    expect(screen.getByRole('heading', { name: /11 December/ })).toBeTruthy()
    expect(screen.getByRole('heading', { name: /10 December/ })).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Show older' }))
    expect(await screen.findByText('Ann made an invite link')).toBeTruthy()
    expect(m.fetchActivity).toHaveBeenLastCalledWith(4)
    expect(screen.queryByRole('button', { name: 'Show older' })).toBeNull()
  })

  it('says when nothing has happened yet', async () => {
    m.fetchActivity.mockResolvedValue([])
    render(<Activity />)
    expect(await screen.findByText(/Nothing here yet/)).toBeTruthy()
  })
})
