# Barberz

A mobile-friendly barber shop queue and appointment prototype. The first screen is the **Admin dashboard**.

## Open the app

With GitHub Pages enabled, the app is served from the repository root:
https://ahmiiraj123.github.io/Barberz/

## Included in this first prototype

- Admin-first shop floor with chair cards, barber names, chair availability, current ticket and elapsed service time.
- Add chairs and services, edit prices/durations, and temporarily mark chairs unavailable.
- Open/close customer bookings.
- Create appointments from the admin side or customer side.
- Shop-wide ticket numbers and specific-barber booking.
- Per-chair queue assignment; a ticket booked with a specific barber stays with that barber.
- Start, complete, cancel, and view/print bill actions.
- Customer live view for chair status, people waiting, ticket lookup, and estimated wait.
- Responsive layout and demo state saved in the current browser.

## Important prototype limitation

This version stores data in the browser's local storage. It is a UI/interaction prototype, **not yet a shared multi-device production app**. Different phones and the admin computer will not see the same bookings yet. Browser-local demo data is not a secure database, there is no real admin sign-in, and customer alerts are not delivered outside this browser.

The next integration step is to connect a **separate Barberz Supabase project** (do not reuse the Restaurant project's database) for shared data, secure admin authentication, real-time queue updates, and notification delivery. `supabase-schema.sql` is the proposed starting schema; it has not been deployed to a database.

## Queue rules in the prototype

- Ticket numbers are unique across the shop.
- A specific-barber ticket can only be assigned to that chair.
- A general ticket is assigned to the eligible chair with the shortest estimated workload.
- When a chair completes or cancels its next waiting ticket, the next eligible ticket can be called.
- Estimates are approximate and use configured service durations.

## Development

This is a no-build static HTML prototype so it can be hosted directly with GitHub Pages. No API keys or secrets are required for the demo.
