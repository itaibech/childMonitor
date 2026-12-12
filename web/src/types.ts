export interface Child {
  id: string
  name: string
  color: string | null
  photo: string | null // small square JPEG as a data URL
  offline: Offline | null
}

/** Nightly offline time; a night belongs to the day it starts on, Friday and Saturday nights use `weekend`. */
export interface Offline {
  enabled: boolean
  weekday: { from: string; to: string }
  weekend: { from: string; to: string }
}

/** Daily limit on one app (lowercase exe) or a category; extra_minutes counts only on extra_on (today's extension). */
export interface TimeLimit {
  id: string
  child_id: string
  app: string | null
  category: string | null
  minutes: number
  extra_minutes: number
  extra_on: string | null
}

export interface Device {
  id: string
  child_id: string
  name: string
  created_at: string
  last_seen_at: string | null
  agent_version: string | null
}

export interface AppSession {
  id: string
  device_id: string
  win_user: string
  process: string
  title: string
  started_at: string
  ended_at: string
}

export interface WebSession {
  id: string
  device_id: string
  win_user: string
  browser: string
  url: string
  domain: string | null // null when the URL has no host (file://, about:blank)
  title: string
  started_at: string
  ended_at: string
}

export interface DeviceEvent {
  id: string
  device_id: string
  win_user: string
  kind: string
  detail: Record<string, unknown> | null
  at: string
}

export interface DeviceUser {
  device_id: string
  sid: string
  win_user: string
  is_admin: boolean
  supervised: boolean
  first_seen_at: string
}

export interface Home {
  id: string
  name: string
  timezone: string
  role: 'owner' | 'parent'
}

export interface Member {
  user_id: string
  role: 'owner' | 'parent'
  name: string | null
  email: string
  joined_at: string
}

export interface Invite {
  id: string
  expires_at: string
}

/** Super admin overview: accounts and laptops only, never children's data. */
export interface AdminHome {
  id: string
  name: string
  created_at: string
  timezone: string
  children: number
  open_invites: number
  members: { name: string | null; email: string; role: 'owner' | 'parent' }[]
  devices: { name: string; agent_version: string | null; last_seen_at: string | null }[]
}

/** One entry in a home's activity log (who changed what; never what children do). */
export interface ActivityEntry {
  id: number
  at: string
  actor: string | null // null: a laptop
  actor_name: string | null // profile name at the time; its owner can change it
  actor_email: string | null // the account email: what identifies the actor
  kind: string
  subject: string | null
  detail: Record<string, unknown> | null
}

/** The operator's view of an entry: no subject or details. */
export interface AdminActivityEntry {
  id: number
  at: string
  home: string | null
  actor_name: string | null
  actor_email: string | null
  kind: string
}
