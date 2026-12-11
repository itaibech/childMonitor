import type { ChangeEvent, CSSProperties, FormEvent } from 'react'
import { Avatar } from './art.tsx'
import { useCallback, useEffect, useState } from 'react'
import * as data from './data.ts'
import { CategorySettings } from './Categories.tsx'
import { Command } from './Download.tsx'
import { isOutdated, LATEST } from './health.ts'
import { LimitsSection } from './Limits.tsx'
import type { ActivityEntry, AdminActivityEntry, AdminHome, Child, Device, DeviceUser, Home, Offline } from './types.ts'
import { describeActivity, describeKind, fmtLongDay, fmtTime } from './usage.ts'

function useAsync<T>(fn: () => Promise<T>): { value: T | null; error: string | null; reload: () => void } {
  const [value, setValue] = useState<T | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [tick, setTick] = useState(0)
  useEffect(() => {
    fn().then(setValue, (e: unknown) => setError(e instanceof Error ? e.message : String(e)))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tick])
  return { value, error, reload: useCallback(() => setTick((t) => t + 1), []) }
}

function ShowToken({ token }: { token: string }) {
  return (
    <div className="token" role="status">
      <p><b>Install code ready.</b> It is shown only once, so copy it now. Follow the steps on the <a href="#/download">Install</a> page and run:</p>
      <Command text={`powershell -ExecutionPolicy Bypass -File .\\install.ps1 -Token ${token}`} what="install command" />
    </div>
  )
}

// ponytail: native switch where supported (Safari); a plain checkbox elsewhere, no polyfill.
const SWITCH: Record<string, string> = { switch: '' }

