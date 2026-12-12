import type { Session } from '@supabase/supabase-js'
import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from './supabase.ts'
import { HomeArt, Logo } from './art.tsx'
import { Categories } from './Categories.tsx'
import * as data from './data.ts'
import { setHomeTimeZone } from './usage.ts'
import { ChildDay } from './ChildDay.tsx'
import { Diagnose, Download } from './Download.tsx'
import { Home } from './Home.tsx'
import { LegalLinks, Privacy, Terms } from './Legal.tsx'
import { Activity, AllHomes, Settings } from './Settings.tsx'
import type { Home as HomeInfo } from './types.ts'

const INVITE_KEY = 'cm.invite'

export type Route =
  | { page: 'home' }
  | { page: 'child'; id: string; date: string | null; week: boolean }
  | { page: 'settings' }
  | { page: 'download' }
  | { page: 'diagnose' }
  | { page: 'categories' }
  | { page: 'admin' }
  | { page: 'activity' }
  | { page: 'terms' }
  | { page: 'privacy' }

export function parseRoute(hash: string): Route {
  const [path = '', query = ''] = hash.replace(/^#\/?/, '').split('?')
  const parts = path.split('/')
  if (parts[0] === 'settings') return { page: 'settings' }
  if (parts[0] === 'download') return { page: 'download' }
  if (parts[0] === 'diagnose') return { page: 'diagnose' }
  if (parts[0] === 'categories') return { page: 'categories' }
  if (parts[0] === 'admin') return { page: 'admin' }
  if (parts[0] === 'activity') return { page: 'activity' }
  if (parts[0] === 'terms') return { page: 'terms' }
  if (parts[0] === 'privacy') return { page: 'privacy' }
  if (parts[0] === 'child' && parts[1]) {
    const q = new URLSearchParams(query)
    return { page: 'child', id: parts[1], date: q.get('date'), week: q.get('view') === 'week' }
  }
  return { page: 'home' }
}

function useSession(): Session | null | undefined {
  const [session, setSession] = useState<Session | null | undefined>(undefined)
  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setSession(data.session))
    const { data } = supabase.auth.onAuthStateChange((_e, s) => setSession(s))
    return () => data.subscription.unsubscribe()
  }, [])
  return session
}

function useRoute(): Route {
  const [hash, setHash] = useState(location.hash)
  useEffect(() => {
    const on = () => setHash(location.hash)
    addEventListener('hashchange', on)
    return () => removeEventListener('hashchange', on)
  }, [])
  return parseRoute(hash)
}

function Nav({ page, home, operator }: { page: Route['page']; home: HomeInfo; operator: boolean }) {
  const link = (href: string, label: string, on: boolean) => <a href={href} aria-current={on ? 'page' : undefined}>{label}</a>
  return (
    <header className="topbar">
      <nav aria-label="Main">
        <a className="brand" href="#/"><Logo />Child Monitor</a>
        {link('#/', 'Today', page === 'home' || page === 'child')}
        {link('#/download', 'Install', page === 'download')}
        {link('#/categories', 'Categories', page === 'categories')}
        {link('#/settings', 'Settings', page === 'settings')}
        {link('#/activity', 'Activity', page === 'activity')}
        {link('#/diagnose', 'Diagnostics', page === 'diagnose')}
        {operator && link('#/admin', 'All homes', page === 'admin')}
      </nav>
      <span className="home-name">{home.name}</span>
      <button className="btn btn-quiet" onClick={() => void supabase.auth.signOut()}>Sign out</button>
    </header>
  )
}

function Page({ route }: { route: Route }) {
  if (route.page === 'settings') return <Settings />
  if (route.page === 'download') return <Download />
  if (route.page === 'diagnose') return <Diagnose />
  if (route.page === 'categories') return <Categories />
  if (route.page === 'admin') return <AllHomes />
  if (route.page === 'activity') return <Activity />
  if (route.page === 'child') return <ChildDay id={route.id} date={route.date} week={route.week} />
  return <Home />
}

