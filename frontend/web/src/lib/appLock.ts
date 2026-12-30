/**
 * Web App Lock (PIN-only) matching frontend/app/lib/models/app_lock.dart and
 * frontend/app/lib/services/app_lock_service.dart.
 *
 * Only a salted SHA-256 hash (5000 rounds) is stored in localStorage — never
 * the PIN itself, and never synced to Supabase user_metadata.
 *
 * Note: Biometric / fingerprint unlock is mobile-only in Flutter and not
 * available in web app lock.
 */

export const MAX_PIN_ATTEMPTS = 5
export const LOCK_TIMEOUT_OPTIONS = [0, 1, 5, 15, 30] as const

const HASH_ROUNDS = 5000
const LEFT_AT_KEY = 'app_lock_left_at'
const OFF_SENTINEL = 'off'

export interface AppLockSettings {
  salt: string
  hash: string
  timeoutMinutes: number
  pinLength: number
}

function settingsKey(userId: string): string {
  return `app_lock.settings.${userId}`
}

function failedKey(userId: string): string {
  return `app_lock.failed.${userId}`
}

export function lockTimeoutLabel(minutes: number): string {
  if (minutes <= 0) return 'Every time I leave the tab'
  if (minutes === 1) return 'After 1 minute away'
  return `After ${minutes} minutes away`
}

export function isValidPin(pin: string): boolean {
  return /^[0-9]{4,6}$/.test(pin)
}

export function isWeakPin(pin: string): boolean {
  if (!pin) return true
  if (pin.split('').every((c) => c === pin[0])) return true
  const digits = pin.split('').map((c) => Number.parseInt(c, 10))
  let up = true
  let down = true
  for (let i = 1; i < digits.length; i++) {
    if (digits[i] !== digits[i - 1] + 1) up = false
    if (digits[i] !== digits[i - 1] - 1) down = false
  }
  return up || down
}

function toHex(bytes: Uint8Array): string {
  let out = ''
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0')
  }
  return out
}

export function generateSalt(): string {
  const bytes = new Uint8Array(16)
  crypto.getRandomValues(bytes)
  let binary = ''
  for (let i = 0; i < bytes.length; i++) {
    binary += String.fromCharCode(bytes[i])
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

export async function hashPin(pin: string, salt: string): Promise<string> {
  const encoder = new TextEncoder()
  const saltBytes = encoder.encode(salt)
  let digest = new Uint8Array(
    await crypto.subtle.digest('SHA-256', encoder.encode(`${salt}:${pin}`)),
  )
  for (let i = 0; i < HASH_ROUNDS; i++) {
    const combined = new Uint8Array(digest.length + saltBytes.length)
    combined.set(digest, 0)
    combined.set(saltBytes, digest.length)
    digest = new Uint8Array(await crypto.subtle.digest('SHA-256', combined))
  }
  return toHex(digest)
}

export async function createAppLockSettings(
  pin: string,
  timeoutMinutes: number,
): Promise<AppLockSettings> {
  const salt = generateSalt()
  const hash = await hashPin(pin, salt)
  const safeTimeout = LOCK_TIMEOUT_OPTIONS.includes(
    timeoutMinutes as (typeof LOCK_TIMEOUT_OPTIONS)[number],
  )
    ? timeoutMinutes
    : 5
  return {
    salt,
    hash,
    timeoutMinutes: safeTimeout,
    pinLength: pin.length,
  }
}

export async function verifyPin(
  settings: AppLockSettings,
  pin: string,
): Promise<boolean> {
  const computed = await hashPin(pin, settings.salt)
  return computed === settings.hash
}

export function loadAppLockSettings(userId: string): AppLockSettings | null {
  try {
    const raw = window.localStorage.getItem(settingsKey(userId))
    if (!raw || raw === OFF_SENTINEL) return null
    const parsed = JSON.parse(raw) as Partial<AppLockSettings>
    if (
      typeof parsed.salt !== 'string' ||
      !parsed.salt ||
      typeof parsed.hash !== 'string' ||
      !parsed.hash
    ) {
      return null
    }
    const timeout =
      typeof parsed.timeoutMinutes === 'number' &&
      LOCK_TIMEOUT_OPTIONS.includes(
        parsed.timeoutMinutes as (typeof LOCK_TIMEOUT_OPTIONS)[number],
      )
        ? parsed.timeoutMinutes
        : 5
    const pinLength =
      typeof parsed.pinLength === 'number' &&
      parsed.pinLength >= 4 &&
      parsed.pinLength <= 6
        ? parsed.pinLength
        : 4
    return {
      salt: parsed.salt,
      hash: parsed.hash,
      timeoutMinutes: timeout,
      pinLength,
    }
  } catch {
    return null
  }
}

export function saveAppLockSettings(
  userId: string,
  settings: AppLockSettings,
): void {
  try {
    window.localStorage.setItem(settingsKey(userId), JSON.stringify(settings))
    window.dispatchEvent(new CustomEvent('app-lock-changed'))
  } catch {
    // Ignore quota/privacy errors
  }
}

export function disableAppLock(userId: string): void {
  try {
    window.localStorage.setItem(settingsKey(userId), OFF_SENTINEL)
    window.localStorage.removeItem(failedKey(userId))
    window.localStorage.removeItem(LEFT_AT_KEY)
    window.dispatchEvent(new CustomEvent('app-lock-changed'))
  } catch {
    // Ignore storage errors
  }
}

export function loadFailedAttempts(userId: string): number {
  try {
    const raw = window.localStorage.getItem(failedKey(userId))
    const n = Number.parseInt(raw ?? '0', 10)
    return Number.isFinite(n) && n > 0 ? n : 0
  } catch {
    return 0
  }
}

export function saveFailedAttempts(userId: string, count: number): void {
  try {
    if (count <= 0) window.localStorage.removeItem(failedKey(userId))
    else window.localStorage.setItem(failedKey(userId), String(count))
  } catch {
    // Ignore storage errors
  }
}

export function rememberLeftAt(ms: number = Date.now()): void {
  try {
    window.localStorage.setItem(LEFT_AT_KEY, String(ms))
  } catch {
    // Ignore storage errors
  }
}

export function lastLeftAt(): number | null {
  try {
    const raw = window.localStorage.getItem(LEFT_AT_KEY)
    if (!raw) return null
    const ms = Number.parseInt(raw, 10)
    return Number.isFinite(ms) ? ms : null
  } catch {
    return null
  }
}

export function clearLeftAt(): void {
  try {
    window.localStorage.removeItem(LEFT_AT_KEY)
  } catch {
    // Ignore storage errors
  }
}

export function shouldLock(params: {
  leftAtMs: number | null
  nowMs: number
  timeoutMinutes: number
}): boolean {
  if (params.leftAtMs === null) return false
  if (params.timeoutMinutes <= 0) return true
  return params.nowMs - params.leftAtMs >= params.timeoutMinutes * 60_000
}
