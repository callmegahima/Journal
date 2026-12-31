/**
 * "Install app" support. Chrome offers installation through an event that can fire before React
 * starts, so it is caught here (imported first by main.tsx) and kept until the button is used.
 */
interface InstallPromptEvent extends Event {
  prompt: () => Promise<void>
}

let saved: InstallPromptEvent | null = null

window.addEventListener('beforeinstallprompt', (event) => {
  event.preventDefault()
  saved = event as InstallPromptEvent
})
window.addEventListener('appinstalled', () => {
  saved = null
})

/** True when the journal is already open as an installed app. */
export function isInstalledApp(): boolean {
  return window.matchMedia('(display-mode: standalone)').matches
}

/** Open the browser's install dialog. False when the browser has not offered one. */
export async function promptInstall(): Promise<boolean> {
  const event = saved
  if (!event) return false
  saved = null // The browser allows each event to be used once.
  await event.prompt()
  return true
}

/** True inside the Android (APK) build. */
export const isAndroidApp = 'Capacitor' in window