function SignIn() {
  const google = () =>
    supabase.auth.signInWithOAuth({ provider: 'google', options: { redirectTo: location.origin + location.pathname } })
  return (
    <main className="signin">
      <HomeArt />
      <h1>Child Monitor</h1>
      <p className="lede">See how the children spend their time on their laptops.</p>
      {localStorage.getItem(INVITE_KEY) && <p className="note">Sign in to join the home you were invited to.</p>}
      <button className="btn" onClick={() => void google()}>Sign in with Google</button>
      <p className="muted">By signing in you agree to the terms and privacy policy.</p>
      <LegalLinks />
    </main>
  )
}

const NOT_OPEN = "Child Monitor isn't open for new homes yet. Ask a parent who uses it for an invite link."
const friendly = (e: unknown) => {
  const m = e instanceof Error ? e.message : String(e)
  return m.includes('signups closed') ? NOT_OPEN : m
}

function CreateHome({ onDone, notice }: { onDone: () => void; notice: string }) {
  const [error, setError] = useState(notice)
  const [busy, setBusy] = useState(false)
  const submit = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    const name = String(new FormData(e.currentTarget).get('name')).trim()
    setBusy(true)
    data.createHome(name, Intl.DateTimeFormat().resolvedOptions().timeZone)
      .then(onDone, (err: unknown) => setError(friendly(err)))
      .finally(() => setBusy(false))
  }
  return (
    <main className="signin">
      <HomeArt />
      <h1>Create your home</h1>
      <p className="lede">Your children, laptops and settings live in your home. Invite the other parent from Settings.</p>
      <form onSubmit={submit}>
        <label htmlFor="home-name">Home name</label>
        <input id="home-name" name="name" maxLength={60} placeholder="The Cohen family" required />
        {error && <p role="alert">{error}</p>}
        <button className="btn" type="submit" disabled={busy}>Create home</button>
      </form>
      <button className="btn btn-quiet" onClick={() => void supabase.auth.signOut()}>Sign out</button>
      <LegalLinks />
    </main>
  )
}

/** The signed-in parent's home; joins from a kept invite link first. undefined while loading. */
function useHome(): { home: HomeInfo | null | undefined; notice: string; reload: () => void } {
  const [home, setHome] = useState<HomeInfo | null | undefined>(undefined)
  const [notice, setNotice] = useState('')
  const reload = useCallback(() => {
    data.fetchMyHome().then(async (h) => {
      const token = localStorage.getItem(INVITE_KEY)
      localStorage.removeItem(INVITE_KEY) // used at most once, and never left for the next account on this browser
      if (h && token) setNotice("You're already in a home, so the invite link wasn't used.")
      if (h || !token) return h
      return data.redeemInvite(token).then(() => data.fetchMyHome(), (e: unknown) => { setNotice(`Couldn't join: ${friendly(e)}`); return null })
    }).then((h) => { if (h) setHomeTimeZone(h.timezone); setHome(h) }, (e: unknown) => { setNotice(friendly(e)); setHome(null) })
  }, [])
  useEffect(reload, [reload])
  return { home, notice, reload }
}

/** "#/join/<token>": keep the token through the Google redirect, then go home. */
function keepInvite(): void {
  const m = /^#\/join\/([0-9a-f]+)$/i.exec(location.hash)
  if (!m) return
  localStorage.setItem(INVITE_KEY, m[1])
  history.replaceState(null, '', location.pathname + location.search + '#/')
}

function Signed({ email }: { email: string | undefined }) {
  const route = useRoute()
  const { home, notice, reload } = useHome()
  const operator = email === data.OPERATOR
  if (home === undefined) return null
  if (operator && route.page === 'admin' && !home) return <main className="shell"><AllHomes /></main>
  if (!home) return <CreateHome onDone={reload} notice={notice} />
  return (
    <>
      <Nav page={route.page} home={home} operator={operator} />
      <main className="shell">{notice && <p className="note" role="status">{notice}</p>}<Page route={route} /></main>
      <footer className="shell"><LegalLinks /></footer>
    </>
  )
}

export function App() {
  useState(keepInvite)
  const session = useSession()
  const route = useRoute()
  if (route.page === 'terms') return <Terms />
  if (route.page === 'privacy') return <Privacy />
  if (session === undefined) return null
  return session ? <Signed email={session.user.email} /> : <SignIn />
}
