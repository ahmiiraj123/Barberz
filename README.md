# Barberz

Barberz is a mobile-friendly barber shop queue and appointment app. The admin workspace is the first screen; customers can switch to the public queue and booking view.

## Live app

https://ahmiiraj123.github.io/Barberz/

## Stack

- Static HTML/CSS/JavaScript hosted on GitHub Pages.
- Supabase Postgres for shared shop, chair, service and appointment data.
- Supabase Auth for administrator access.
- Row Level Security (RLS) on public tables.
- Public booking RPC assigns shop-wide ticket numbers on the server and validates service prices against the database.

## Features

- Admin sign-in and first-owner setup.
- Create and manage chair numbers and barber names.
- Chair states: idle, busy and unavailable.
- Open or close bookings.
- Manage service names, prices and durations.
- Create customer bookings from the public view and admin workspace.
- Shop-wide ticket numbers; a ticket for a chosen barber stays in that barber's queue.
- Start, complete and cancel appointments.
- View/print a bill (payment processing is not included).
- Customer queue, chair availability, ticket lookup and estimated waiting time.
- In-app alert when a waiting ticket is called, while the customer page is open.
- Cloud state is refreshed every 30 seconds so separate devices can see updates.

## Supabase project

The Barberz database is provisioned separately from the Restaurant project.

- Project ref: `rbaavcndlqzlykjpvgut`
- Region: `eu-west-1`
- Project URL: `https://rbaavcndlqzlykjpvgut.supabase.co`
- Tables: `shops`, `shop_members`, `chairs`, `services`, `shop_ticket_counters`, `appointments`.
- Public queue view: `public_queue`.
- Booking function: `create_public_booking`.
- First-owner claim function: `claim_first_admin`.

The browser contains only the Supabase **publishable** key; never put a service-role key in this repository.

## First-time admin setup

1. Open the live app and choose **Admin dashboard**.
2. Use **Create first admin account** with an email you control and a strong password.
3. If Supabase asks you to verify the email, verify it, then sign in.
4. The first authenticated account claims owner access. Once the first owner exists, later accounts cannot claim the shop automatically.
5. Keep the owner credentials private.

**Important:** Create the first owner account yourself before widely sharing the public site. The initial owner-claim flow is intended for first setup, not as a public registration feature.

## Current limitations

- This is an MVP, not yet a fully audited production service.
- Queue refresh uses 30-second polling rather than Supabase Realtime.
- The “next customer” alert is an in-app alert only while the customer page remains open; there are no SMS, WhatsApp or push notifications yet.
- Bills can be viewed/printed, but no payment provider is connected.
- Admin accounts currently share owner-level access; staff/barber role permissions and invitations are not yet exposed in the UI.
- There is no formal appointment date/time calendar; bookings join the live walk-in queue.
- Estimated waiting times are estimates and can change with actual service duration.

## Queue rules

- Ticket numbers are assigned by the database, shared across the shop.
- A customer selecting a specific barber is queued only for that barber.
- A customer choosing any barber is assigned to the eligible chair with the smallest active queue.
- Completing or cancelling a chair's current ticket allows the next ticket for that chair to be called.
- Services and prices are read from the database, not trusted from browser-submitted totals.
