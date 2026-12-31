import './lib/install.ts'
import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import '@fontsource-variable/inter'
import '@fontsource/jetbrains-mono/400.css'
import '@fontsource/jetbrains-mono/500.css'
import '@fontsource/jetbrains-mono/600.css'
import './index.css'
import App from './App.tsx'
import { initTheme } from './lib/theme.ts'
import { cleanReloadParam, reloadForNewVersion, startUpdateWatcher } from './lib/reload.ts'

cleanReloadParam()
initTheme()
startUpdateWatcher()

// A file from an older deploy failed to load: reload once to get the new version.
window.addEventListener('vite:preloadError', (event) => {
  if (reloadForNewVersion()) event.preventDefault()
})

// Offline support for the installed app (production builds only).
if (import.meta.env.PROD && 'serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    // Files fetched before the worker took control are not cached yet: fetch them again for it.
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      const urls = [window.location.pathname, ...performance.getEntriesByType('resource').map((e) => e.name)]
      for (const url of urls) {
        if (new URL(url, window.location.href).origin === window.location.origin) {
          void fetch(url).catch(() => {})
        }
      }
    }, { once: true })
    void navigator.serviceWorker.register('./sw.js').catch(() => {})
  })
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
