# Barberz

Barberz is a mobile-friendly barber shop booking and live queue app.

## App links

- **Customer booking and queue:** https://ahmiiraj123.github.io/Barberz/
- **Admin dashboard:** https://ahmiiraj123.github.io/Barberz/admin.html
- **Chair control (call/start/complete customers):** https://ahmiiraj123.github.io/Barberz/chairs.html

The customer page does not show admin navigation or admin controls. Shop management is presented on `admin.html`; the focused chair-floor workflow is on `chairs.html`. Both require an authenticated, authorised admin account.

## Stack

- Static HTML/CSS/JavaScript hosted on GitHub Pages.
- Supabase Postgres for shared shop, chair, service and appointment data.
- Supabase Auth for administrator access.
- Row Level Security on database tables.
- Server-side booking function assigns shop-wide ticket numbers and validates service prices.

## Features

- Dedicated admin page and customer-only home page.
- Admin sign-in and first-owner setup.
- Add and edit chair numbers, barber names and availability.
- Chair states: idle, busy and unavailable.
- Open or close customer bookings.
- Manage service names, prices and durations.
- Create customer bookings from the public view and admin workspace.
- Shop-wide ticket numbers; a ticket for a chosen barber stays in that barber's queue.
- Dedicated chair control to call next, start, complete and cancel tickets.
- Admin can edit any active booking and add/remove services.
- Customers can retrieve bookings using ticket number plus booking phone, edit services/barber or cancel while waiting/called.
- View/print bills without demo/payment disclaimer text.
- Customer queue, chair availability, ticket lookup and estimated waiting time.
- In-app alert when a waiting ticket is called while the customer page remains open.
- Supabase Realtime subscriptions with a 4–5 second polling fallback.

## Supabase project

- Project ref: `rbaavcndlqzlykjpvgut`
- Region: `eu-west-1`
- URL: `https://rbaavcndlqzlykjpvgut.supabase.co`
- Tables: `shops`, `shop_members`, `chairs`, `services`, `shop_ticket_counters`, `appointments`.
- Public queue view: `public_queue`.
- Booking function: `create_public_booking`.
- Customer booking functions: `customer_booking_details`, `update_public_booking`, `cancel_public_booking`.
- First-owner claim function: `claim_first_admin`.
- Schema export: `supabase/schema.sql`.

The browser contains only the Supabase publishable key. Never commit a service-role key to this repository.

## First admin setup

1. Open the admin page: https://ahmiiraj123.github.io/Barberz/admin.html
2. Choose **Create first admin account** and use an email address you control and a strong password.
3. If email verification is enabled, verify the email, then sign in.
4. The first authenticated account claims owner access. Once an owner exists, later accounts cannot claim ownership automatically.

Keep the first-owner setup private until you have claimed the shop. Database permissions restrict admin mutations to authenticated shop members.

## Current limitations

- This is an MVP and has not had a formal security audit.
- Queue estimates are approximate and depend on actual service duration.
- Customer alerts are in-app only; no SMS, WhatsApp or push notifications are connected.
- Bills can be viewed/printed, but no payment provider is connected.
- Staff role permissions and invitations are not yet exposed in the UI.
- Bookings join the live queue; a full date/time appointment calendar is not implemented.
- Waiting-time estimates can change based on actual service duration.


## WhatsApp booking verification

The customer booking modal (including rebooking from Profile) and QR walk-in check-in use `whatsapp-otp.js`. The original booking RPCs, queue, push and loyalty flows remain unchanged. If verification is unavailable, bookings continue without it.

Supabase Edge Function: `whatsapp-otp` (public guest entry point, deployed with JWT verification off; the record action checks booking ownership through the existing active-booking RPC). Use the Barberz project's **Edge Functions → Secrets** to add:
- `OPENWA_URL`
- `OPENWA_API_KEY_BARBERZ`

Use the HTTPS base URL of your Render gateway (without the API path) and the API key for the `barberz` app. Never put either secret value into frontend files, GitHub, or a query string. Pair the WhatsApp sender in OpenWA and confirm that the Barberz app has 6-digit codes, a 300-second TTL, five attempts and a 60-second resend cooldown. Health checks make no WhatsApp sends.

The additive migration adds `appointments.phone_verified` with default false. The Edge Function returns a signed, phone-bound, ten-minute verification receipt only when OpenWA explicitly confirms the OTP. After normal booking creation, it checks the signed-in account or existing guest proof, compares the saved phone and updates only that booking. A failed recording request does not cancel an otherwise successful booking. The flag records verification at booking time; it is not an authorization or account-login mechanism. Since no extra rate/receipt tables or triggers were authorized, the edge limits and receipt replay checks are best-effort per warm isolate, not distributed; OpenWA independently enforces OTP expiry, cooldown, maximum attempts and single use. Existing staff privileges remain unchanged. UK reserved fictional mobile numbers are rejected before the gateway call.

To run the isolated, fully mocked Edge Function and UI tests (no network calls or WhatsApp sends): `node --test tests/whatsapp-otp*.test.mjs` (Node 22+ with TypeScript stripping enabled).