function Accounts({ deviceId }: { deviceId: string }) {
  const { value, error, reload } = useAsync<DeviceUser[]>(() => data.fetchDeviceUsers(deviceId))
  const toggle = (u: DeviceUser) => data.setSupervised(deviceId, u.sid, !u.supervised).then(reload)
  if (error) return <p role="alert">{error}</p>
  if (!value) return <p>Loading accounts…</p>
  if (value.length === 0) return <p className="muted">No accounts reported yet.</p>
  return (
    <table>
      <thead><tr><th scope="col">Windows account</th><th scope="col">Supervised</th></tr></thead>
      <tbody>
        {value.map((u) => (
          <tr key={u.sid}>
            <th scope="row">{u.win_user} {u.is_admin && <span className="badge">admin</span>}</th>
            <td>
              <label>
                <input type="checkbox" {...SWITCH} aria-label={`Supervised ${u.win_user}`} checked={u.supervised} onChange={() => toggle(u)} /> Supervised
              </label>
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}

function Version({ device }: { device: Device }) {
  if (!device.last_seen_at) return null // never reported: nothing to compare yet
  if (!isOutdated(device.agent_version)) return <p className="muted version">Service {device.agent_version}, up to date</p>
  return (
    <p className="update-note">
      Service {device.agent_version ?? 'older than 1.1.0'} is out of date; the latest is {LATEST}. To update, download the zip on the <a href="#/download">Install page</a>, make a new install code here, and run the install again on {device.name}.
    </p>
  )
}

function DeviceRow({ device, childName, onChange }: { device: Device; childName: string; onChange: () => void }) {
  const [token, setToken] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const run = (p: Promise<unknown>) => p.catch((e: unknown) => setError(e instanceof Error ? e.message : String(e)))
  const reset = () => run(data.resetDeviceToken(device.id).then(setToken))
  const remove = () => {
    if (confirm(`Revoke and delete ${device.name}?`)) run(data.deleteDevice(device.id).then(onChange))
  }
  return (
    <li className="panel device">
      <div className="device-head">
        <h3>{device.name} <span className="muted">for {childName}</span></h3>
        <div className="actions">
          <button className="btn btn-quiet" onClick={reset}>New install code</button>
          <button className="btn btn-danger" onClick={remove}>Remove laptop</button>
        </div>
      </div>
      <Version device={device} />
      {error && <p role="alert">{error}</p>}
      {token && <ShowToken token={token} />}
      <Accounts deviceId={device.id} />
    </li>
  )
}

function AddLaptop({ children, onAdded }: { children: Child[]; onAdded: () => void }) {
  const [childId, setChildId] = useState('')
  const [name, setName] = useState('')
  const [token, setToken] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const add = () =>
    data.createDevice(childId, name.trim()).then((t) => { setToken(t); setName(''); onAdded() }, (e: unknown) => setError(e instanceof Error ? e.message : String(e)))
  return (
    <section className="panel">
      <h2>Add a laptop</h2>
      <div className="row">
      <label>Child <select value={childId} onChange={(e) => setChildId(e.target.value)}>
        <option value="">Choose…</option>
        {children.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
      </select></label>{' '}
      <label>Laptop name <input value={name} onChange={(e) => setName(e.target.value)} /></label>{' '}
      <button className="btn" disabled={!childId || !name.trim()} onClick={add}>Add laptop</button>
      </div>
      {error && <p role="alert">{error}</p>}
      {token && <ShowToken token={token} />}
    </section>
  )
}

const AVATAR_PX = 256

/** Center-crops and shrinks a photo to a small square JPEG data URL (about 20 KB). */
async function toAvatar(file: File): Promise<string> {
  const img = await createImageBitmap(file).catch(() => { throw new Error('Could not read that photo. Use a JPEG or PNG.') })
  const side = Math.min(img.width, img.height)
  const canvas = document.createElement('canvas')
  canvas.width = canvas.height = AVATAR_PX
  canvas.getContext('2d')?.drawImage(img, (img.width - side) / 2, (img.height - side) / 2, side, side, 0, 0, AVATAR_PX, AVATAR_PX)
  img.close()
  return canvas.toDataURL('image/jpeg', 0.85)
}

function PhotoButtons({ child, run }: { child: Child; run: (p: Promise<unknown>) => void }) {
  const pick = (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (file) run(toAvatar(file).then((photo) => data.setChildPhoto(child.id, photo)))
  }
  return (
    <>
      <label className="btn btn-quiet file-btn">
        {child.photo ? 'Change photo' : 'Add photo'}
        <input className="sr-only" type="file" accept="image/*" onChange={pick} aria-label={`Photo of ${child.name}`} />
      </label>
      {child.photo
        ? <button className="btn btn-quiet" onClick={() => run(data.setChildPhoto(child.id, null))}>Remove photo</button>
        : <span aria-hidden="true" />}
    </>
  )
}

function ChildrenSection({ children, onChange }: { children: Child[]; onChange: () => void }) {
  const [name, setName] = useState('')
  const [color, setColor] = useState('#e0a03a')
  const [error, setError] = useState<string | null>(null)
  const run = (p: Promise<unknown>) => p.then(onChange, (e: unknown) => setError(e instanceof Error ? e.message : String(e)))
  const rename = (c: Child) => {
    const next = prompt('New name', c.name)
    if (next?.trim()) run(data.renameChild(c.id, next.trim()))
  }
  const remove = (c: Child) => {
    if (confirm(`Delete ${c.name} and all their data?`)) run(data.deleteChild(c.id))
  }
  return (
    <section className="panel">
      <h2>Children</h2>
      <ul className="kids">
        {children.map((c) => (
          <li key={c.id} style={{ '--kid': c.color ?? 'var(--harbor)' } as CSSProperties}>
            <Avatar child={c} size={44} /><span>{c.name}</span>
            <PhotoButtons child={c} run={run} />
            <button className="btn btn-quiet" onClick={() => rename(c)}>Rename</button>
            <button className="btn btn-danger" onClick={() => remove(c)}>Delete</button>
          </li>
        ))}
      </ul>
      <div className="row">
      <input aria-label="New child name" placeholder="Name" value={name} onChange={(e) => setName(e.target.value)} />{' '}
      <input type="color" aria-label="Color" value={color} onChange={(e) => setColor(e.target.value)} />{' '}
      <button className="btn" disabled={!name.trim()} onClick={() => run(data.addChild(name.trim(), color).then(() => setName('')))}>Add child</button>
      </div>
      {error && <p role="alert">{error}</p>}
    </section>
  )
}

const DEFAULT_OFFLINE: Offline = { enabled: false, weekday: { from: '21:30', to: '07:00' }, weekend: { from: '23:00', to: '08:00' } }

function Night({ label, value, onChange }: { label: string; value: Offline['weekday']; onChange: (v: Offline['weekday']) => void }) {
  return (
    <fieldset className="night">
      <legend>{label}</legend>
      <label>From <input type="time" required value={value.from} onChange={(e) => onChange({ ...value, from: e.target.value })} /></label>
      <label>Until <input type="time" required value={value.to} onChange={(e) => onChange({ ...value, to: e.target.value })} /></label>
    </fieldset>
  )
}

function OfflineForm({ child }: { child: Child }) {
  const [value, setValue] = useState<Offline>(child.offline ?? DEFAULT_OFFLINE)
  const [status, setStatus] = useState('')
  const save = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    setStatus('Saving…')
    data.setOffline(child.id, value).then(
      () => setStatus(value.enabled ? 'Saved. The laptop picks it up within 5 minutes.' : 'Saved. Offline time is off.'),
      (err: unknown) => setStatus(`Could not save: ${err instanceof Error ? err.message : String(err)}`),
    )
  }
  return (
    <form className="offline" onSubmit={save} style={{ '--kid': child.color ?? 'var(--harbor)' } as CSSProperties}>
      <h3><Avatar child={child} size={32} /> {child.name}</h3>
      <label className="switch-row"><input type="checkbox" {...SWITCH} checked={value.enabled} onChange={(e) => setValue({ ...value, enabled: e.target.checked })} />
        Turn the internet off at night</label>
      <fieldset className="nights" disabled={!value.enabled}>
        <Night label="Sunday to Thursday nights" value={value.weekday} onChange={(weekday) => setValue({ ...value, weekday })} />
        <Night label="Friday and Saturday nights" value={value.weekend} onChange={(weekend) => setValue({ ...value, weekend })} />
      </fieldset>
      <button className="btn" type="submit">Save</button> <span role="status">{status}</span>
    </form>
  )
}

function OfflineSection({ children }: { children: Child[] }) {
  if (children.length === 0) return null
  return (
    <section className="panel">
      <h2>Offline time</h2>
      <p className="muted">While a child is signed in to their laptop during these hours, the internet is off. Your own Windows account isn't affected.</p>
      {children.map((c) => <OfflineForm key={c.id} child={c} />)}
    </section>
  )
}

const errText = (e: unknown) => (e instanceof Error ? e.message : String(e))

function NewInvite({ link }: { link: string }) {
  return (
    <div className="token" role="status">
      <p><b>Invite link ready.</b> Send it to the other parent. It works once, for 7 days.</p>
      <Command text={link} what="invite link" />
    </div>
  )
}

function DeleteHome({ home }: { home: Home }) {
  const [typed, setTyped] = useState('')
  const [error, setError] = useState('')
  const go = () => data.deleteHome().then(() => location.reload(), (e: unknown) => setError(errText(e)))
  return (
    <details className="danger">
      <summary>Delete this home</summary>
      <p>This deletes every child, laptop, activity record, limit and category in {home.name}. Laptops stop reporting. It can't be undone.</p>
      <label>Type <b>{home.name}</b> to confirm <input value={typed} onChange={(e) => setTyped(e.target.value)} /></label>
      {error && <p role="alert">{error}</p>}
      <button className="btn btn-danger" disabled={typed !== home.name} onClick={() => void go()}>Delete home</button>
    </details>
  )
}

function Members() {
  const home = useAsync(data.fetchMyHome)
  const members = useAsync(data.listMembers)
  const invites = useAsync(data.listInvites)
  const [link, setLink] = useState('')
  const [error, setError] = useState('')
  const owner = home.value?.role === 'owner'
  const run = (p: Promise<unknown>) => { setError(''); p.then(() => { members.reload(); invites.reload() }, (e: unknown) => setError(errText(e))) }
  const invite = () => run(data.makeInvite().then((t) => setLink(data.inviteLink(t))))
  return (
    <section className="panel">
      <h2>Parents</h2>
      {(error || members.error) && <p role="alert">{error || members.error}</p>}
      <ul className="sort-list">
        {members.value?.map((m) => (
          <li key={m.user_id}>
            <span className="name">{m.name ?? m.email} <span className="muted">{m.email}</span>{m.role === 'owner' && <span className="badge">owner</span>}</span>
            {owner && m.role === 'parent' && <button className="btn btn-quiet" aria-label={`Remove ${m.name ?? m.email}`} onClick={() => run(data.removeParent(m.user_id))}>Remove</button>}
          </li>
        ))}
        {invites.value?.map((i) => (
          <li key={i.id}>
            <span className="name muted">Invite waiting, until {new Date(i.expires_at).toLocaleDateString('en-GB', { day: 'numeric', month: 'long' })}</span>
            {owner && <button className="btn btn-quiet" onClick={() => run(data.revokeInvite(i.id))}>Revoke</button>}
          </li>
        ))}
      </ul>
      <button className="btn" onClick={invite}>Invite a parent</button>
      {link && <NewInvite link={link} />}
      {owner && home.value && <DeleteHome home={home.value} />}
    </section>
  )
}

export function Settings() {
  const kids = useAsync<Child[]>(data.fetchChildren)
  const devs = useAsync<Device[]>(data.fetchDevices)
  const error = kids.error ?? devs.error
  if (error) return <p role="alert">Could not load data: {error}</p>
  if (!kids.value || !devs.value) return <p className="muted">Loading…</p>
  const reload = () => { kids.reload(); devs.reload() }
  const nameOf = (id: string) => kids.value?.find((c) => c.id === id)?.name ?? 'unassigned'
  return (
    <div className="page">
      <h1>Settings</h1>
      <Members />
      <ChildrenSection children={kids.value} onChange={reload} />
      <OfflineSection children={kids.value} />
      <LimitsSection children={kids.value} />
      <CategorySettings />
      <AddLaptop children={kids.value} onAdded={devs.reload} />
      <h2>Laptops</h2>
      {devs.value.length === 0 && <p className="muted">No laptops yet. Add one above, then follow the <a href="#/download">Install</a> steps.</p>}
      <ul className="devices">
        {devs.value.map((d) => <DeviceRow key={d.id} device={d} childName={nameOf(d.child_id)} onChange={devs.reload} />)}
      </ul>
    </div>
  )
}

const day = (d: string | null) => (d ? new Date(d).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' }) : 'never')

function AdminHomeCard({ h }: { h: AdminHome }) {
  return (
    <li className="panel">
      <h3>{h.name}</h3>
      <p className="muted">Created {day(h.created_at)} · {h.timezone} · {h.children} children · {h.open_invites} open invites</p>
      <ul>
        {h.members.map((m) => <li key={m.email}>{m.name ?? m.email} <span className="muted">{m.email}</span> <span className="badge">{m.role}</span></li>)}
      </ul>
      <ul>
        {h.devices.map((d) => <li key={d.name}>{d.name} <span className="muted">service {d.agent_version ?? 'unknown'}, last seen {day(d.last_seen_at)}</span></li>)}
      </ul>
    </li>
  )
}

/** Super admin: every home's accounts and laptops, read-only. Children's data is never sent here. */
export function AllHomes() {
  const view = useAsync(data.fetchAdminOverview)
  const [error, setError] = useState('')
  const flip = (open: boolean) => { setError(''); data.setSignupsOpen(open).then(view.reload, (e: unknown) => setError(errText(e))) }
  if (view.error) return <p role="alert">Could not load: {view.error}</p>
  if (!view.value) return <p className="muted">Loading…</p>
  return (
    <div className="page">
      <h1>All homes</h1>
      <p className="muted">Accounts and laptops only. Children's names, activity, limits and diagnostics stay private to each home.</p>
      <label className="row"><input type="checkbox" {...SWITCH} checked={view.value.signups_open} onChange={(e) => flip(e.target.checked)} /> Sign-ups open</label>
      {error && <p role="alert">{error}</p>}
      <p>{view.value.homes.length} homes</p>
      <ul className="admin-homes">{view.value.homes.map((h) => <AdminHomeCard key={h.id} h={h} />)}</ul>
      <AdminFeed />
    </div>
  )
}

/** Newest-first entries, a page at a time ("Show older" asks for entries before the last id). */
function usePaged<T extends { id: number }>(fetch: (before?: number) => Promise<T[]>) {
  const [items, setItems] = useState<T[] | null>(null)
  const [more, setMore] = useState(false)
  const [error, setError] = useState('')
  const load = useCallback((before?: number) => {
    fetch(before).then((page) => {
      setItems((old) => [...(before === undefined ? [] : old ?? []), ...page])
      setMore(page.length === data.ACTIVITY_PAGE)
    }, (e: unknown) => setError(errText(e)))
  }, [fetch])
  useEffect(() => load(), [load])
  const older = () => { if (items?.length) load(items[items.length - 1].id) }
  return { items, more, error, older }
}

/** Entries grouped by day in the home's time zone, keeping their order. */
function byDay<T extends { at: string }>(items: T[]): Array<[string, T[]]> {
  const groups = new Map<string, T[]>()
  for (const it of items) {
    const day = fmtLongDay(new Date(it.at))
    groups.set(day, [...(groups.get(day) ?? []), it])
  }
  return [...groups.entries()]
}

function DayList<T extends { id: number; at: string }>({ items, line, who }: { items: T[]; line: (it: T) => string; who?: (it: T) => string | null }) {
  return (
    <>
      {byDay(items).map(([day, rows]) => (
        <section key={day}>
          <h2>{day}</h2>
          <ul className="activity">
            {rows.map((it) => <li key={it.id}><time dateTime={it.at}>{fmtTime(it.at)}</time> <span>{line(it)}</span>{who?.(it) && <span className="muted">{who(it)}</span>}</li>)}
          </ul>
        </section>
      ))}
    </>
  )
}

/** The home's activity log: who changed what, and laptop milestones. */
export function Activity() {
  const log = usePaged<ActivityEntry>(data.fetchActivity)
  if (log.error) return <p role="alert">Could not load: {log.error}</p>
  if (!log.items) return <p className="muted">Loading…</p>
  return (
    <div className="page">
      <h1>Activity</h1>
      <p className="muted">Changes to your home, its settings and its laptops. What your children do is on their own pages.</p>
      {log.items.length === 0 && <p>Nothing here yet. Changes you make in Settings and Categories will show up here.</p>}
      <DayList items={log.items} line={describeActivity} who={(a) => a.actor_email} />
      {log.more && <button className="btn btn-quiet" onClick={log.older}>Show older</button>}
    </div>
  )
}

/** Super admin: recent activity across homes, without names of children, laptops, apps or sites. */
function AdminFeed() {
  const log = usePaged<AdminActivityEntry>(data.fetchAdminActivity)
  if (log.error) return <p role="alert">Could not load activity: {log.error}</p>
  if (!log.items) return null
  return (
    <section>
      <h2>Recent activity</h2>
      <DayList items={log.items} line={(a) => `${a.home ?? 'Child Monitor'}: ${describeKind(a.kind, a.actor_email ?? a.actor_name)}`} />
      {log.more && <button className="btn btn-quiet" onClick={log.older}>Show older</button>}
    </section>
  )
}
