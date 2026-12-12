import react from '@vitejs/plugin-react'
import type { Plugin } from 'vite'
import { defineConfig } from 'vitest/config'

const SUPABASE = 'hyeslwlewvvjiyizoduf.supabase.co'

/** Content security policy for the built site only (dev needs inline scripts for hot reload). GitHub Pages can't
 *  send headers, so it goes in a meta tag, which can't carry frame-ancestors. */
export const CSP = [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self'",
  `connect-src 'self' https://${SUPABASE} wss://${SUPABASE}`,
  "img-src 'self' data:",
  "font-src 'self'",
  "object-src 'none'",
  "frame-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
].join('; ')

function securityMeta(): Plugin {
  return {
    name: 'security-meta',
    apply: 'build',
    transformIndexHtml: () => [
      { tag: 'meta', attrs: { 'http-equiv': 'Content-Security-Policy', content: CSP }, injectTo: 'head-prepend' },
      { tag: 'meta', attrs: { name: 'referrer', content: 'strict-origin-when-cross-origin' }, injectTo: 'head-prepend' },
    ],
  }
}

export default defineConfig({
  base: '/childMonitor/',
  plugins: [react(), securityMeta()],
  test: { environment: 'jsdom' },
})
