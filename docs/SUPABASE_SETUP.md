# Supabase and Brevo setup

RideSense uses Supabase Auth for email/password accounts and PostgreSQL for participant
profiles, private crowd reports, report results, and shared road hazards. Brevo sends
Supabase Auth's confirmation and password-recovery emails through custom SMTP.
BLE capture, rides, sensor readings, camera files, and exports retain the existing
local Drift/SQLite and filesystem storage. Groq remains the optional feedback evaluator.
There was no active cloud-file upload implementation to migrate.

## 1. Create the database

Apply `supabase/migrations/202611290001_initial.sql` once in a new Supabase project's
SQL Editor, or use the CLI:

```sh
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase db push --remote
```

The migration enables row-level security and restricts direct grants. Profiles and
reports are private to their owner. Shared events can be read by signed-in users,
but only the server function can create or verify them. Contributor identities are
not readable by mobile clients. No service-role key is required in the app.

`submit_crowd_report` validates and processes a report in one transaction. Retries
with the identical report key and payload are idempotent; edits are rejected.
Migration `202611300002_private_crowd_verification.sql` replaces the original
threshold: one contributor creates a private `candidate`; two different signed-in
accounts create `verified`. RLS hides candidates even from direct REST reads.
Reports must have the same event type and lie within 25 metres. When both headings
are known, a difference over 60 degrees prevents matching. GPS accuracy must be
15 metres or better. This is approximate clustering, not lane-level map matching.
There is an application limit of 60 submissions per account per hour.
The nearby feed returns at most 200 hazards within 10 km, observed in the last
30 days. Map panning updates the query area. An app-wide service retries the durable
outbox every 20 seconds and on resume, refreshes all owned submission statuses,
and caches verified nearby hazards for voice warnings and phone-camera triggering.
The cache expires after one hour offline; native camera planning also enforces expiry.
Retries resume on reopening the app after a process stop; no uploads run after force-stop.

In All events, enable automatic sharing for new rider-confirmed detections, submit
older reviewed events explicitly, or use **Mark a road event here** for missed
detections. A standalone recorded/photo event can be explicitly confirmed and shared
when a precise ride GPS fix exists near its timestamp. Photos are optional under separate explicit consent. Migration
`202611300003_consented_photo_evidence.sql` creates the private
`community-evidence` bucket. Explicit submissions ask whether to include up to
eight linked photos; automatic sharing has a separate photo switch, off by default.
Only photos declared by a consented report can be uploaded. Other riders can read
them only while the hazard is verified. Downloads use signed URLs lasting 60
seconds, so previously issued links can remain usable briefly after withdrawal.
Turning off photo sharing affects future reports, not already consented queued
reports. Withdraw a contribution to revoke new community access to its photos.

Use **Withdraw** to retract a contribution (requests persist offline), or long-press
a shared event to report it absent from a precise current location within 50 metres.
Two independent absence reports hide it. Local deletion and cloud withdrawal are
separate actions and the delete dialog explains this. GPS edits invalidate the old
accuracy measurement so edited locations cannot inherit a misleading precision value.

“Independent” means different authenticated accounts, not verified human identities.
Client-reported coordinates cannot prove physical presence; account abuse and real
world detection accuracy still require operational monitoring.

## 2. Configure hosted authentication

In Supabase Authentication settings:

- Enable Email with email/password sign-up and **Confirm email**.
- Set minimum password length to at least 8.
- Disable Phone authentication.
- Add the exact redirect URL `io.ridesense.app://auth-callback` to URL Configuration.
- Set Site URL to your eventual web landing page; mobile calls explicitly supply
  the callback URL above.

The Android intent filter and iOS URL scheme are already included. Use the standard
Supabase confirmation and recovery templates with `{{ .ConfirmationURL }}`. Open
links on the device that requested them for the PKCE flow. Expired/used links need
a new confirmation or recovery email.

The app supports sign-up, confirmation resend, sign-in, session restoration,
password recovery, changing a password, and sign-out. After confirming an account,
the rider completes the participant profile. Passwords never enter profile tables.
A build without Supabase configuration shows a setup message instead of bypassing
authentication. `supabase/config.toml` describes local settings; `db push` does not
apply hosted Auth or SMTP settings, so configure those in the dashboard.

