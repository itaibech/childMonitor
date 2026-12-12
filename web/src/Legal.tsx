import type { ReactNode } from 'react'

const UPDATED = '12 December 2026'
const REPO = 'https://github.com/itaibech/childMonitor'

function LegalPage({ title, children }: { title: string; children: ReactNode }) {
  return (
    <main className="shell legal">
      <p><a href="#/">Back to Child Monitor</a></p>
      <h1>{title}</h1>
      <p className="muted">Last updated {UPDATED}</p>
      {children}
    </main>
  )
}

function Collected() {
  return (
    <>
      <h2>What the laptop sends</h2>
      <ul>
        <li>Which apps are used and when: the program's name, its full path on the laptop (which often includes the Windows account name) and its window title.</li>
        <li>Which websites are visited in Chrome and Edge and when: the address and page title.</li>
        <li>The laptop's Windows account names and whether each is an administrator, and events such as a blocked browser or a time limit reached.</li>
        <li>The Child Monitor version it runs.</li>
      </ul>
      <p>It doesn't record keystrokes, the screen, messages, the camera or the microphone.</p>
      <h2>What parents add</h2>
      <p>Your children's names and photos, laptop names, schedules, time limits and categories.</p>
      <h2>What we keep about parents</h2>
      <p>Your Google name and email address, the home you belong to, and the changes you make, shown on the Activity page. Diagnostics reports are kept only if you send them.</p>
    </>
  )
}

function Access() {
  return (
    <>
      <h2>Who can see it</h2>
      <p>Only the parents in your home. Each home is kept apart by the database itself.</p>
      <p>The person who runs Child Monitor has an operator page that shows each home's name, its parents' names and emails, its laptops' names and versions, and what kind of change was made and when. It doesn't show children's names, apps, sites, schedules or limits. As the database's administrator, the operator could technically read any data, but doesn't look at a home's data unless its parents ask for help.</p>
      <p>Nothing is sold, shared with advertisers or used for ads. There are no analytics or tracking scripts.</p>
      <h2>Where it's stored</h2>
      <p>In a Supabase database. The website is served by GitHub Pages. Your sign-in is kept in this browser's storage; there are no other cookies.</p>
    </>
  )
}

function Keeping() {
  return (
    <>
      <h2>How long</h2>
      <ul>
        <li>App and website activity: kept for 90 days, then deleted.</li>
        <li>The Activity page: 180 days.</li>
        <li>Diagnostics reports: the newest 20 per home.</li>
      </ul>
      <h2>Deleting everything</h2>
      <p>The home's owner can delete the home in Settings. That deletes its children, laptops, activity, limits, categories and reports at once. To remove the client from a laptop, run <code>uninstall.ps1</code> as an administrator.</p>
      <p>A few things stay afterwards: a note that the home was deleted, with its name and who deleted it (kept 180 days, seen only by the operator), and your sign-in record (your Google name and email). To have your sign-in record removed, ask on GitHub. The hosting services keep their own short request logs, which include IP addresses.</p>
      <h2>Questions</h2>
      <p>Open an issue on <a href={REPO}>GitHub</a>. To report a security problem privately, see the <a href={`${REPO}/security`}>security policy</a>.</p>
    </>
  )
}

export function Privacy() {
  return (
    <LegalPage title="Privacy">
      <p className="lede">Child Monitor shows parents how their children use the family laptops. This page says what it collects, who sees it and how to delete it.</p>
      <Collected />
      <Access />
      <Keeping />
    </LegalPage>
  )
}

export function Terms() {
  return (
    <LegalPage title="Terms of use">
      <p className="lede">Child Monitor is free. By using it you agree to the following.</p>
      <h2>Your laptops, your responsibility</h2>
      <ul>
        <li>Install it only on laptops you own or are responsible for, to watch over children in your care.</li>
        <li>Tell your children the laptop is monitored, and follow the law where you live. Don't use it to watch adults without their consent.</li>
        <li>Keep each laptop's install code private. Anyone with it can send activity as that laptop.</li>
      </ul>
      <h2>What it can't promise</h2>
      <ul>
        <li>Blocking and time limits make things harder, not impossible. A determined child can find a way around them.</li>
        <li>Child Monitor is provided as is, without warranty of any kind. It may change or stop, and data may be lost.</li>
      </ul>
      <h2>Fair use</h2>
      <p>Homes that abuse the service, for example by flooding it with data or trying to reach other homes, may be removed.</p>
      <p>See also the <a href="#/privacy">privacy page</a>. The code is open source under the <a href={`${REPO}/blob/main/LICENSE`}>MIT license</a>.</p>
    </LegalPage>
  )
}

export function LegalLinks() {
  return (
    <nav className="legal-links" aria-label="Legal">
      <a href="#/terms">Terms</a>
      <a href="#/privacy">Privacy</a>
    </nav>
  )
}
