import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const { getSession, select, fetchMyHome, redeemInvite, createHome } = vi.hoisted(() => ({
  getSession: vi.fn(),
  select: vi.fn(),
  fetchMyHome: vi.fn(),
  redeemInvite: vi.fn(),
  createHome: vi.fn(),
}))

vi.mock('./supabase.ts', () => ({
  supabase: {
    auth: {
      getSession,
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe: vi.fn() } } }),
      signInWithOAuth: vi.fn(),
      signOut: vi.fn(),
    },
    from: () => ({ select }),
  },
}))

vi.mock('./data.ts', async (orig) => ({ ...(await orig<typeof import('./data.ts')>()), fetchMyHome, redeemInvite, createHome }))

import { App } from './App.tsx'

const signedIn = () => getSession.mockResolvedValue({ data: { session: { user: { email: 'someone@x.com' } } } })

describe('App auth gate', () => {
  beforeEach(() => {
    select.mockResolvedValue({ data: null, error: { message: 'permission denied' } })
    fetchMyHome.mockReset()
    redeemInvite.mockReset()
    createHome.mockReset()
    localStorage.clear()
    location.hash = ''
  })
  afterEach(cleanup)

  it('offers Google sign-in only', async () => {
    getSession.mockResolvedValue({ data: { session: null } })
    render(<App />)
    expect(await screen.findByRole('button', { name: 'Sign in with Google' })).toBeTruthy()
    expect(screen.queryByLabelText('Password')).toBeNull()
    expect(screen.getByRole('link', { name: 'Terms' }).getAttribute('href')).toBe('#/terms')
    expect(screen.getByRole('link', { name: 'Privacy' }).getAttribute('href')).toBe('#/privacy')
  })

  it('shows the privacy and terms pages without signing in', async () => {
    getSession.mockResolvedValue({ data: { session: null } })
    location.hash = '#/privacy'
    render(<App />)
    expect(await screen.findByRole('heading', { level: 1, name: 'Privacy' })).toBeTruthy()
    expect(screen.getByText(/kept for 90 days/)).toBeTruthy()
    expect(screen.getByText(/could technically read any data/)).toBeTruthy()
    expect(screen.getByText(/A few things stay afterwards/)).toBeTruthy()
    cleanup()
    location.hash = '#/terms'
    render(<App />)
    expect(await screen.findByRole('heading', { level: 1, name: 'Terms of use' })).toBeTruthy()
  })

  it('shows the privacy page to a signed-in parent too', async () => {
    signedIn()
    fetchMyHome.mockResolvedValue({ id: 'h', name: 'Ann home', timezone: 'UTC', role: 'owner' })
    location.hash = '#/privacy'
    render(<App />)
    expect(await screen.findByRole('heading', { level: 1, name: 'Privacy' })).toBeTruthy()
  })

  it('asks a parent with no home to create one', async () => {
    signedIn()
    fetchMyHome.mockResolvedValue(null)
    render(<App />)
    expect(await screen.findByRole('button', { name: 'Create home' })).toBeTruthy()
  })

  it('creates a home in the browser time zone', async () => {
    signedIn()
    fetchMyHome.mockResolvedValueOnce(null).mockResolvedValue({ id: 'h', name: 'Our home', timezone: 'UTC', role: 'owner' })
    createHome.mockResolvedValue('h')
    render(<App />)
    fireEvent.change(await screen.findByLabelText('Home name'), { target: { value: 'Our home' } })
    fireEvent.click(screen.getByRole('button', { name: 'Create home' }))
    await waitFor(() => expect(createHome).toHaveBeenCalledWith('Our home', Intl.DateTimeFormat().resolvedOptions().timeZone))
    expect(await screen.findByText('Our home')).toBeTruthy()
  })

  it('says when sign-ups are closed', async () => {
    signedIn()
    fetchMyHome.mockResolvedValue(null)
    createHome.mockRejectedValue(new Error('signups closed'))
    render(<App />)
    fireEvent.change(await screen.findByLabelText('Home name'), { target: { value: 'X' } })
    fireEvent.click(screen.getByRole('button', { name: 'Create home' }))
    expect(await screen.findByText(/isn't open for new homes yet/)).toBeTruthy()
  })

  it('keeps an invite link through sign-in', async () => {
    location.hash = '#/join/ab12'
    getSession.mockResolvedValue({ data: { session: null } })
    render(<App />)
    await screen.findByRole('button', { name: 'Sign in with Google' })
    expect(localStorage.getItem('cm.invite')).toBe('ab12')
  })

  it('joins the home from a kept invite after sign-in', async () => {
    localStorage.setItem('cm.invite', 'tok')
    signedIn()
    fetchMyHome.mockResolvedValueOnce(null).mockResolvedValue({ id: 'h', name: 'Their home', timezone: 'UTC', role: 'parent' })
    redeemInvite.mockResolvedValue('h')
    render(<App />)
    expect(await screen.findByText('Their home')).toBeTruthy()
    expect(redeemInvite).toHaveBeenCalledWith('tok')
    expect(localStorage.getItem('cm.invite')).toBeNull()
  })

  it('drops a kept invite when the account already has a home', async () => {
    localStorage.setItem('cm.invite', 'tok')
    signedIn()
    fetchMyHome.mockResolvedValue({ id: 'h', name: 'Our home', timezone: 'UTC', role: 'owner' })
    render(<App />)
    expect(await screen.findByText(/already in a home/)).toBeTruthy()
    expect(redeemInvite).not.toHaveBeenCalled()
    expect(localStorage.getItem('cm.invite')).toBeNull()
  })
})