## 3. Configure Brevo SMTP in Supabase

Authenticate your sender/domain in Brevo. In Supabase Authentication's SMTP settings,
enable custom SMTP and enter:

| Field | Value |
| --- | --- |
| Host | `smtp-relay.brevo.com` |
| Port | `587` |
| Username | The SMTP login shown in Brevo's SMTP & API page |
| Password | Brevo **SMTP key** |
| Sender email | Your verified Brevo sender address |
| Sender name | `RideSense` (or your chosen name) |

The SMTP login can differ from your account email. Use the SMTP key, not a Brevo API
key. SMTP credentials are server configuration only; never place them in Dart,
`.env` mobile defines, or a committed file. Review Auth email rate limits for your
pilot before inviting riders.

References: [Supabase custom SMTP](https://supabase.com/docs/guides/auth/auth-smtp),
[Brevo's Supabase integration](https://developers.brevo.com/docs/supabase-smtp-integration),
[Supabase mobile callbacks](https://supabase.com/docs/guides/auth/native-mobile-deep-linking).

## 4. Configure and build the app

Copy `.env.example` to `.env`, then fill in:

```dotenv
SUPABASE_URL=https://YOUR_PROJECT_REF.supabase.co
SUPABASE_ANON_KEY=YOUR_PUBLISHABLE_OR_ANON_KEY
```

The historical name `SUPABASE_ANON_KEY` accepts a public publishable key too. Do not
use the secret or service-role key. These two values are intentionally public app
configuration; database authorization is enforced through the user's JWT and RLS.

With Flutter installed and compatible with the Dart SDK constraint in `pubspec.yaml`:

```sh
flutter pub get
# Regenerates pubspec.lock and platform plugin registrants for the new dependency.
flutter analyze
flutter test
./tool/run.sh
./tool/run.sh build apk
```

The dependency lockfile and platform plugin registrations have been regenerated
with Flutter 3.50.1 / Dart 3.14.0, with no remaining Firebase dependencies. Existing APKs are historical builds and must
be rebuilt. Existing backend accounts/data are not imported by this migration.
Riders create new email accounts. Old local crowd reports keep their original owner
IDs and are not silently reassigned to a new Supabase account. Existing local ride
recordings and exports remain available after sign-in.

## 5. Validation

Database integration tests run against actual PostgreSQL compiled to WebAssembly,
with minimal stand-ins for Supabase's `auth.users`, `auth.uid()` and `auth.jwt()`:

```sh
npm install --prefix /tmp/ryde-db-test @electric-sql/pglite
PGLITE_MODULE=/tmp/ryde-db-test/node_modules/@electric-sql/pglite/dist/index.js \
  node --test supabase/tests/backend.test.mjs
```

Covered: schema application, own-profile insertion, cross-user isolation, denied
anonymous access and direct hazard writes, immutable retries, GPS/consent/time/
confidence validation, same-driver deduplication, three-driver verification, and
nearby filtering. These tests passed during implementation. Android XML and iOS
plist parsing, shell syntax, and diff whitespace checks also passed. A pre-existing
broken relative import in the pre-alert engine was corrected.

### Recheck completed — 30 November 2026

- Supabase migration history matches local `202611290001`; hosted database lint
  reported no schema errors, and declared Auth settings have no drift.
- `tool/check_supabase_integration.py --run-live` passed against the deployed
  project with three disposable accounts. It exercised password sign-in, wrong
  passwords, token refresh, profile creation, cross-account privacy, report uploads,
  immutable retries, nearby retrieval, and candidate/corroborated/verified states.
  All temporary accounts and data were removed and cleanup independently checked.
  This test deliberately sends no email. It requires an authenticated admin CLI;
  credentials stay in process memory and are never printed or embedded in the app.
- Flutter 3.50.1 / Dart 3.14.0 dependency resolution succeeded. The full Flutter
  suite passed: **306 tests**, including 22 focused auth/repository/startup checks.
- Static analysis of `lib` and `test` found no errors or warnings. Informational
  deprecations remain for the newer SDK's `package:flutter/material.dart` API.
- Fixed recovery of the hazard feed after network errors, retrying a profile insert
  whose success response was lost, and capturing startup password-recovery intent.
- Phone verification tests exercise E.164 validation, resend cooldown, the actual
  Supabase `phone_change` request, and preservation of the email account's UUID.

Native APK/iOS builds and physical-device tests remain pending: Android SDK and
Xcode are not installed on this host. Live confirmation/recovery email delivery,
cold-start links, and real SMS delivery have not been tested. The phone feature
remains gated off until a delivery provider and phone confirmations are configured.

## Live deployment — 29 November 2026

- Linked project: `pwvrppjexwxxmdyjkdxt` (RydeSense).
- Project URL and public key are configured in the ignored mobile `.env` file.
- Migration `202611290001_initial.sql` applied successfully; all five tables have RLS enabled.
- Hosted email/password authentication enabled, confirmation required, phone disabled,
  minimum password length 8, and mobile callback URL allowlisted.
- Brevo custom SMTP configured on port 587, with the user-confirmed sender
  `RideSense <rashiyaom@gmail.com>`. SMTP credentials are stored in Supabase Auth,
  not in the mobile app or repository.
- SMTP STARTTLS authentication passed without sending an email. The public Auth
  settings endpoint accepted the app's public key. Anonymous requests to profiles
  and shared hazards were denied (HTTP 401).

Still pending: native builds/device checks and real confirmation/recovery email
delivery. No test email has been sent.


## Optional phone verification after email login

The app now includes an Account settings phone-verification screen, gated by
`SUPABASE_PHONE_VERIFICATION_ENABLED` (false by default). It updates the current
Supabase Auth user with a phone number, then verifies the `phone_change` OTP.
It does not create a second account or change the user's UUID. Confirmed phone
state comes from Supabase Auth, not client-writable profile metadata. No SQL
migration is needed because Supabase Auth owns these fields.

To activate real SMS:

1. Connect an SMS provider in Supabase Auth (for example Twilio).
2. Enable the phone provider and **phone confirmations**. Never enable this UI
   against a project that auto-confirms phone numbers.
3. Keep email confirmation enabled and the email login UI unchanged.
4. Set `SUPABASE_PHONE_VERIFICATION_ENABLED=true` in the mobile `.env` and rebuild.
5. Verify a real phone, a wrong/expired code, resend cooldown, and an already-used
   number. Confirm the user's UUID and owned profile/reports remain unchanged.

Hosted phone authentication remains disabled until a provider is configured.
SMS delivery is not included in Brevo's email SMTP service. Supabase supports
Twilio, Vonage, MessageBird, and community-supported Textlocal; delivery costs
and availability depend on the destination country and provider.

For free development tests, use Supabase's `auth.sms.test_otp` configuration in
an isolated local/test project. Fixed test codes simulate verification without
sending SMS; do not configure these on production accounts. Twilio's limited
trial can test real delivery to eligible verified recipients, but is not a
permanent free production SMS plan. This feature is phone ownership verification,
not Supabase's separately billed advanced phone MFA.

Sources: [Phone login providers](https://supabase.com/docs/guides/auth/phone-login),
[test OTP configuration](https://supabase.com/docs/guides/local-development/cli/config#authsmstest_otp),
[Twilio trial limits](https://www.twilio.com/docs/usage/trials).

For the requested India (+91) audience, MSG91 can also be connected through a
[Supabase Send SMS Hook](https://supabase.com/docs/guides/auth/auth-hooks/send-sms-hook).
Provider signup, sender/template setup, pricing, and destination support must be
confirmed with the chosen provider. No provider account or paid SMS plan has been
created by this implementation.


## Crowdsourcing recheck — 30 November 2026

The two-contributor migration was applied to the linked project and remote SQL lint
reported no errors. Hosted tests with three disposable accounts verified candidate
privacy, publication at two accounts, current status for the original contributor,
idempotent retries, and hiding a hazard when withdrawals remove its quorum. Test
accounts and generated data were deleted afterward; no email or photos were sent.

Local coverage includes database RLS and matching, report limits, direction checks,
withdrawal and absence votes, verified-only cache integration, cache expiry, network
retry and live status refresh. Physical Android multi-rider road testing remains
necessary for GPS matching, notification timing, and actual camera performance.


Final local validation: 318 Flutter tests passed; Dart analysis reported no errors
or warnings (existing Material deprecation notices remain). Native camera source
compiled and 15 planner assertions passed. Both crowdsourcing migrations are deployed.
