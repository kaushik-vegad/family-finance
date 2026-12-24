# Releasing Family Finance (free setup)

Web goes to **Cloudflare Pages**, Android is a **signed APK** you share with
family. Supabase stays as it is. Nothing here costs money.

Never put the Supabase **secret / service-role** key in the app or in GitHub
secrets for the app. Only the **publishable** key is used.

## 0. Keys file (once, on the machine that builds)

Create `~/.ff_env` (outside the repo):

```
SUPABASE_URL=https://YOUR-PROJECT.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
```

## 1. Android project (once)

The repo has no Android project yet. In `frontend/app`:

```
flutter create --platforms=android --project-name family_finance --org app.familyfinance .
git status        # review: only android/ (and maybe .metadata) should be new
```

The app id becomes `app.familyfinance.family_finance`. **Choose it now**: it
cannot change later without everyone reinstalling. Commit `android/` and push
it, then ask Claude to finish the Android setup (signing, app name, icon,
INTERNET permission, which a release build needs).

## 2. Signing key (once)

```
keytool -genkey -v -keystore ~/upload-keystore.jks -keyalg RSA -keysize 2048 \
  -validity 10000 -alias upload
```

- Keep `upload-keystore.jks` and its passwords somewhere safe and **back them
  up**. If you lose it you cannot update the app; everyone must uninstall and
  reinstall (and local data on the phone is lost).
- Never commit it. `*.jks` and `key.properties` are already ignored.

For a local build, create `frontend/app/android/key.properties`:

```
storePassword=...
keyPassword=...
keyAlias=upload
storeFile=/home/YOU/upload-keystore.jks
```

## 3. Build locally

```
bash tools/build_release.sh web    # frontend/app/build/web
bash tools/build_release.sh apk    # frontend/app/build/app/outputs/flutter-apk/app-release.apk
```

Test the release build on a real phone and in a browser before sharing. It is
much faster than the debug build.

## 4. Web on Cloudflare Pages

1. Create a free Cloudflare account. Workers & Pages > Create > Pages >
   **Upload assets**. Name the project `family-finance`. Upload the
   `build/web` folder once (drag and drop). You get
   `https://family-finance.pages.dev`.
2. Later updates: either upload `build/web` again, or use the **Deploy web**
   workflow (needs the secrets below).
3. In Supabase: Authentication > URL Configuration. Set **Site URL** to your
   `pages.dev` address and add it to **Redirect URLs**.

## Tell family about a new version

1. Raise the version in `frontend/app/pubspec.yaml`. The number after `+` must
   go up, and the APK must be signed with the same key.
2. Build the APK and put it where the link points (a Google Drive file shared
   with "Anyone with the link", for example).
3. Run `tools/announce_release.sql` in the Supabase SQL Editor with the new
   numbers and link. Older versions then show "Version ... is ready" on Home,
   and invite messages carry the link.

## Invite emails (once)

1. Supabase > Edge Functions > Secrets: add `INVITE_SMTP_USER` (the Gmail
   address) and `INVITE_SMTP_PASSWORD` (a Google app password).
2. Supabase > Edge Functions > Deploy a new function > Via Editor. Name it
   `send-invite`, paste `supabase/functions/send-invite/index.ts`, deploy. Leave
   JWT verification on.

If an email does not arrive, look at the function's logs: `EAUTH` means the app
password is wrong. The invite itself works without the email.

## 5. GitHub secrets (only for the workflows)

Settings > Secrets and variables > Actions:

| Secret | Used by |
|---|---|
| `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` | all workflows |
| `CLOUDFLARE_API_TOKEN` (permission: Cloudflare Pages Edit), `CLOUDFLARE_ACCOUNT_ID` | Deploy web |
| `ANDROID_KEYSTORE_BASE64` (`base64 -w0 ~/upload-keystore.jks`), `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` | Build Android |

On a **private** repository the free GitHub Actions allowance is limited, so
build locally when you can and use the workflows for the occasional release.

## 6. Keep Supabase from pausing

Free projects pause after a week of little activity. The **Keep Supabase
awake** workflow sends one small request on Mondays and Thursdays. GitHub
turns off scheduled workflows after 60 days without repository activity;
re-enable it under Actions if that happens. Using the app also counts.

## 7. Backups (free Supabase has none)

Take a dump monthly and keep it on your own drive. Get the connection string
from Supabase > Connect (use the session pooler string) and never commit it:

```
pg_dump "$DATABASE_URL" --no-owner --format=custom --file=ff-$(date +%F).dump
```

Restore into a scratch database first to check it works.

## 8. Before sharing with family

- Run QA on the release build (balances after imports, loans, EMIs,
  investments, reversals, owner / member / viewer permissions).
- Set a PIN under Settings > App lock.
- Check the git history for secrets, then make the repository private.
- Run `supabase migration repair` for migrations applied by hand.
