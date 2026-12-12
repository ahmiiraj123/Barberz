# Barberz

Barberz is a mobile-friendly barber shop booking and live queue app.

## App links

- **Customer booking and queue:** https://ahmiiraj123.github.io/Barberz/
- **Separate admin dashboard:** https://ahmiiraj123.github.io/Barberz/admin.html

The customer page does not show admin navigation or admin controls. Shop management is presented on the separate `admin.html` page and requires an authenticated, authorised admin account.

## Stack

- Static HTML/CSS/JavaScript hosted on GitHub Pages.
- Supabase Postgres for shared shop, chair, service and appointment data.
- Supabase Auth for administrator access.
- Row Level Security on database tables.
- Server-side booking function assigns shop-wide ticket numbers and validates service prices.

## Features

- Dedicated admin page and customer-only home page.
- Admin sign-in and first-owner setup.
- Create and manage chair numbers and barber names.
- Chair states: idle, busy and unavailable.
- Open or close customer bookings.
- Manage service names, prices and durations.
- Create customer bookings from the public view and admin workspace.
- Shop-wide ticket numbers; a ticket for a chosen barber stays in that barber's queue.
- Start, complete, cancel and view/print a bill.
- Customer queue, chair availability, ticket lookup and estimated waiting time.
- In-app alert when a waiting ticket is called while the customer page remains open.
- Cloud state refreshes every 30 seconds.

## Supabase project

- Project ref: `rbaavcndlqzlykjpvgut`
- Region: `eu-west-1`
- URL: `https://rbaavcndlqzlykjpvgut.supabase.co`
- Tables: `shops`, `shop_members`, `chairs`, `services`, `shop_ticket_counters`, `appointments`.
- Public queue view: `public_queue`.
- Booking function: `create_public_booking`.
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
- Queue refresh uses 30-second polling rather than Supabase Realtime.
- Customer alerts are in-app only; no SMS, WhatsApp or push notifications are connected.
- Bills can be viewed/printed, but no payment provider is connected.
- Staff role permissions and invitations are not yet exposed in the UI.
- Bookings join the live queue; a full date/time appointment calendar is not implemented.
- Waiting-time estimates can change based on actual service duration.
