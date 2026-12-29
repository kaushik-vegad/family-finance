import { AlertCircle, CheckCircle2, Loader2, ShieldAlert, Wallet } from 'lucide-react'
import { useState, type FormEvent, type ReactNode } from 'react'
import { useAuth } from '../contexts/AuthContext'
import { isSupabaseConfigured } from '../lib/supabase'

type AuthMode = 'sign-in' | 'sign-up'

export function AuthGate({ children }: { children: ReactNode }) {
  const { user, loading, signIn, signUp } = useAuth()
  const [mode, setMode] = useState<AuthMode>('sign-in')
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)

  if (!isSupabaseConfigured) {
    return (
      <div className="flex min-h-screen items-center justify-center px-4 py-10">
        <div className="card-surface w-full max-w-lg p-7 sm:p-8">
          <div className="mb-5 flex items-center gap-3">
            <div className="gradient-primary flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl text-white shadow-sm">
              <ShieldAlert className="h-5 w-5" />
            </div>
            <div>
              <h1 className="text-xl font-semibold text-ink">Connect Supabase to get started</h1>
              <p className="text-sm text-ink-soft">Local web setup required</p>
            </div>
          </div>

          <div className="rounded-2xl border border-amber-200 bg-amber-50/90 px-4 py-3.5 text-sm leading-relaxed text-amber-900">
            This app cannot sign you in yet because{' '}
            <code className="rounded bg-amber-100 px-1.5 py-0.5 text-xs font-semibold">
              VITE_SUPABASE_URL
            </code>{' '}
            and{' '}
            <code className="rounded bg-amber-100 px-1.5 py-0.5 text-xs font-semibold">
              VITE_SUPABASE_ANON_KEY
            </code>{' '}
            are missing.
          </div>

          <div className="mt-5 space-y-2.5 text-sm text-ink-soft">
            <p className="font-medium text-ink">To finish setup:</p>
            <ol className="list-decimal space-y-1.5 pl-5">
              <li>
                Copy <code className="rounded bg-canvas px-1.5 py-0.5 text-xs">.env.example</code>{' '}
                to <code className="rounded bg-canvas px-1.5 py-0.5 text-xs">.env.local</code> in{' '}
                <code className="rounded bg-canvas px-1.5 py-0.5 text-xs">frontend/web/</code>.
              </li>
              <li>Add your Supabase project URL and anon key.</li>
              <li>Restart the Vite dev server and refresh this page.</li>
            </ol>
          </div>
        </div>
      </div>
    )
  }

  if (loading) {
    return (
      <div className="flex min-h-screen items-center justify-center px-4">
        <div className="card-surface flex items-center gap-3 px-6 py-4 text-sm font-medium text-ink-soft">
          <Loader2 className="h-4 w-4 animate-spin text-violet-accent" />
          <span>Checking your session…</span>
        </div>
      </div>
    )
  }

  if (user) {
    return <>{children}</>
  }

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    setError(null)
    setNotice(null)

    const trimmedEmail = email.trim()
    if (!trimmedEmail || !password) {
      setError('Please enter both your email and password.')
      return
    }

    setSubmitting(true)
    if (mode === 'sign-in') {
      const result = await signIn(trimmedEmail, password)
      if (result.error) setError(result.error)
    } else {
      const result = await signUp(trimmedEmail, password)
      if (result.error) {
        setError(result.error)
      } else if (result.needsEmailConfirmation) {
        setNotice('Account created. Check your email to confirm your address before signing in.')
      }
    }
    setSubmitting(false)
  }

  const switchMode = (nextMode: AuthMode) => {
    setMode(nextMode)
    setError(null)
    setNotice(null)
  }

  return (
    <div className="flex min-h-screen items-center justify-center px-4 py-10">
      <div className="card-surface w-full max-w-md p-7 sm:p-8">
        <div className="mb-6 flex items-center gap-3">
          <div className="gradient-primary flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl text-white shadow-sm">
            <Wallet className="h-5 w-5" />
          </div>
          <div>
            <h1 className="text-xl font-semibold tracking-tight text-ink">Family Finance</h1>
            <p className="text-sm text-ink-soft">Personal and shared household money</p>
          </div>
        </div>

        <div className="mb-6 grid grid-cols-2 rounded-full border border-outline bg-canvas p-1">
          <button
            type="button"
            onClick={() => switchMode('sign-in')}
            className={`rounded-full px-3 py-2 text-sm font-semibold transition ${
              mode === 'sign-in'
                ? 'bg-white text-ink shadow-sm'
                : 'text-ink-soft hover:text-ink'
            }`}
          >
            Sign in
          </button>
          <button
            type="button"
            onClick={() => switchMode('sign-up')}
            className={`rounded-full px-3 py-2 text-sm font-semibold transition ${
              mode === 'sign-up'
                ? 'bg-white text-ink shadow-sm'
                : 'text-ink-soft hover:text-ink'
            }`}
          >
            Sign up
          </button>
        </div>

        <form onSubmit={handleSubmit} className="space-y-4">
          <div className="space-y-1.5">
            <label htmlFor="auth-email" className="block text-sm font-medium text-ink">
              Email
            </label>
            <input
              id="auth-email"
              type="email"
              autoComplete="email"
              required
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              placeholder="you@example.com"
              className="input-surface"
            />
          </div>

          <div className="space-y-1.5">
            <label htmlFor="auth-password" className="block text-sm font-medium text-ink">
              Password
            </label>
            <input
              id="auth-password"
              type="password"
              autoComplete={mode === 'sign-in' ? 'current-password' : 'new-password'}
              required
              minLength={mode === 'sign-up' ? 6 : undefined}
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              placeholder={mode === 'sign-in' ? 'Enter your password' : 'At least 6 characters'}
              className="input-surface"
            />
          </div>

          {error && (
            <div
              role="alert"
              className="flex items-start gap-2 rounded-2xl bg-red-50 px-3.5 py-3 text-sm font-medium text-negative"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{error}</span>
            </div>
          )}

          {notice && (
            <div className="flex items-start gap-2 rounded-2xl bg-emerald-50 px-3.5 py-3 text-sm font-medium text-positive">
              <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{notice}</span>
            </div>
          )}

          <button
            type="submit"
            disabled={submitting}
            className="btn-gradient flex w-full items-center justify-center gap-2 rounded-full px-5 py-3 text-sm font-semibold"
          >
            {submitting && <Loader2 className="h-4 w-4 animate-spin" />}
            <span>{mode === 'sign-in' ? 'Sign in' : 'Create account'}</span>
          </button>
        </form>
      </div>
    </div>
  )
}
