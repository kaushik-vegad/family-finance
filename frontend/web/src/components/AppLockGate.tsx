import { Lock, Loader2, LogOut } from 'lucide-react'
import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { useAuth } from '../contexts/AuthContext'
import {
  MAX_PIN_ATTEMPTS,
  clearLeftAt,
  lastLeftAt,
  loadAppLockSettings,
  loadFailedAttempts,
  rememberLeftAt,
  saveFailedAttempts,
  shouldLock,
  verifyPin,
  type AppLockSettings,
} from '../lib/appLock'

export function triggerAppLockNow(): void {
  window.dispatchEvent(new CustomEvent('app-lock-now'))
}

export function AppLockGate({ children }: { children: ReactNode }) {
  const { user, signOut } = useAuth()
  const userId = user?.id ?? null

  const [settings, setSettings] = useState<AppLockSettings | null>(() =>
    userId ? loadAppLockSettings(userId) : null,
  )
  const [locked, setLocked] = useState(false)
  const [pinInput, setPinInput] = useState('')
  const [checking, setChecking] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [failed, setFailed] = useState(() => (userId ? loadFailedAttempts(userId) : 0))

  const reloadSettings = useCallback(() => {
    if (!userId) {
      setSettings(null)
      setLocked(false)
      return
    }
    const next = loadAppLockSettings(userId)
    setSettings(next)
    if (!next) {
      setLocked(false)
      setPinInput('')
      setError(null)
    }
  }, [userId])

  useEffect(() => {
    reloadSettings()
    if (userId) {
      setFailed(loadFailedAttempts(userId))
      const initial = loadAppLockSettings(userId)
      if (initial) {
        const leftAt = lastLeftAt()
        if (leftAt === null || shouldLock({ leftAtMs: leftAt, nowMs: Date.now(), timeoutMinutes: initial.timeoutMinutes })) {
          setLocked(true)
        }
      }
    }
  }, [userId, reloadSettings])

  useEffect(() => {
    const onChanged = () => reloadSettings()
    const onLockNow = () => {
      if (userId && loadAppLockSettings(userId)) {
        setLocked(true)
        setPinInput('')
        setError(null)
      }
    }
    window.addEventListener('app-lock-changed', onChanged)
    window.addEventListener('app-lock-now', onLockNow)
    return () => {
      window.removeEventListener('app-lock-changed', onChanged)
      window.removeEventListener('app-lock-now', onLockNow)
    }
  }, [userId, reloadSettings])

  useEffect(() => {
    if (!userId || !settings) return
    const handleVisibility = () => {
      if (document.visibilityState === 'hidden') {
        rememberLeftAt(Date.now())
      } else if (document.visibilityState === 'visible') {
        const left = lastLeftAt()
        if (shouldLock({ leftAtMs: left, nowMs: Date.now(), timeoutMinutes: settings.timeoutMinutes })) {
          setLocked(true)
          setPinInput('')
          setError(null)
        }
      }
    }
    const handlePageHide = () => rememberLeftAt(Date.now())
    document.addEventListener('visibilitychange', handleVisibility)
    window.addEventListener('pagehide', handlePageHide)
    return () => {
      document.removeEventListener('visibilitychange', handleVisibility)
      window.removeEventListener('pagehide', handlePageHide)
    }
  }, [userId, settings])

  const handleUnlock = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (!userId || !settings || checking) return
    const trimmed = pinInput.trim()
    if (trimmed.length < 4 || trimmed.length > 6) {
      setError('Enter your 4 to 6 digit PIN.')
      return
    }
    setChecking(true)
    setError(null)
    try {
      const ok = await verifyPin(settings, trimmed)
      if (ok) {
        saveFailedAttempts(userId, 0)
        setFailed(0)
        clearLeftAt()
        setPinInput('')
        setLocked(false)
        return
      }
      const nextFailed = failed + 1
      saveFailedAttempts(userId, nextFailed)
      setFailed(nextFailed)
      setPinInput('')
      if (nextFailed >= MAX_PIN_ATTEMPTS) {
        setError('Too many wrong attempts. Signing you out…')
        await signOut()
        return
      }
      const left = MAX_PIN_ATTEMPTS - nextFailed
      setError(`Wrong PIN. ${left} ${left === 1 ? 'try' : 'tries'} left.`)
    } finally {
      setChecking(false)
    }
  }

  if (!userId || !settings || !locked) {
    return <>{children}</>
  }

  return (
    <div className="fixed inset-0 z-[100] flex items-center justify-center bg-canvas px-4">
      <div className="card-surface w-full max-w-sm p-6 text-center shadow-xl">
        <div className="gradient-primary-deep mx-auto flex h-12 w-12 items-center justify-center rounded-2xl text-white shadow-sm">
          <Lock className="h-5 w-5" />
        </div>
        <h1 className="mt-4 text-lg font-semibold text-ink">App locked</h1>
        <p className="mt-1 text-xs text-ink-soft">
          Enter your {settings.pinLength}-digit PIN to continue.
        </p>

        <form onSubmit={(e) => void handleUnlock(e)} className="mt-5 space-y-3">
          <input
            type="password"
            inputMode="numeric"
            maxLength={6}
            autoFocus
            value={pinInput}
            onChange={(e) => {
              const digits = e.target.value.replace(/\D/g, '').slice(0, 6)
              setPinInput(digits)
              if (error) setError(null)
            }}
            placeholder="••••"
            aria-label="PIN"
            className="input-surface text-center text-2xl font-bold tracking-[0.4em]"
          />

          {error && <p className="text-xs font-medium text-negative">{error}</p>}

          <button
            type="submit"
            disabled={checking}
            className="btn-gradient inline-flex w-full items-center justify-center gap-2 rounded-full px-4 py-2.5 text-sm font-semibold disabled:opacity-60"
          >
            {checking && <Loader2 className="h-4 w-4 animate-spin" />}
            <span>Unlock</span>
          </button>
        </form>

        <button
          type="button"
          onClick={() => void signOut()}
          className="mt-4 inline-flex items-center gap-1.5 text-xs font-semibold text-ink-soft hover:text-negative"
        >
          <LogOut className="h-3.5 w-3.5" />
          <span>Sign out instead</span>
        </button>
      </div>
    </div>
  )
}
