-- Tells everyone's app that a new version is ready. Run it in the Supabase SQL
-- Editor AFTER the new APK is where the link points.
--
-- version_code: the number after + in frontend/app/pubspec.yaml (0.2.13+15 -> 15).
-- Phones with a lower number show "Version 0.2.13 is ready" on Home.
-- The link is also put in invite messages.

insert into public.app_release (version_code, version_name, download_url, notes)
values (
  15,                                   -- change
  '0.2.13',                             -- change
  'https://drive.google.com/CHANGE-ME', -- change
  null                                  -- what is new, in a line; or null
)
on conflict (only_row) do update set
  version_code = excluded.version_code,
  version_name = excluded.version_name,
  download_url = excluded.download_url,
  notes = excluded.notes,
  updated_at = now()
returning version_code, version_name, download_url;
