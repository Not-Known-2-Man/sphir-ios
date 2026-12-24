# Sphir 1.0 — TestFlight release notes

## What is Sphir
A calm space to capture and collect what matters: articles, media, links, photos,
and screenshots, organized into collections and synced with the Sphir website.

## What's in this build
- **Dashboard** with My clips, Cards, and Collections
- **Capture a card** from a pasted link, a photo or screenshot (text is read on the
  device), the camera, or by hand
- **Share extension**: save from Safari or another app without leaving it
- **AI suggestions** for title, description, type, and collection. The app asks once
  before the first use; change it in Settings
- **Offline**: add, edit, move, and delete cards; changes are sent when you reconnect
- **People**: find people by username, follow them, and see the collections open to you
- **Report and block**: "•••" on a profile, a collection, or a card; blocked accounts
  are in Settings
- **Privacy Policy, Terms of Use, and Support** in Settings
- A photo's location is no longer written in its card
- English and Spanish

## What to test
1. Create an account, then + Card, paste a link: the card appears and the app asks
   about AI. Try "Allow" with one account and "No AI" with another
2. + Card, pick a photo and a screenshot: the text is read and the card is saved
3. Share a page from Safari to Sphir and save it
4. Settings: turn off "Send photos too", then "Use AI to fill in cards"
5. Open another person's profile: report a card, then block them. Neither of you can
   find the other. Unblock them in Settings > Blocked accounts
6. Turn on airplane mode, edit and delete a card, reconnect, and check the website
7. Force-quit and relaunch: your cards are still there

## Known limitations
- Universal links (https://sphir.io) require the AASA file to be live on the
  domain; the sphir:// scheme works once registered.
- Camera requires a physical device.
- og:description depends on the target site exposing it.
- Spaces has no content yet.
- "Forgot password?" opens the Support page; there is no reset by email yet.
